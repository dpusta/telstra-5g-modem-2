# Process 1, memory system is now the real root: disconnect and lock storage, clean the network, then start normally
export PATH=/usr/sbin:/usr/bin:/sbin:/bin
pet() { [ -n "$WDTFD" ] && [ -e /proc/1/fd/$WDTFD ] && eval "printf X >&$WDTFD"; }
fail() { echo "ramsys: $*; restarting"; echo u > /proc/sysrq-trigger; sleep 2; echo b > /proc/sysrq-trigger; sleep 30; }
# the timer starts FIRST, so it also covers a driver hanging in the steps below
# automatic restart, unless cancelled by creating /tmp/ram-keep
T=$(cat /ram/timeout)
( exec 8>/proc/sysrq-trigger; s=0; while [ $s -lt $T ]; do sleep 5; s=$((s+5)); [ -e /tmp/ram-keep ] && exit 0; [ -e /tmp/ram-restart-now ] && break; done; if [ -e /tmp/ram-restart-now ]; then echo "ramsys: restart requested, restarting" > /dev/kmsg; else echo "ramsys: time limit reached, restarting" > /dev/kmsg; fi; sleep 1; echo b >&8 ) &
echo "ramsys: timer started (${T}s)"
echo "ramsys: disconnecting the old system"
# 5G test image only: copy the modem's files now, while its programs are stopped but the old storage is still attached.
# Any problem only means that the modem is never started; the originals are only read.
modem=0; mfail() { modem=0; echo "ramsys: modem copy problem: $*"; }
# one line for every file, link and folder: rights, owner, size (not for folders), name; then a checksum for every file
sig() { (cd "$1" && find . -xdev -exec ls -ldn {} + | awk '{s=$5; if ($1 ~ /^d/) s="-"; print $1,$3,$4,s,$9,$10,$11}' | sort && find . -xdev -type f -exec sha256sum {} + | sort -k 2); }
if [ -e /ram/want-modem ]; then
	modem=1; mkdir -p -m 700 /ram/modem; mkdir -p /ram/modem/block /mnt/vendor
	for m in nvcfg nvdata protect_f protect_s mdota mdota2 fibonv; do
		pet; s=/oldroot/mnt/vendor/$m; d=/mnt/vendor/$m
		[ "$(awk -v m="$s" '$2==m{print $3}' /proc/mounts)" = ext4 ] || { mfail "$m is not attached"; continue; }
		[ ! -e "$d" ] && cp -a "$s" "$d" || { mfail "$m could not be copied"; continue; }
		sig "$s" > /ram/modem/a || mfail "$m could not be read"; pet
		sig "$d" > /ram/modem/b || mfail "the copy of $m could not be read"
		[ -s /ram/modem/a ] && cmp -s /ram/modem/a /ram/modem/b || mfail "the copy of $m is different"
		[ "$(grep -cE '^[0-9a-f]{64} ' /ram/modem/a)" = "$(find "$s" -xdev -type f | wc -l)" ] || mfail "not every file in $m was checked"
	done
	for f in md/NVRAM/CALIBRAT md/NVRAM/NVD_IMEI; do [ "$(find /mnt/vendor/nvdata/$f -type f 2>/dev/null | wc -l)" -ge 1 ] || mfail "nvdata/$f is empty"; done
	rm -f /ram/modem/a /ram/modem/b
fi
# unmount everything that belonged to the old system, deepest first
for i in 1 2 3; do awk '$2 ~ /^\/oldroot/{print $2}' /proc/mounts | sort -r | while read m; do umount "$m" 2>/dev/null; done; done
umount -l /oldroot 2>/dev/null; sleep 1; rmdir /oldroot 2>/dev/null
echo u > /proc/sysrq-trigger; sleep 2; pet
mount -t sysfs sysfs /sys 2>/dev/null; mount -t tmpfs -o mode=755 tmpfs /dev
mknod -m 666 /dev/null c 1 3; mknod /dev/kmsg c 1 11; mknod -m 600 /dev/console c 5 1; mkdir -p /dev/ramlock
locked=0; bad=0
for d in /sys/class/block/*; do
	n=${d##*/}; case "$n" in ram*|zram*) continue;; loop*) [ "$(cat $d/size)" = 0 ] && continue;; esac
	IFS=: read ma mi < $d/dev; mknod /dev/ramlock/$n b $ma $mi
	[ -w $d/force_ro ] && echo 1 > $d/force_ro
	blockdev --setro /dev/ramlock/$n; if [ "$(blockdev --getro /dev/ramlock/$n)" = 1 ]; then locked=$((locked+1)); else bad=$((bad+1)); fi
done
if [ -e /ram/want-modem ]; then
	# copies of the raw partitions the modem library can use (proinfo also holds the activation code): the programs get these, never the originals
	for p in nvram:65536 para:1024 proinfo:6144; do
		pet; q=${p%%:*}; c=0
		for u in /sys/class/block/*/uevent; do grep -qx "PARTNAME=$q" $u && { c=$((c+1)); n=${u%/uevent}; n=${n##*/}; }; done
		[ $c = 1 ] && [ "$(cat /sys/class/block/$n/size)" = "${p##*:}" ] || { mfail "partition $q not found or has the wrong size"; continue; }
		[ "$(blockdev --getro /dev/ramlock/$n)" = 1 ] || { mfail "partition $q is not locked"; continue; }
		dd if=/dev/ramlock/$n of=/ram/modem/block/$q bs=64k 2>/dev/null && cmp -s /dev/ramlock/$n /ram/modem/block/$q || mfail "partition $q could not be copied"
	done
	if [ $modem = 1 ]; then touch /ram/modem/OK; echo "ramsys: modem copies complete and checked"; else echo "ramsys: modem copies NOT complete: the modem will not be started"; fi
