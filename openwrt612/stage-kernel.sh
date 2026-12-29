#!/bin/bash
# Stage exactly one OpenWrt kernel build into a fresh rootfs.
set -euo pipefail
ko=${1:?kernel output}
root=${2:?staging root}
kv=6.12.122
grep -q "^# Linux/arm64 6[.]12[.]122 Kernel Configuration" "$ko/config"
test -s "$ko/kernel.notes"
(cd "$ko" && shasum -a 256 -c SHA256SUMS)
here=$(cd "$(dirname "$0")" && pwd)
dest="$root/lib/modules/$kv"
mkdir -p "$dest" "$root/etc"
modules=(mt76 mt76-connac-lib mt7915e)
if grep -qx CONFIG_CFG80211_HEADERS=y "$ko/config"; then
    modules+=(compat cfg80211 mac80211)
fi
# Released kernels through owrt18 have the nftables expression built in.
if grep -qx CONFIG_NFT_FLOW_OFFLOAD=m "$ko/config"; then
    modules+=(nft_flow_offload)
    mkdir -p "$root/etc/modules.d"
    echo nft_flow_offload > "$root/etc/modules.d/25-nft-offload"
elif ! grep -qx CONFIG_NFT_FLOW_OFFLOAD=y "$ko/config"; then
    echo "Missing CONFIG_NFT_FLOW_OFFLOAD" >&2
    exit 1
fi
# The kernel and rootfs must agree on who owns gpio-keys. Retain the
# input reader only for previously published kernels with gpio_keys built in.
mkdir -p "$root/etc/rc.button"
install -m 755 "$here/files/etc/rc.button/lights_toggle" "$root/etc/rc.button/lights_toggle"
if grep -qx CONFIG_KEYBOARD_GPIO=y "$ko/config"; then
    test ! -e "$ko/modules/gpio-button-hotplug.ko"
    mkdir -p "$root/usr/sbin" "$root/etc/init.d" "$root/etc/rc.d"
    install -m 755 "$here/legacy-buttons/telstra-buttons" "$root/usr/sbin/telstra-buttons"
    install -m 755 "$here/legacy-buttons/init" "$root/etc/init.d/telstra-buttons"
    ln -s ../init.d/telstra-buttons "$root/etc/rc.d/S97telstra-buttons"
    mv "$root/etc/rc.button/lights_toggle" "$root/etc/rc.button/lights"
else
    if grep -Eq '^CONFIG_KEYBOARD_GPIO(_POLLED)?=[ym]$' "$ko/config"; then
        echo "Conflicting GPIO key drivers" >&2
        exit 1
    fi
    modules+=(gpio-button-hotplug)
    mkdir -p "$root/etc/modules.d" "$root/etc/modules-boot.d"
    echo gpio-button-hotplug > "$root/etc/modules.d/30-gpio-button-hotplug"
    ln -s ../modules.d/30-gpio-button-hotplug "$root/etc/modules-boot.d/"
fi
checks=()
for name in "${modules[@]}"; do
    install -m 644 "$ko/modules/$name.ko" "$dest/$name.ko"
    checks+=("modules/$name.ko=$dest/$name.ko")
done
python3 "$here/check-modules.py" "$ko" SHA256SUMS "${checks[@]}"
shasum -a 256 "$ko/kernel.notes" | cut -c1-64 > "$root/etc/telstra-kernel.sha256"
if [ -n "${GNSS_RUNTIME:-}" ]; then
    # Only accept a private runtime prepared separately from the factory image.
    # With opengnss only the chip code comes from there.
    if [ -e "$GNSS_RUNTIME/opengnss" ]; then
        test -x "$GNSS_RUNTIME/opengnss"
        test -s "$GNSS_RUNTIME/chip/gnss-l1.bin"
        test -s "$GNSS_RUNTIME/chip/gnss-l5.bin"
        test -s "$GNSS_RUNTIME/almanac.txt"
    else
        test -x "$GNSS_RUNTIME/mnld"
        test -x "$GNSS_RUNTIME/receiver"
        test -s "$GNSS_RUNTIME/lib/libgnsshal.so"
    fi
    (cd "$ko" && shasum -a 256 -c GNSS-SHA256SUMS)
    install -m 644 "$ko/conninfra.ko" "$dest/conninfra.ko"
    install -m 644 "$ko/gps_drv.ko" "$dest/gps_drv.ko"
    cp -R kernel-port/gnss/files/. "$root/"
    dir="$root/opt/fg360-gnss"
    install -m 644 "$ko/power/vcn18.ko" "$dir/vcn18.ko"
    python3 "$here/check-modules.py" "$ko" GNSS-SHA256SUMS conninfra.ko="$dest/conninfra.ko" \
        gps_drv.ko="$dest/gps_drv.ko" power/vcn18.ko="$dir/vcn18.ko"
    if [ -e "$GNSS_RUNTIME/opengnss" ]; then
        install -m 755 "$GNSS_RUNTIME/opengnss" "$dir/opengnss"
        install -d -m 755 "$dir/chip"
        install -m 644 "$GNSS_RUNTIME/chip/gnss-l1.bin" "$GNSS_RUNTIME/chip/gnss-l5.bin" "$dir/chip/"
        install -m 644 "$GNSS_RUNTIME/almanac.txt" "$dir/almanac.txt"
        rm -f "$dir/start-receiver"
    else
        cp -R "$GNSS_RUNTIME/lib" "$dir/"
        install -m 755 "$GNSS_RUNTIME/mnld" "$dir/mnld"
        install -m 755 "$GNSS_RUNTIME/receiver" "$dir/receiver"
    fi
    mkdir -p "$root/etc/rc.d"
    ln -sf ../init.d/fg360-gnss-driver "$root/etc/rc.d/S99fg360-gnss-driver"
fi
