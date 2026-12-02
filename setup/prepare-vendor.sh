#!/bin/bash
# Inside the build container. usage: prepare-vendor.sh <your router's rootfs_b>
#   <your router's rootfs_b> = a raw copy of partition 41 (rootfs_b) of YOUR Telstra 5G Modem 2, made while it runs the stock
#   firmware (e.g. ssh root@192.168.1.1 'cat /dev/mmcblk0p41' > rootfs_b.img). The squashfs at its start is unpacked to /b/root.
# The router's drivers, modem programs and Wi-Fi/firmware files are copied from there at build time; they are never in this repo.
set -euo pipefail
I=$1; [ "$(head -c 4 "$I")" = hsqs ] || { echo "$I does not start with a squashfs"; exit 1; }
rm -rf /b/root; unsquashfs -q -n -d /b/root "$I" >/dev/null
grep -q "DISTRIB_RELEASE='19.07.7'" /b/root/etc/openwrt_release || echo "WARNING: not the 19.07.7-based stock system this was built against"
[ -d /b/root/lib/modules/4.19.190 ] || { echo "no 4.19.190 drivers: wrong firmware"; exit 1; }
[ "$(sha256sum < /b/root/bin/modem_status | cut -d' ' -f1)" = bc58ec4e923c7873bcd3759d67294e69a40dbcc9a5757d9a217113cd96b3edfd ] || echo "WARNING: /bin/modem_status differs from the tested one (the kernel needs the file to exist; the build checks the hash)"
n=0; while read -r m; do [ -f /b/root/lib/modules/4.19.190/$m.ko ] || { echo "missing driver $m"; n=1; }; done < /exp/data/modules.order; [ $n = 0 ] || exit 1
while read -r h p; do [ "$(sha256sum < /b/root/$p 2>/dev/null | cut -d' ' -f1)" = "$h" ] || echo "WARNING: $p differs from the tested file"; done < /exp/ram/modem.list
echo "vendor files ready in /b/root"
