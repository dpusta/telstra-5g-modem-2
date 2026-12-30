#!/bin/bash
# Called from the completed kernel build, before export-openwrt.sh.
set -euo pipefail
export LC_ALL=C
here=$(cd "$(dirname "$0")" && pwd)
source "$here/openwrt.sh"
dl=$(realpath "${OPENWRT_DL:-$repo/dl}")
kernel=$PWD
work=$(mktemp -d "$kernel/.wifi.XXXXXXXX")
trap 'rm -rf "$work"' EXIT
cd "$work"
owrt_git archive "$rev" package/kernel/mac80211 package/kernel/mt76 | tar -xf -
: >patches.list
extract() {
    local hash=$1 archive=$2 dir=$3
    printf '%s  %s\n' "$hash" "$dl/$archive" |sha256sum --strict -c -
    mkdir "$dir"
    tar --zstd -xf "$dl/$archive" -C "$dir" --strip-components=1
}
apply() {
    local root=$1 dir=$2 p
    for p in "$dir"/*.patch; do
        test -f "$p"
        echo "$p" >> patches.list
        patch --no-backup-if-mismatch --forward --batch -s --fuzz=0 -p1 -d "$root" <"$p"
    done
}
extract 6c73e62e94ac5c8fcf3c7494a3692744cc4dd3dfe8da2a22539639ef7f39c70e backports-6.18.67.tar.zst bp
extract 7a9f8ea21eee5324e6638ace627dd305b3650ae6ca86109317d9ee83702140eb mt76-2026.03.19~39c960c3.tar.zst mt76
for group in build subsys ath ath5k ath9k ath10k ath11k ath12k rt2x00 mt7601u mwl brcm rtl; do
    apply bp "package/kernel/mac80211/patches/$group"
done
apply mt76 package/kernel/mt76/patches
test "$(wc -l <patches.list)" = "$(find package/kernel -name '*.patch'| wc -l)"
# Remove headers provided by the target kernel as in mac80211 Build/Prepare.
(
    cd bp
    rm -rf include/linux/{ssb,bcma} include/net/bluetooth
    rm -f include/linux/{cordic,crc8,eeprom_93cx6,wl12xx,mhi}.h include/net/ieee80211.h backport-include/linux/bcm47xx_nvram.h
    echo compat-wireless-6.18.67-1-25.12.7 >compat_version
)
wc -l patches.list
# The 6.12 WED v2 API, per-domain EEPROMs and host RX reorder on MT6890.
patch --batch --forward --fuzz=0 -p1 -d mt76 < "$here/mt76-meteor2.patch"
patch --batch --forward --fuzz=0 -p1 -d mt76 < "$here/mt7915-sta-he80.patch"
# Linux 6.12.122 already disables RX NAPI in mt7915_stop_hardware(). A second
# napi_disable() never returns, so patch only a driver without it.
if sed -n '/^static void mt7915_stop_hardware/,/^}/p' mt76/mt7915/init.c | grep napi_disable >/dev/null; then
    echo 'mt7915 already stops RX NAPI, drop mt7915-stop-rx.patch' >&2
    exit 1
fi
patch --batch --forward --fuzz=0 -p1 -d mt76 < "$here/mt7915-stop-rx.patch"
patch --batch --forward --fuzz=0 -p1 -d mt76 < "$here/mt7915-cf-end.patch"
patch --batch --forward --fuzz=0 -p6 -d mt76 < "$here/../mt76-rx-amsdu.patch"
# Only the MED + external Wi-Fi kernel provides the WED ownership callback.
if grep -qx CONFIG_MTK_TINYSYS_MEDMCU_SUPPORT=y "$kernel/.config"; then
    patch --batch --forward --fuzz=0 -p1 -d mt76 < "$here/mt76-med.patch"
    patch --batch --forward --fuzz=0 -p1 -d mt76 < "$here/mt7915-med-unwind.patch"
fi
bash "$here/modules.sh" "$kernel" "$work"
mkdir modules
for module in bp/compat/compat bp/net/wireless/cfg80211 bp/net/mac80211/mac80211 \
              mt76/mt76 mt76/mt76-connac-lib mt76/mt7915/mt7915e; do
    cp "$module.ko" modules/
done
cp bp/.config patches.list modules/
mkdir -p "$kernel/owrt-wifi"
cp modules/{*.ko,.config,patches.list} "$kernel/owrt-wifi/"