fi
rm -rf /dev/ramlock; pet
[ "$bad" = 0 ] && [ "$locked" -gt 0 ] || fail "could not lock storage ($locked locked, $bad not locked)"
awk '$1 ~ /^\/dev\/(mmc|vd|sd|loop)/ || $3 ~ /^(ext4|squashfs|overlay)$/' /proc/mounts | grep -q . && fail "old storage is still connected"
# a lazily unmounted filesystem is missing from /proc/mounts, but the kernel still lists it here
live=""; for e in /sys/fs/ext4/*; do case "${e##*/}" in features|\*) ;; *) live="$live ${e##*/}";; esac; done
[ -z "$live" ] || fail "old filesystems are still active:$live"
echo "ramsys: storage locked ($locked devices), nothing from it is connected"
# clean firewall (blocked first, then emptied) and network left by the old system
# iptables needs /var/run for its lock file; without it every command here fails
mkdir -p /tmp/run; [ -d /var/run ] || mkdir -p /var/run; [ -d /var/run ] || fail "no folder for the firewall lock"
# cold-start image only: the firewall drivers are loaded later (S10boot), before the firewall (S19) and the network (S20).
# Without ANY of them the kernel can't hold old rules, so there is nothing to clear. In every other case the strict step below runs.
nofw=0
if [ -e /ram/want-cold ] && [ -r /proc/modules ] && [ -r /proc/net/dev ] && [ ! -e /proc/net/ip_tables_names ] && [ ! -e /proc/net/ip6_tables_names ] \
	&& ! grep -qE '^(x_tables|ip_tables|ip6_tables|iptable_[a-z]+|ip6table_[a-z]+|nf_tables|nf_conntrack) ' /proc/modules; then nofw=1; fi
for t in iptables ip6tables; do
	[ $nofw = 1 ] && continue
	$t -P INPUT DROP && $t -P FORWARD DROP || fail "$t could not block traffic"
	case $t in iptables) names=/proc/net/ip_tables_names;; *) names=/proc/net/ip6_tables_names;; esac
	for tb in $(cat $names); do
		$t -t $tb -F && $t -t $tb -X || fail "$t could not clear $tb"
		rules=$($t -t $tb -S) || fail "$t could not check $tb"
		echo "$rules" | grep -qv '^-P ' && fail "$t still has old rules in $tb"
	done
done
if [ $nofw = 1 ]; then echo "ramsys: no firewall driver is loaded yet, so there are no old rules (checked)"; else echo "ramsys: old firewall rules cleared and checked"; fi
for d in /sys/class/net/*; do n=${d##*/}; [ "$n" = lo ] && continue; ip addr flush dev $n 2>/dev/null; ip link set $n nomaster 2>/dev/null
	# only wired ports and bridges are turned off; Wi-Fi and modem drivers are left alone, with no addresses
	case "$n" in eth[0-9]*|br-*) ip link set $n down 2>/dev/null;; *) echo 1 > /proc/sys/net/ipv6/conf/$n/disable_ipv6 2>/dev/null;; esac
done
for d in /sys/class/net/*/bridge; do [ -e "$d" ] && { n=${d%/bridge}; ip link del ${n##*/}; }; done
ip route flush table main 2>/dev/null; ip -6 route flush table main 2>/dev/null
echo > /proc/sys/kernel/hotplug; pet
# memory test only: the flash image has no hw_nat driver, but here the original one is still loaded. Turn its five traffic hooks off
# with the original tool (the driver stays loaded: unloading it is not safe). Wired ports are down and the modem is stopped by now.
# The test computer checks /ram/HWNAT-OFF and does not start any traffic without it.
if [ -e /ram/want-nohwnat ]; then
	if ! grep -q '^hw_nat ' /proc/modules; then echo "ramsys: hw_nat is not loaded, nothing to turn off"
	elif [ ! -x /opt/telstra/bin/hwnat ] || ! grep -q '^121 ' /proc/devices; then echo "ramsys: PROBLEM: the NAT tool or its device is missing, hooks NOT turned off"
	else
		mknod -m 600 /dev/hwnat0 c 121 0; h0=$(dmesg | grep -c 'ppe_modify_hook, clear = 1')
		for i in 0 1 2 3 4; do timeout 5 /opt/telstra/bin/hwnat -O $i </dev/null >/dev/null 2>&1; pet; done; rm -f /dev/hwnat0
		h1=$(dmesg | grep -c 'ppe_modify_hook, clear = 1'); z=$(dmesg | grep -E '\[[0-4]\] (ETH|MD|WIFI|RNDIS|EXT)_RX is' | tail -n 5 | grep -cE '_RX is +\(null\), ?[A-Z]+_TX(_HOOK)? is +\(null\)')
		if [ $((h1-h0)) = 5 ] && [ "$z" = 5 ]; then touch /ram/HWNAT-OFF; echo "ramsys: hw_nat hooks are off (5 of 5 confirmed)"
		else echo "ramsys: PROBLEM: hw_nat hooks NOT confirmed off (commands $((h1-h0)), empty pairs $z)"; fi
	fi
	pet
fi
echo "ramsys: starting (automatic restart in ${T}s)"
export INITRAMFS=1
exec /sbin/init
fail "could not start"
