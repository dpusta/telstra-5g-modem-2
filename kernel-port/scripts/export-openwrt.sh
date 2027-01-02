#!/bin/bash
# Called from the completed arm64 kernel tree, including for optional GNSS.
set -euo pipefail
out=${1:?output directory required}
dt=mt6890-meteor2.dtb
mt=drivers/net/wireless/mediatek/mt76
grep -qx 'CONFIG_MODULE_SIG_FORCE=y' .config
if grep -qx CONFIG_CFG80211_HEADERS=y .config; then
    wifi=(owrt-wifi/{compat,cfg80211,mac80211,mt76,mt76-connac-lib,mt7915e})
else
    grep -qx 'CONFIG_MT7915E=m' .config
    wifi=("$mt/mt76" "$mt/mt76-connac-lib" "$mt/mt7915/mt7915e")
fi
strip=$(command -v "${CROSS_COMPILE:-aarch64-linux-gnu-}strip" || command -v strip)
objcopy=$(command -v "${CROSS_COMPILE:-aarch64-linux-gnu-}objcopy" || command -v objcopy)
mkdir -p "$out"
stage=$(mktemp -d "$out/.export.XXXXXX")
trap 'rm -rf "$stage"' EXIT
mkdir "$stage/modules"
cp arch/arm64/boot/Image "$stage/Image"
cp "arch/arm64/boot/dts/mediatek/$dt" "$stage/$dt"
cp .config "$stage/config"
cp certs/signing_key.x509 "$stage/"	# the public certificate; the private key stays in the build tree
# LK appends ramoops.mem_address for its own zone, but overwrites that zone at every start with an old copy from
# expdb. ramoops.mem_name wins over it and uses memory that LK leaves alone.
# The 16M alignment keeps the address the same at every start. ECC repairs bits that DRAM loses in a hard reset.
# The stock Meteor2 eMMC LK rewrites this placeholder to p28 or p41.
# Keep the fixed slot A root by default. p32 itself is not a rootfs.
case ${LK_SLOT_ROOT-0} in
    0) root=/dev/mmcblk0p28 ;;
    1) root=/dev/mmcblk0p32 ;;
    *) echo "LK_SLOT_ROOT must be 0 or 1" >&2; exit 1 ;;
esac
args="console=ttyS0,921600n1 loglevel=5 root=$root rootfstype=squashfs rootwait ro init=/etc/preinit panic=10 ramoops.ftrace_size=4096 ramoops.record_size=4096 reserve_mem=1M:16M:crashlog ramoops.mem_name=crashlog ramoops.ecc=1 clk_ignore_unused pd_ignore_unused log_buf_len=1M"
fdtput -t s "$stage/$dt" /chosen bootargs "$args"
test "$(fdtget -t s "$stage/$dt" /chosen bootargs)" = "$args"
# The same board with eMMC at 52 MHz, for chips that cannot run HS200/HS400
safe=${dt%.dtb}-safe-emmc.dtb
cp "$stage/$dt" "$stage/$safe"
fdtput -t i "$stage/$safe" /soc/mmc@11230000 max-frequency 52000000
fdtput -d "$stage/$safe" /soc/mmc@11230000 mmc-hs200-1_8v mmc-hs400-1_8v hs400-ds-delay
"$objcopy" -j .notes -O binary vmlinux "$stage/kernel.notes"
test -s "$stage/kernel.notes"
grep -qx 'CONFIG_NFT_FLOW_OFFLOAD=m' .config
modules=("${wifi[@]}" net/netfilter/nft_flow_offload)
if ! grep -qx CONFIG_KEYBOARD_GPIO=y .config; then
    if grep -Eq '^CONFIG_KEYBOARD_GPIO(_POLLED)?=[ym]$' .config; then
        echo "Conflicting GPIO key drivers" >&2
        exit 1
    fi
    # Both the main and optional GNSS builds export here, after modpost.
    make ARCH=arm64 M="$PWD/gpio-button-hotplug" modules
    modules+=(gpio-button-hotplug/gpio-button-hotplug)
fi
for mod in "${modules[@]}"; do
    file="$stage/modules/${mod##*/}.ko"
    "$strip" --strip-debug -o "$file" "$mod.ko"
    scripts/sign-file sha256 certs/signing_key.pem certs/signing_key.x509 "$file"
    tail -c 28 "$file" | grep -q 'Module signature appended'
done
(cd "$stage" && sha256sum Image "$dt" "$safe" config kernel.notes signing_key.x509 modules/*.ko > SHA256SUMS)
rm -f "$out/SHA256SUMS"
rm -rf "$out/modules"
mv "$stage"/{Image,config,kernel.notes,signing_key.x509,modules,"$dt","$safe"} "$out/"
mv "$stage/SHA256SUMS" "$out/"
