#!/bin/bash
# Inside the build container: the official OpenWrt 25.12.6 armsr rootfs provides apk and the release signing keys (checksum-checked).
set -euo pipefail
B=https://downloads.openwrt.org/releases/25.12.6; F=openwrt-25.12.6-armsr-armv8-generic-targz-rootfs.tar.gz
mkdir -p /b/dl && cd /b/dl; [ -s $F ] || curl -fsSL $B/targets/armsr/armv8/$F -o $F; curl -fsSL $B/targets/armsr/armv8/sha256sums -o armsr.sums
[ "$(awk -v f="*$F" '$2==f{print $1}' armsr.sums)" = "$(sha256sum $F | cut -d' ' -f1)" ] && echo "official tools archive: checksum OK" || { echo "CHECKSUM MISMATCH"; exit 1; }
rm -rf /b/tools && mkdir -p /b/tools && tar -xzf $F -C /b/tools && cd /b/tools
mkdir -p dev proc tmp var/lock; rm -f etc/resolv.conf; cp /etc/resolv.conf etc/resolv.conf
[ -e dev/null ] || mknod -m 666 dev/null c 1 3; [ -e dev/urandom ] || mknod -m 666 dev/urandom c 1 9; [ -e dev/random ] || mknod -m 666 dev/random c 1 8
printf "%s\n" $B/targets/mediatek/filogic/packages/packages.adb $B/packages/aarch64_cortex-a53/base/packages.adb $B/packages/aarch64_cortex-a53/luci/packages.adb $B/packages/aarch64_cortex-a53/packages/packages.adb $B/packages/aarch64_cortex-a53/routing/packages.adb > /b/tools/tmp/repos
echo "apk: $(chroot /b/tools /usr/bin/apk --version); keys: $(ls etc/apk/keys | tr '\n' ' ')"
