#!/bin/sh
# Memory system only: turn each Wi-Fi radio off and on, so the driver sets itself up from our copies. Never unloads the driver.
export PATH=/usr/sbin:/usr/bin:/sbin:/bin
exec > /tmp/wifi-test.log 2>&1
say() { echo "$(cut -d. -f1 /proc/uptime)s $*"; echo "ramwifi: $*" > /dev/kmsg; }
stop() { say "FAIL $*"; for i in ra0 rai0; do ip link set $i nomaster; ip link set $i down; done; say "finished"; exit 1; }
C=/mnt/vendor/nvcfg
[ "$(awk '$2=="/"{t=$3} END{print t}' /proc/mounts)" = tmpfs ] || { say "FAIL not running from memory"; say "finished"; exit 1; }
for f in /etc/wireless/l1profile.dat /etc/wireless/mediatek/mt7915.1.dat /etc/wireless/mediatek/mt7915.2.dat $C/e2p-2g $C/e2p-5g; do [ -s $f ] || stop "missing $f"; done
for i in rai0 ra0; do [ -e /sys/class/net/$i ] || stop "$i does not exist"; done
sha256sum $C/e2p* > /tmp/e2p.before
say "start"
for i in ra0 rai0; do ip link set $i nomaster; ip link set $i down || stop "$i could not be turned off"; say "$i turned off"; done
sleep 3
for i in rai0 ra0; do
	t=$(cut -d. -f1 /proc/uptime)
	ip link set $i up || stop "$i could not be turned on"
	[ $(( $(cat /sys/class/net/$i/flags) & 1 )) = 1 ] || stop "$i is not on"
	say "$i turned on in $(( $(cut -d. -f1 /proc/uptime) - t ))s"
	echo 1 > /proc/sys/net/ipv6/conf/$i/disable_ipv6
	ip link set $i master br-lan || stop "$i could not join the home network"
	say "$i joined the home network"
done
sha256sum $C/e2p* > /tmp/e2p.after
cmp -s /tmp/e2p.before /tmp/e2p.after && say "calibration copies unchanged" || say "calibration copies CHANGED by the driver"
say "finished"
