#!/bin/bash
# COLD-START TEST, made from ram/mac/run-test-mac.sh by cold/mac/make.py. It installs the one-time test, restarts the router, tests and cleans up.
# Mac version, made from ram/linux/run-test.sh: the same checks, but over Wi-Fi and without prompts (the owner is away and approved this run).
# Only /coldtest and one start script are written; both remove themselves. Router internet goes off until the router restarts by itself (about 10-15 minutes).
set -u; umask 077; cd "$(dirname "$0")" || exit 1
IF=${WIFI_IF:-}; NET=OpenWrt; NETS='OpenWrt OpenWrt-24'; sha256sum(){ shasum -a 256 "$@"; }
MODE=$(cat mode 2>/dev/null); R=192.168.1.1; PORT=22; SEC=300; LATE=900; GIVEUP=1500; WAITMIN=15; [ "$MODE" = wifi ] && SEC=480; [ "$MODE" = full ] || { echo "only for the full test"; exit 1; }; SEC=3600; LATE=3900; GIVEUP=4800; WAITMIN=65; MAXDL=32; MIN5=12; MIN2=6; PINGS=60; MINPING=300; PARTS="about an hour"; [ -f plan ] && . ./plan; [ "$MODE" = modem ] && { SEC=900; LATE=1500; GIVEUP=2400; WAITMIN=25; }; VM=${RAMTEST_VM:-}; PIN=$PWD/router_known_hosts; OLDAUTH=(-o PubkeyAuthentication=no -o NumberOfPasswordPrompts=1)
if [ -n "$VM" ]; then R=127.0.0.1; PORT=2201; SEC=${RAMTEST_SEC:-120}; PIN=$RAMTEST_PIN; OLDAUTH=(-i "$RAMTEST_OLDKEY" -o IdentitiesOnly=yes -o BatchMode=yes -o HostKeyAlgorithms=+ssh-rsa -o PubkeyAcceptedAlgorithms=+ssh-rsa); fi
for c in ssh ssh-keygen shasum timeout networksetup dig curl awk grep; do command -v $c >/dev/null || { echo "STOPPED: please install '$c' first. Nothing was changed."; exit 1; }; done
# the Mac's Wi-Fi port: en0 on laptops, often en1 on desktops (Ethernet is en0 there); "AirPort" on very old macOS
[ -n "$IF" ] || IF=$(networksetup -listallhardwareports 2>/dev/null | awk '/^Hardware Port: (Wi-Fi|AirPort)$/{getline; print $2; exit}'); [ -n "$IF" ] || { echo "STOPPED: this Mac has no Wi-Fi port that macOS manages. Nothing was changed."; exit 1; }
shasum -a 256 -c SHA256SUMS >/dev/null || { echo "STOPPED: the files did not copy correctly. Nothing was changed."; exit 1; }
OUT=$PWD/results-$(date +%Y%m%d-%H%M%S); mkdir "$OUT"; W=$(mktemp -d); CTL=$W/c
say(){ echo "[$(date +%H:%M:%S)] $*" | tee -a "$OUT/summary.txt"; }
stop(){ say "STOPPED: $*"; say "The router was not restarted."; exit 1; }
saved1(){ networksetup -listpreferredwirelessnetworks $IF | sed 's/^[[:space:]]*//' | grep -x "$1" >/dev/null; }
saved(){ for x in $NETS; do saved1 $x && return 0; done; return 1; }
forget(){ for x in $NETS; do saved1 $x && networksetup -removepreferredwirelessnetwork $IF "$x" >/dev/null 2>&1; saved1 $x && echo "PROBLEM: $x is still saved on this Mac" | tee -a "$OUT/summary.txt"; done; true; }
cleanup(){ forget; [ "$(networksetup -getairportpower $IF | awk '{print $NF}')" = On ] || networksetup -setairportpower $IF on; ssh -F /dev/null -S "$CTL" -O exit x >/dev/null 2>&1; rm -rf "$W"; }
trap cleanup EXIT
saved && { trap - EXIT; stop "one of the test networks ($NETS) is already saved on this Mac"; }
[ "$(route -n get $R 2>/dev/null | awk '/interface:/{print $2}')" = $IF ] || stop "the router is not reached through $IF"
[ -n "${AVOID_HOST:-}" ] && ping -c 2 -W 1000 "$AVOID_HOST" >/dev/null 2>&1 && stop "$AVOID_HOST answers: turn it off first (AVOID_HOST is an optional safety check)"
say "this Mac uses $IF, and $NET is not a saved network"
lastjoin=0; join(){ # join the new system's open network, at most every 12 seconds
	n=$(date +%s); [ $((n-lastjoin)) -ge 12 ] || return 0; lastjoin=$n
	networksetup -setairportnetwork $IF "$NET" >> "$OUT/wifi-join.txt" 2>&1
}
OLD=(ssh -F /dev/null -p $PORT -o StrictHostKeyChecking=yes -o UserKnownHostsFile="$PIN" -o GlobalKnownHostsFile=/dev/null -o ConnectTimeout=8 -o ServerAliveInterval=5 -o ServerAliveCountMax=3)
say "connecting (the router's saved identity is checked before your password is sent)"
"${OLD[@]}" "${OLDAUTH[@]}" -M -S "$CTL" -fN root@$R || stop "could not log in. If it said the host key failed, do not continue"
O(){ timeout 60 "${OLD[@]}" -S "$CTL" -o ControlMaster=no -o BatchMode=yes root@$R "$@"; }
B1=$(O 'cat /proc/sys/kernel/random/boot_id' </dev/null); [ -n "$B1" ] || stop "could not read the router's status"
if [ -z "$VM" ]; then
	# the partitions the tools use, by name, number, start and size (not the total capacity: the same router ships with different eMMC sizes)
	got=$(O 'echo "$(sed -n "s/^DISTRIB_RELEASE=.\(.*\)./\1/p" /etc/openwrt_release) $(uname -r) $(tr " " "\n" < /proc/cmdline | grep ^root= | tail -1) $(tr "\0" "\n" < /proc/device-tree/compatible | grep -cx telstra,meteor2) $(cat /proc/ccci_res) $(echo $(for n in misc boot_a rootfs_a boot_b rootfs_b; do for p in /sys/class/block/mmcblk0p*; do grep -qx PARTNAME=$n $p/uevent && echo $n:${p##*mmcblk0}:$(cat $p/start):$(cat $p/size); done; done))"' </dev/null)
	[ "$got" = "19.07.7 4.19.190 root=/dev/mmcblk0p41 1 success misc:p1:64:1024 boot_a:p26:552000:65536 rootfs_a:p28:618560:524288 boot_b:p39:1345600:65536 rootfs_b:p41:1412160:524288" ] || stop "this is not the expected router or system: $got"
	[ "$(O 'cut -d. -f1 /proc/uptime' </dev/null)" -ge 300 ] 2>/dev/null || stop "the router has been on for less than 5 minutes; wait and try again"
	O 'ubus call system watchdog' </dev/null | grep -q '"running"' || stop "the router's watchdog is not running"
	[ "$(O 'echo $(( $(cat /proc/sys/kernel/tainted) & 160 ))' </dev/null)" = 0 ] || stop "the running system already has a kernel memory-error or crash flag; restart the router first"
	say "router and system are the expected ones; activation OK; watchdog running"
fi
ssh-keygen -q -t ed25519 -N "" -C ramtest -f "$W/key" || stop "could not create the test key"
HOOK=$(sha256sum S000zcoldtest | cut -d' ' -f1); mkdir "$W/b" && cp system.tgz ram-switch.sh S000zcoldtest cold-install.sh cold-remove.sh "$W/b/" && cp "$W/key.pub" "$W/b/ramtest.pub" && echo "SEC=$SEC" > "$W/b/params" && echo "$HOOK" > "$W/b/hook.sum" || stop "could not prepare the files"
(cd "$W/b" && shasum -a 256 system.tgz ram-switch.sh ramtest.pub params > SHA256SUMS) || stop "could not prepare the checksums"
CLEANTMP='rm -f /tmp/cold/system.tgz /tmp/cold/ram-switch.sh /tmp/cold/ramtest.pub /tmp/cold/params /tmp/cold/SHA256SUMS /tmp/cold/hook.sum /tmp/cold/S000zcoldtest /tmp/cold/cold-install.sh /tmp/cold/cold-remove.sh; rmdir /tmp/cold'
[ "$(O '[ -e /tmp/cold ] && echo yes || echo no' </dev/null)" = no ] || stop "/tmp/cold already exists on the router"
COPYFILE_DISABLE=1 tar --no-xattrs -C "$W/b" -cf "$W/b.tar" . && O 'mkdir /tmp/cold && tar -C /tmp/cold -xf -' < "$W/b.tar" || { O "$CLEANTMP" </dev/null; stop "could not copy the files to the router's memory"; }
[ "$(O 'cd /tmp/cold && sha256sum -c SHA256SUMS >/dev/null 2>&1 && echo "ok $(ls | wc -l) $(sha256sum S000zcoldtest | cut -d" " -f1)"' </dev/null)" = "ok 9 $HOOK" ] || { O "$CLEANTMP" </dev/null; stop "the copy on the router does not match"; }
[ "$(O 'for f in /coldtest /etc/rc.d/S000zcoldtest /etc/rc.d/.coldtest.tmp; do { [ -e $f ] || [ -L $f ]; } && echo $f; done; echo none' </dev/null)" = none ] || { O "$CLEANTMP" </dev/null; stop "something from an earlier cold-start test is still stored"; }
LOGPOS='dd if=/dev/mmcblk0p3 bs=8 skip=2621376 count=1 2>/dev/null | hexdump -v -e "1/1 \"%02x\""'; P0=$(O "$LOGPOS" </dev/null); say "crash-log position before the test (8 bytes read): $P0"
if [ -n "${DRYRUN:-}" ]; then O "$CLEANTMP" </dev/null; say "DRY RUN finished: the files copy correctly and nothing was stored or restarted (left in memory: $(O '[ -e /tmp/cold ] && echo yes || echo no' </dev/null))"; exit 0; fi
inst=$(O 'sh /tmp/cold/cold-install.sh' </dev/null 2>&1); echo "$inst" > "$OUT/install.log"
case "$inst" in INSTALLED:*) say "$inst";; *) say "install answered: $(tr '\n' ' ' <<<"$inst")"; say "remove script: $(O 'sh /tmp/cold/cold-remove.sh' </dev/null 2>&1 | tail -n 1)"; stop "the test was not installed";; esac
T0=$(date +%s); el(){ echo $(( $(date +%s)-T0 )); }
say "restarting the router normally; our system should start from memory (its own automatic restart: ${SEC}s after it starts)"
O 'sync; (sleep 1; reboot) >/dev/null 2>&1 </dev/null & echo asked' </dev/null | grep -q asked || say "NOTE no answer to the restart request; watching anyway"
ssh -F /dev/null -S "$CTL" -O exit x >/dev/null 2>&1
isold(){ timeout 12 ssh -F /dev/null -p $PORT -o BatchMode=yes -o PubkeyAuthentication=no -o ControlPath=none -o StrictHostKeyChecking=yes -o UserKnownHostsFile="$PIN" -o GlobalKnownHostsFile=/dev/null -o ConnectTimeout=4 root@$R true 2>&1 </dev/null | grep -q 'Permission denied'; }
wifi_cycle(){ networksetup -setairportpower $IF off; sleep 2; networksetup -setairportpower $IF on; }
N(){ timeout 25 ssh -q -F /dev/null -p $PORT -i "$W/key" -o IdentitiesOnly=yes -o BatchMode=yes -o ControlPath=none -o StrictHostKeyChecking=accept-new -o UserKnownHostsFile="$W/new_hosts" -o GlobalKnownHostsFile=/dev/null -o ConnectTimeout=4 root@$R "$@" </dev/null 2>/dev/null; }
REL='sed -n "s/^DISTRIB_RELEASE=.\(.*\)./\1/p" /etc/openwrt_release'
up=""; oldback=""; lost=""; cycled=0; pf=0; never=""
# the original system still answers for a few seconds after the request. After contact was lost, it only answers if the test did not switch
while [ "$(el)" -lt 420 ]; do
	if [ -z "$lost" ]; then
		if ping -c 1 -W 1000 $R >/dev/null 2>&1; then pf=0; else pf=$((pf+1)); fi
		[ $pf -ge 3 ] && { lost=$(el); say "the router went down for the restart after ${lost}s"; }
		[ -n "$lost" ] || { [ "$(el)" -ge 120 ] && { never=1; oldback=$(el); break; }; sleep 1; continue; }
	fi
	[ "$(N "$REL")" = 25.12.6 ] && { up=1; break; }
	isold && { oldback=$(el); break; }
	if [ "$(el)" -ge 240 ] && [ $(( $(el)-cycled )) -ge 70 ]; then forget; wifi_cycle; cycled=$(el); sleep 15; elif [ "$(el)" -ge 45 ] && [ $(( $(el)-cycled )) -ge 45 ]; then join; fi; sleep 3
done
bad=0; ck(){ if [ "$2" = "$3" ]; then say "PASS $1"; else say "FAIL $1 (wanted '$2', got '$(tr '\n' ' ' <<<"$3" | head -c 150)')"; bad=1; fi; }
if [ -n "$up" ]; then
	say "the new system answered after $(el)s"
	B0=$B1; B1=$(N 'cat /proc/sys/kernel/random/boot_id'); ck "a real restart happened (new kernel session)" yes "$([ -n "$B1" ] && [ "$B1" != "$B0" ] && echo yes || echo no)"
	ck "our one-time script ran once and cleaned up before the switch" "1 1 1" "$(N 'for x in "removed itself and checked" "nothing is left in storage" "coldtest: switching"; do dmesg | grep -c "$x"; done' | tr '\n' ' ' | sed 's/ $//')"
	ck "the original modem programs never started in this session" 0 "$(N 'dmesg | sed "/ramsys: disconnecting/q" | grep -cE "ccci_mdinit|ccci_fsd\]"')"
	for i in $(seq 1 12); do miss=$(N 'for m in $(cat /etc/modules.d/10-telstra); do grep -q "^$(echo $m | tr - _) " /proc/modules || echo -n "$m "; done; echo checked'); [ "$miss" = checked ] && break; sleep 5; done
	ck "our system loaded all 47 router drivers by itself (missing ones are listed)" "47 checked" "$(N 'wc -l < /etc/modules.d/10-telstra' | tr -d ' ') $miss"
	ck "hw_nat is loaded" 1 "$(N 'grep -c "^hw_nat " /proc/modules')"
	# the checks above are reported, but only the safety checks below decide whether the Wi-Fi and mobile tests may run
	early=$bad; bad=0; say "kernel log still starts at the beginning of this start: $(N 'dmesg | grep -c "Booting Linux"') (0 = early lines are gone, so the log checks above can fail for that reason alone)"
	ck "runs from memory" tmpfs "$(N "awk '\$2==\"/\"{t=\$3} END{print t}' /proc/mounts")"
	ck "no storage is mounted" 0 "$(N "grep -cE '^/dev/(root|block|mmc|vd|loop)| (squashfs|ext4|overlay) ' /proc/mounts")"
	ck "no ext4 filesystem is active" "features" "$(N 'ls /sys/fs/ext4')"
	ck "every storage device is locked (number NOT locked)" 0 "$(N 'n=0; for d in /sys/class/block/*; do case ${d##*/} in ram*|zram*) continue;; loop*) [ "$(cat $d/size)" = 0 ] && continue;; esac; [ "$(cat $d/ro)" = 1 ] || n=$((n+1)); done; echo $n')"
	ck "watchdog is running" 1 "$(N 'ubus call system watchdog' | grep -c '"running"')"
	ck "firewall blocks by default" DROP "$(N "iptables -S INPUT | sed -n '1s/.* //p'")"
	ck "wired ports are in the home network" "eth0 eth1" "$(N 'echo $(ls /sys/class/net/br-lan/brif | grep "^eth")')"
	N 'echo "## ports"; for d in /sys/class/net/*; do echo "${d##*/} $(cat $d/operstate)"; done; echo "## memory"; free; echo "## locked"; for d in /sys/class/block/mmcblk0* /sys/class/block/loop0; do echo "${d##*/} $(cat $d/ro)"; done; echo "## watchdog"; ubus call system watchdog; echo "## processes"; ps w' > "$OUT/new-system.txt"
	N dmesg > "$OUT/kernel-log-PRIVATE.txt"; say "kernel problems seen: $(grep -cE 'Oops|BUG:|WARNING:|Kernel panic' "$OUT/kernel-log-PRIVATE.txt")"
	grep -E 'ramsys:' "$OUT/kernel-log-PRIVATE.txt" >> "$OUT/summary.txt"
	for i in $(seq 1 20); do [ "$(N "iptables -S INPUT | sed -n '1s/.* //p'")" = DROP ] && break; sleep 3; done; sleep 50; ck "still running after 50s (longer than the 30s watchdog)" "$B1" "$(N 'cat /proc/sys/kernel/random/boot_id')"
	if [ "$MODE" = wifi ] && [ $bad = 0 ]; then
		say "wired checks passed and saved. Starting the Wi-Fi test"
		N '(sh /ram/wifi-test.sh </dev/null >/dev/null 2>&1 &)'
		t1=$(el); while [ $(( $(el)-t1 )) -lt 120 ]; do N 'cat /tmp/wifi-test.log' > "$OUT/wifi-test.log"; grep -q ' finished$' "$OUT/wifi-test.log" && break; sleep 4; done
		cat "$OUT/wifi-test.log" | tee -a "$OUT/summary.txt"
		ck "the Wi-Fi script finished without errors" "1 0" "$(grep -c ' finished$' "$OUT/wifi-test.log") $(grep -c 'FAIL' "$OUT/wifi-test.log")"
		ck "both radios are in the home network" "eth0 eth1 ra0 rai0" "$(N 'echo $(ls /sys/class/net/br-lan/brif)')"
		if [ -z "$VM" ]; then
			N dmesg > "$OUT/kernel-log-wifi-PRIVATE.txt"; sed -n '/ramwifi: start/,$p' "$OUT/kernel-log-wifi-PRIVATE.txt" > "$W/wl"
			ck "5 GHz calibration loaded from our copy" 1 "$(grep -c 'Load EEPROM Buffer from /mnt/vendor/nvcfg/e2p-5g' "$W/wl")"
			ck "2.4 GHz calibration loaded from our copy" 1 "$(grep -c 'Load EEPROM Buffer from /mnt/vendor/nvcfg/e2p-2g' "$W/wl")"
			ck "settings loaded and radio setup done on both" "2 2" "$(grep -c 'load l1profile succeed' "$W/wl") $(grep -c 'EEPROM Init Done' "$W/wl")"
			ck "no serious kernel problems" 0 "$(grep -cE 'Oops|BUG:|Kernel panic|Call trace' "$W/wl")"
			echo; echo ">>> NOW connect a phone to your Wi-Fi (no internet is normal). If you have two Wi-Fi names, try both. <<<"
		fi
		seen24=0; seen5=0; t1=$(el); lim=90; [ -n "$VM" ] && lim=5
		while [ $(( $(el)-t1 )) -lt $lim ] && [ "$(el)" -lt $((SEC-45)) ]; do
			c=$(N 'for i in ra0 rai0; do p=$(($(cat /sys/class/net/$i/brport/port_no))); brctl showmacs br-lan | awk -v p=$p "\$1==p && \$3==\"no\"{n++} END{printf \"%d \", n}"; done'); set -- $c 0 0
			[ "$1" -gt "$seen24" ] 2>/dev/null && seen24=$1; [ "$2" -gt "$seen5" ] 2>/dev/null && seen5=$2; sleep 5
		done
		say "most Wi-Fi devices seen at once: 2.4 GHz $seen24, 5 GHz $seen5 (information only)"
		if [ -z "$VM" ]; then
			N dmesg > "$OUT/kernel-log-wifi-PRIVATE.txt"; sed -n '/ramwifi: start/,$p' "$OUT/kernel-log-wifi-PRIVATE.txt" > "$W/wl"
			k24=$(grep -c 'AP SETKEYS DONE(ra0)' "$W/wl"); k5=$(grep -c 'AP SETKEYS DONE(rai0)' "$W/wl")
			say "secure Wi-Fi sign-ins completed: 2.4 GHz $k24, 5 GHz $k5"
			[ "$k24" -gt 0 ] && say "PASS a device signed in on 2.4 GHz" || say "NOT TESTED no device signed in on 2.4 GHz"
			[ "$k5" -gt 0 ] && say "PASS a device signed in on 5 GHz" || say "NOT TESTED no device signed in on 5 GHz"
			[ $((k24+k5)) -gt 0 ] || { say "FAIL no device signed in to Wi-Fi"; bad=1; }
		fi
		ck "storage is still locked (number NOT locked)" 0 "$(N 'n=0; for d in /sys/class/block/*; do case ${d##*/} in ram*|zram*) continue;; loop*) [ "$(cat $d/size)" = 0 ] && continue;; esac; [ "$(cat $d/ro)" = 1 ] || n=$((n+1)); done; echo $n')"
		ck "still no ext4 filesystem active" features "$(N 'ls /sys/fs/ext4')"
		ck "watchdog still running, no restart" "1 $B1" "$(N 'ubus call system watchdog' | grep -c '"running"') $(N 'cat /proc/sys/kernel/random/boot_id')"
	elif [ "$MODE" = wifi ]; then say "the Wi-Fi test was skipped because a wired check failed"
	elif [ "$MODE" = modem ] && [ $bad = 0 ]; then
		ck "the modem copies are complete and checked" yes "$(N '[ -e /ram/modem/OK ] && echo yes || dmesg | grep "modem copy problem" | tail -n 3')"
		if [ $bad = 0 ]; then
			say "wired checks passed and saved. Starting the modem test (this can take several minutes)"
			N "(${VM:+MT_VM=1 MT_CASE=${RAMTEST_CASE:-good}} sh /ram/modem-test.sh </dev/null >/dev/null 2>&1 &)"
			while [ "$(el)" -lt $((SEC-70)) ]; do N 'cat /tmp/modem-test.log' > "$OUT/new.log" && [ -s "$OUT/new.log" ] && mv "$OUT/new.log" "$OUT/modem-test.log"; grep -q ' finished$' "$OUT/modem-test.log" 2>/dev/null && break; sleep 5; done
			grep -q ' finished$' "$OUT/modem-test.log" 2>/dev/null || { say "FAIL the modem test did not finish in time; turning the modem off"; bad=1; N 'kill $(pidof ccci_mdinit)'; sleep 5; }
			cat "$OUT/modem-test.log" | tee -a "$OUT/summary.txt"
			N 'cat /tmp/modem-private.log' > "$OUT/modem-PRIVATE.txt"; N dmesg > "$OUT/kernel-log-modem-PRIVATE.txt"
			# a short version that is safe to share: only modem start/stop and channel lines, long numbers hidden, no file names or device data
			sed -n '/rammodem: start/,$p' "$OUT/kernel-log-modem-PRIVATE.txt" | grep -E 'rammodem:|\[ccci[0-9]/(fsm|mcd|chr|pot)\]' | grep -v ccci_fsd | sed -E 's/[0-9a-fA-F]{10,}/<num>/g' | head -n 400 > "$OUT/modem-lines.txt"
			for s in "MODEM READY" "RADIO ON" "SIM ready" "HOME NETWORK" "CONNECTED" "INTERNET WORKS"; do
				[ -n "$VM" ] && [ "$s" = "INTERNET WORKS" ] && continue
				grep -q "s $s" "$OUT/modem-test.log" && say "PASS stage: $s" || { say "NOT REACHED stage: $s"; bad=1; }
			done
			ck "the modem test finished without errors" "1 0" "$(grep -c ' finished$' "$OUT/modem-test.log") $(grep -c 'FAIL' "$OUT/modem-test.log")"
			ck "no modem program is running" 0 "$(N 'n=0; for p in ccci_mdinit ccci_fsd mtk_netagent nvram_daemon mipc_wan_cli; do pidof $p >/dev/null && n=$((n+1)); done; echo $n')"
			[ -n "$VM" ] || ck "the modem is off" off "$(N '[ "$(cut -c5 /sys/kernel/ccci/boot)" = 4 ] && echo on || echo off')"
			ck "no serious kernel problems during the modem test" 0 "$(sed -n '/rammodem: start/,$p' "$OUT/kernel-log-modem-PRIVATE.txt" | grep -cE 'Oops|BUG:|Kernel panic|Call trace')"
		else say "the modem was not started"; fi
		ck "storage is still locked (number NOT locked)" 0 "$(N 'n=0; for d in /sys/class/block/*; do case ${d##*/} in ram*|zram*) continue;; loop*) [ "$(cat $d/size)" = 0 ] && continue;; esac; [ "$(cat $d/ro)" = 1 ] || n=$((n+1)); done; echo $n')"
		ck "still no ext4 filesystem active" features "$(N 'ls /sys/fs/ext4')"
		ck "watchdog still running, no restart" "1 $B1" "$(N 'ubus call system watchdog' | grep -c '"running"') $(N 'cat /proc/sys/kernel/random/boot_id')"
	elif [ "$MODE" = modem ]; then say "the modem test was skipped because a wired check failed"
	elif [ "$MODE" = full ] && [ $bad = 0 ]; then
		say "wired checks passed and saved. Waiting for mobile internet and Wi-Fi"
		t1=$(el); st=""; while [ $(( $(el)-t1 )) -lt 240 ]; do
			st=$(N 'echo "$([ -e /tmp/telstra/OK ] && echo data-ok || echo data-not-ok) wan=$(ubus call network.interface.wan status | jsonfilter -e @.up) $(echo $(ls /sys/class/net/br-lan/brif))"')
			[ "$st" = "data-ok wan=true eth0 eth1 ra0 rai0" ] && break; [ -n "$st" ] || join; sleep 5
		done
		say "ready after $(( $(el)-t1 ))s of waiting"
		ck "modem data checked, mobile internet connected, both Wi-Fi radios on" "data-ok wan=true eth0 eth1 ra0 rai0" "$st"
		case "$st" in *wan=true*) wan=1;; *) wan=""; say "mobile error: $(N 'ubus call network.interface.wan status | jsonfilter -e "@.errors[0].code"')"; N 'dmesg | grep telstra-data | tail -n 4; logread | grep -E "telstra(-wifi)?:|netifd: wan" | tail -n 12' | sed -E 's/([0-9]{1,3}\.){3}[0-9]{1,3}/<ip>/g; s/[0-9]{8,}/<num>/g' | tee -a "$OUT/summary.txt";; esac
		hk0=$(N 'echo "$([ -e /ram/want-nohwnat ] && echo wanted || echo not-wanted) $(grep -c "^hw_nat " /proc/modules)"'); ck "the original traffic driver is in use, with its normal settings" "not-wanted 1" "$hk0"
		ck "modem and cooling programs are running" "ccci_fsd ccci_mdinit mtk_netagent thermal_core" "$(N 'for p in ccci_fsd ccci_mdinit mtk_netagent thermal_core; do pidof $p >/dev/null && echo $p; done' | tr '\n' ' ' | sed 's/ $//')"
		ck "internet sharing (NAT) is active" yes "$(N 'iptables -t nat -S | grep -q "POSTROUTING -o ccmni" && echo yes')"
		temps(){ N 'for z in /sys/class/thermal/thermal_zone*; do case "$(cat $z/type)" in soc_max|ltepa_ntc|nrpa_ntc|rf_ntc|md_rf|pmic) echo -n "$(cat $z/type)=$(( $(cat $z/temp) / 1000 )) ";; esac; done'; }
		if [ -z "$VM" ]; then
			ck "modem overheating limits (82, 90, 100 C on both amplifiers)" "82000 90000 100000 82000 90000 100000" "$(N 'for z in /sys/class/thermal/thermal_zone*; do case "$(cat $z/type)" in ltepa_ntc|nrpa_ntc) for t in 0 1 2; do cat $z/trip_point_${t}_temp; done;; esac; done' | tr '\n' ' ' | sed 's/ $//')"
			say "temperatures (C): $(temps)"
			if [ -n "$wan" ]; then
				say "mobile status (for comparison only): $(N 'telstra-cli --show_register_detail' | grep -oE '(rat|endc|dcnr_restricted|nr_available):[0-9]+' | tr '\n' ' ')"
				p=$(ping -n -c 20 -i 0.5 1.1.1.1 2>/dev/null | tail -n 2 | tr '\n' ' '); say "ping from this Mac over Wi-Fi: ${p:-no answer}"
				case "$p" in *" 0.0% packet loss"*|*" 5.0% packet loss"*|*" 10.0% packet loss"*) say "PASS this Mac has internet through the new system";; *) say "FAIL this Mac has no good internet through the new system"; bad=1;; esac
				ck "DNS works through the router" yes "$(dig +short +time=5 +tries=2 openwrt.org @$R 2>/dev/null | grep -qE "^[0-9.]+$" && echo yes)"
				if command -v curl >/dev/null; then
					say "speed test (downloads up to 50 MB from Cloudflare)"
					( curl -4 -s -o /dev/null -m 40 -w '%{http_code} %{size_download} %{speed_download}' 'https://speed.cloudflare.com/__down?bytes=50000000' 2>/dev/null > "$W/speed" ) & cp=$!
					while kill -0 $cp 2>/dev/null; do x=$(temps); [ -n "$x" ] && echo "$x" >> "$OUT/temps-during-download.txt"; sleep 1; done; wait $cp
					v=$(cat "$W/speed"); set -- $v 0 0 0
					say "highest temperatures during the download ($(wc -l < "$OUT/temps-during-download.txt" 2>/dev/null | tr -d ' ') readings, C): $(awk '{for(i=1;i<=NF;i++){split($i,a,"="); if(!(a[1] in m)||a[2]+0>m[a[1]])m[a[1]]=a[2]+0}} END{for(k in m)printf "%s=%d ",k,m[k]}' "$OUT/temps-during-download.txt" 2>/dev/null)"
					if [ "$1" = 200 ] && [ "${2%%.*}" -ge 5000000 ]; then say "download speed: $(awk -v b="${3%%.*}" 'BEGIN{printf "%.1f", b*8/1000000}') Mbit/s (${2%%.*} bytes)"
					else say "FAIL the speed test did not work (HTTP $1, ${2%%.*} bytes)"; bad=1; fi
					say "temperatures after the download (C): $(temps)"
				else say "NOTE curl is not installed, so the speed test was skipped"; fi
			fi
			ck "LuCI answers (login page)" 403 "$(curl -s -o /dev/null -m 15 -w '%{http_code}' http://$R/cgi-bin/luci/)"
			m24=0; m5=0; t1=$(el); while [ $(( $(el)-t1 )) -lt 25 ]; do
				c=$(N 'for i in ra0 rai0; do p=$(($(cat /sys/class/net/$i/brport/port_no))); brctl showmacs br-lan | awk -v p=$p "\$1==p && \$3==\"no\"{n++} END{printf \"%d \", n}"; done'); set -- $c 0 0
				[ "$1" -gt "$m24" ] 2>/dev/null && m24=$1; [ "$2" -gt "$m5" ] 2>/dev/null && m5=$2; sleep 5
			done
			say "most Wi-Fi devices seen at once: 2.4 GHz $m24, 5 GHz $m5"
			[ $((m24+m5)) -gt 0 ] && say "PASS a device used the new system's Wi-Fi" || { say "FAIL no device used Wi-Fi"; bad=1; }
			badpages(){ N 'echo $(( $(dmesg | grep -c "Bad page state") + ( $(cat /proc/sys/kernel/tainted) & 160 ) ))'; }
			say "speed-up setting in the driver files: $(N 'grep -h "^WHNAT=" /tmp/telstra-wifi/*.dat' | tr '\n' ' '); radio starts since the new system started: $(N 'dmesg | sed -n "/ramsys: starting/,\$p" | grep -c "main_virtual_if_open"')"
			ck "no memory errors before the steady traffic" 0 "$(badpages)"
			#SOAK-START
			# the radios are never touched: 5 GHz, then 2.4 GHz (another name, this test only), then 5 GHz again
			band(){ system_profiler SPAirPortDataType 2>/dev/null | awk '/Current Network Information:/{f=1} f&&/Channel:/{print ($0 ~ /5GHz/ ? 5 : ($0 ~ /2GHz/ ? 2 : 0)); d=1; exit} END{if(!d)print 0}'; }
			ALL="$OUT/kernel-log-all-PRIVATE.txt"; gaps=0; : > "$ALL"
			klog(){ # add only the new kernel lines; a gap means that lines were lost in between
				N dmesg > "$W/d"; [ "$(wc -l < "$W/d")" -ge 100 ] || return 0
				if [ ! -s "$ALL" ]; then cat "$W/d" > "$ALL"; return 0; fi
				LASTL="$(tail -n 1 "$ALL")" awk 'BEGIN{l=ENVIRON["LASTL"]} f{print} $0==l{f=1} END{exit !f}' "$W/d" > "$W/n" && cat "$W/n" >> "$ALL" || { gaps=$((gaps+1)); cat "$W/d" >> "$ALL"; }
			}
			ALIVE='cut -d. -f1 /proc/uptime > /tmp/alive.n && mv /tmp/alive.n /tmp/alive'
			useband(){ NET=$1; t1=$(el); lastjoin=0; while [ $(( $(el)-t1 )) -lt 100 ]; do [ "$(band)" = "$2" ] && [ -n "$(N "$ALIVE; echo ok")" ] && return 0; join; sleep 4; done; return 1; }
			changes(){ N 'echo $(cat /sys/class/net/ra0/carrier_changes /sys/class/net/rai0/carrier_changes)'; }
			# if this Mac loses contact for 7 minutes, the router restarts by itself instead of waiting for the one-hour timer
			w=$(N "$ALIVE; (setsid sh -c 'echo \$\$ > /tmp/alive.pid; while sleep 20; do a=\$(cat /tmp/alive); n=\$(cut -d. -f1 /proc/uptime); [ \$((n-a)) -gt 420 ] && { echo ramsys: no contact for 7 minutes, restarting > /dev/kmsg; : > /tmp/ram-restart-now; exit; }; done' </dev/null >/dev/null 2>&1 &); sleep 1; p=\$(cat /tmp/alive.pid) && kill -0 \$p && [ -s /tmp/alive ] && echo armed")
			ck "the no-contact restart is armed" armed "$w"
			klog; c0=$(changes); s0=$(el); third=$(( (SEC-300-s0)/3 )); total=0; ok5=0; ok2=0; other=0; refused=0; fails=0; drops=0; be=0; halt=""; [ "$w" = armed ] || halt=not-armed
			 pn=0; : > "$OUT/soak.txt"; : > "$OUT/ping-PRIVATE.txt"
			say "long test: 5 GHz, 2.4 GHz, 5 GHz, about $((third/60)) minutes each; at most $MAXDL downloads of 25 MB"
			for ph in "OpenWrt 5" "OpenWrt-24 2" "OpenWrt 5"; do
				[ -z "$halt" ] || break
				set -- $ph; pn=$((pn+1)); pend=$((s0+third*pn)); want=$2
				if ! useband "$1" "$want"; then say "FAIL part $pn: this Mac could not move to $1"; bad=1; continue; fi
				say "part $pn: on $1 ($([ "$want" = 2 ] && echo 2.4 || echo 5) GHz)"
				while [ -z "$halt" ] && [ $total -lt $MAXDL ] && [ "$(el)" -lt $((pend-110)) ]; do
					total=$((total+1)); g1=$(band)
					v=$(curl -4 -s -o /dev/null -m 60 -w '%{http_code} %{size_download} %{speed_download}' 'https://speed.cloudflare.com/__down?bytes=25000000' 2>/dev/null); set -- $v 0 0 0
					code=$1; bytes=${2%%.*}; mbit=$(awk -v b="${3%%.*}" 'BEGIN{printf "%.1f", b*8/1000000}'); g2=$(band)
					be=""; miss=0; t1=$(el); while [ $(( $(el)-t1 )) -lt 90 ]; do
						be=$(N "$ALIVE; "'echo $(( $(dmesg | grep -c "Bad page state") + ( $(cat /proc/sys/kernel/tainted) & 160 ) ))'); case "$be" in ''|*[!0-9]*) be=""; miss=$((miss+1)); join; sleep 3;; *) break;; esac
					done
					[ $miss -ge 2 ] && drops=$((drops+1)); tp=$(temps); hot=$(echo "$tp" | tr ' ' '\n' | awk -F= '$2+0>m{m=$2+0} END{print m+0}'); mem=$(N "awk '/^MemAvailable/{print int(\$2/1024)}' /proc/meminfo")
					echo "$(date +%H:%M:%S) download $total part $pn band $g1/$g2 HTTP $code bytes $bytes Mbit/s $mbit memory-errors ${be:-no-answer} missed-replies $miss free-MiB ${mem:-?} $tp" >> "$OUT/soak.txt"
					if [ -z "$be" ]; then halt=lost; say "FAIL download $total: our system stopped answering over Wi-Fi"; break; fi
					if [ "$be" != 0 ]; then halt=memory; say "FAIL download $total: $be memory error(s) or crash flags"; break; fi
					if [ "$hot" -ge 85 ]; then halt=hot; say "FAIL download $total: too hot ($hot C), stopping the downloads"; break; fi
					if [ "$code" = 403 ] || [ "$code" = 429 ]; then refused=$((refused+1)); say "NOTE download $total: the test server refused it (HTTP $code); not counted"
					elif [ "$code" != 200 ] || [ "$bytes" -lt 25000000 ]; then fails=$((fails+1)); say "FAIL download $total: not complete (HTTP $code, $bytes bytes)"
					elif [ "$g1$g2" = 55 ]; then ok5=$((ok5+1)); elif [ "$g1$g2" = 22 ]; then ok2=$((ok2+1)); else other=$((other+1)); fi
					[ $((total%4)) = 0 ] && say "after $total downloads: 5 GHz $ok5, 2.4 GHz $ok2 complete; last $mbit Mbit/s; free memory ${mem:-?} MiB; hottest $hot C"
					klog; ping -n -c $PINGS -i 1 1.1.1.1 >> "$OUT/ping-PRIVATE.txt" 2>/dev/null
					if [ "$(band)" != "$want" ]; then say "NOTE this Mac left the network of part $pn; joining it again"; useband "$NET" "$want" || { say "FAIL part $pn: could not go back to $NET"; bad=1; break; }; fi
				done
				[ -z "$halt" ] || break
			done
			NET=OpenWrt; klog
			say "downloads: 5 GHz $ok5, 2.4 GHz $ok2, band unclear $other, refused by the test server $refused, failed $fails; connection drops $drops; stopped early: ${halt:-no}"
			ck "no failed download, no connection drop, no memory error" "0 0 0 no" "$fails $drops ${be:-no-answer} ${halt:-no}"
			ck "enough complete downloads (5 GHz at least $MIN5, 2.4 GHz at least $MIN2)" yes "$([ $ok5 -ge $MIN5 ] && [ $ok2 -ge $MIN2 ] && echo yes || echo "5 GHz $ok5, 2.4 GHz $ok2")"
			say "ping: $(awk '/packets transmitted/{s+=$1; r+=$4} /time=/{split($0,a,"time="); t=a[2]+0; n++; x+=t; if(t>m)m=t; if(t>150)b++; if(t>500)c++} END{printf "sent %d, answered %d, average %.0f ms, highest %.0f ms, over 150 ms: %d, over 500 ms: %d", s, r, (n?x/n:0), m, b, c}' "$OUT/ping-PRIVATE.txt")"
			ck "ping loss is 2% or less (and pings were really sent)" yes "$(awk -v m=$MINPING '/packets transmitted/{s+=$1; r+=$4} END{print (s>=m && (s-r)*100<=2*s) ? "yes" : "no, sent " s+0 ", answered " r+0}' "$OUT/ping-PRIVATE.txt")"
			ck "the kernel log has no gaps and no serious problems (lines over 100, gaps, problems)" "yes 0 0" "$([ "$(wc -l < "$ALL")" -ge 100 ] && echo yes || echo no) $gaps $(grep -cE 'Oops|BUG:|Kernel panic|Call trace|Bad page state' "$ALL")"
			c1=$(changes); ck "neither radio went down during the long test (counters unchanged)" "${c0:-no-first-reading}" "$c1"
			say "fast-path messages in the kernel log: $(grep -c set_wifi_info "$ALL") (information only)"
			say "helper processor: watchdog events $(grep -c scp_A_wdt_handler "$ALL"), mailbox errors $(grep -c 'MBOX Error' "$ALL"); Invalid type(32): $(grep -cF 'Invalid type(32)' "$ALL")"
			#SOAK-END
						radios(){ sed -n '/ramsys: starting/,$p' "$1" | awk '/rai0: ===> main_virtual_if_open/{a++} /[^i]ra0: ===> main_virtual_if_open/{b++} /rai0: ===> main_virtual_if_close/{c++} /[^i]ra0: ===> main_virtual_if_close/{d++} /main_virtual_if_open/{o=1} /main_virtual_if_close/{if(o)x=1} END{print a+0, b+0, c+0, d+0, (x?"restarted":"not-restarted")}'; }
			# 5 GHz starts, 2.4 GHz starts, 5 GHz stops, 2.4 GHz stops. A cold start has no takeover, so there must be no stops at all
			ck "each radio started once and was never restarted" "1 1 0 0 not-restarted" "$(radios "$ALL")"
			say "final temperatures (C): $(temps)"
		fi
		[ -z "$wan" ] || ck "mobile internet stayed connected" true "$(N 'ubus call network.interface.wan status | jsonfilter -e @.up')"
		ck "IMEI, calibration and activation copies unchanged" same "$(N '/usr/sbin/telstra-sigs | cmp -s - /tmp/telstra/sigs && echo same')"
		N dmesg > "$OUT/kernel-log-full-PRIVATE.txt"; N logread > "$OUT/system-log-full-PRIVATE.txt"
		ck "kernel memory-error and crash flags are clear" 0 "$(N 'echo $(( $(cat /proc/sys/kernel/tainted) & 160 ))')"
		ck "kernel log saved (100+ lines), no serious kernel problems in it" "yes 0" "$([ "$(wc -l < "$OUT/kernel-log-full-PRIVATE.txt")" -ge 100 ] && echo yes || echo no) $(grep -cE 'Oops|BUG:|Kernel panic|Call trace|Bad page state' "$OUT/kernel-log-full-PRIVATE.txt")"
		N '/etc/init.d/telstra-modem stop'; sleep 8
		ck "modem programs stopped" none "$(N 'pidof ccci_mdinit ccci_fsd mtk_netagent thermal_core || echo none')"
		ck "the modem is off" off "$(N '[ "$(/usr/sbin/telstra-state)" = 4 ] && echo on || echo off')"
		ck "storage is still locked (number NOT locked)" 0 "$(N 'n=0; for d in /sys/class/block/*; do case ${d##*/} in ram*|zram*) continue;; loop*) [ "$(cat $d/size)" = 0 ] && continue;; esac; [ "$(cat $d/ro)" = 1 ] || n=$((n+1)); done; echo $n')"
		ck "still no ext4 filesystem active" features "$(N 'ls /sys/fs/ext4')"
		ck "watchdog still running, no restart" "1 $B1" "$(N 'ubus call system watchdog' | grep -c '"running"') $(N 'cat /proc/sys/kernel/random/boot_id')"
	elif [ "$MODE" = full ]; then say "the full test was skipped because a wired check failed"; fi
elif [ -n "$never" ]; then say "FAIL the router never went down, so the test did not start. It is removed below"; bad=1
elif [ -n "$oldback" ]; then say "FAIL our system was not seen; the ORIGINAL system is back after ${oldback}s. The reason is read below"; bad=1
else say "FAIL neither system answered within 7 minutes. Still watching for the original system"; bad=1; fi
# --- restart: ask for it now (the timer stays as a backup), and watch when the new system really stops answering
clock(){ date -r $((T0+$1)) +%H:%M:%S; }
req=""; seen=""; [ -n "$up" ] && [ "$(N 'cat /proc/sys/kernel/random/boot_id')" = "$B1" ] && seen=$(el); [ -n "$seen" ] || say "our system does not answer at the end of the tests"
if [ -n "$up" ] && [ -z "${RAMTEST_NOREQ:-}" ]; then
	b=$(el); if [ "$(N ': > /tmp/ram-restart-now && echo asked')" = asked ]; then req=$b; say "tests finished: asked the router to restart now (it normally takes 1-2 minutes)"; else say "NOTE could not ask for a restart; waiting for the timer"; fi
fi
say "backup timer: about $(clock $SEC). Please do NOT unplug the router before $(clock $LATE), unless this script tells you to"
back=$oldback; told=""; note=0; forgot=""; cyc=$(el)
while [ -z "$back" ] && [ "$(el)" -lt $GIVEUP ]; do
	if [ -n "$up" ] && [ "$(N 'cat /proc/sys/kernel/random/boot_id')" = "$B1" ]; then seen=$(el)
	elif isold; then back=$(el); break
	elif [ $(( $(el)-${seen:-0} )) -ge 25 ]; then
		if [ -n "$req" ] || [ "$(el)" -ge $SEC ]; then
			[ -n "$forgot" ] || { forget; forgot=1; cyc=$(el); networksetup -setairportpower $IF off; sleep 2; networksetup -setairportpower $IF on; }
			[ $(( $(el)-cyc )) -ge 75 ] && { cyc=$(el); networksetup -setairportpower $IF off; sleep 2; networksetup -setairportpower $IF on; }
		elif [ -z "$up" ] || [ -z "$forgot" ]; then join; fi
	fi
	e=$(el)
	if [ $e -ge $((note+30)) ]; then note=$e
		if [ -n "$seen" ] && [ $((e-seen)) -lt 20 ]; then echo "[$(date +%H:%M:%S)] our system is still running normally; the backup timer restarts it at about $(clock $SEC)"
		else echo "[$(date +%H:%M:%S)] no answer yet (last answer from our system: $([ -n "$seen" ] && clock $seen || echo none)); this is normal while it restarts. Do not unplug it before $(clock $LATE)"; fi
	fi
	[ $e -ge $LATE ] && [ -z "$told" ] && { told=1; say "NOT BACK after $WAITMIN minutes: the router may need its power unplugged for 10 seconds. Still waiting."; }
	sleep 3
done
if [ -z "$back" ]; then say "FAIL the original system is not back yet"; bad=1
else
	say "the original system is back after ${back}s; our system last answered at ${seen:-never}s; restart asked at ${req:-not asked}s; timer ${SEC}s"
	if [ -n "$told" ]; then say "FAIL it only came back after the power-cycle message"; bad=1
	elif [ -n "$req" ]; then
		# it must stop answering soon after we asked, and not before
		if [ "${seen:-0}" -le $((req+30)) ] && [ "${seen:-0}" -ge $((req-15)) ] && [ $((back-req)) -le 300 ]; then say "PASS it restarted by itself when asked"
		else say "FAIL the restart did not follow our request (our system stopped at ${seen:-?}s, the request was at ${req}s)"; bad=1; fi
	elif [ -z "$seen" ]; then say "NOT PROVEN our system never answered, so the reason for the restart is unknown"; bad=1
	elif [ "$seen" -lt $((SEC-30)) ]; then say "FAIL our system stopped answering $((SEC-seen))s before the timer: power cycle, freeze or unexpected restart"; bad=1
	else say "PASS it kept running until the timer restarted it"; fi
fi
# --- the original system is back: log in again, check that nothing is left, and read why (only small reads)
if [ -n "$back" ]; then
	forget; sleep 20; ok=""; for i in $(seq 1 10); do
		# only send the password when the router answers with its saved identity, and never again after it was refused
		if isold; then "${OLD[@]}" "${OLDAUTH[@]}" -M -S "$CTL" -fN root@$R 2> "$W/login.err" && { ok=1; break; }; grep -q 'Permission denied' "$W/login.err" && { say "the router refused the password; not trying again"; break; }
		else wifi_cycle; sleep 20; fi; sleep 5
	done
	if [ -z "$ok" ]; then say "FAIL could not log in for the cleanup check. Run cold-remove.sh by hand"; bad=1
	else
		O 'cat > /tmp/cold-remove.sh' < cold-remove.sh; ck "cleanup checked: nothing from the test is stored" "REMOVED: nothing from the cold-start test is left in storage" "$(O 'sh /tmp/cold-remove.sh; rm -f /tmp/cold-remove.sh' </dev/null 2>&1 | tail -n 1)"
		ck "the original system runs from its own partition, activation OK" "19.07.7 root=/dev/mmcblk0p41 success" "$(O 'echo "$(sed -n "s/^DISTRIB_RELEASE=.\(.*\)./\1/p" /etc/openwrt_release) $(tr " " "\n" < /proc/cmdline | grep ^root= | tail -1) $(cat /proc/ccci_res)"' </dev/null)"
		ck "settings storage has no errors" 0 "$(O 'd=$(awk "\$2==\"/overlay\"{print \$1}" /proc/mounts); cat /sys/fs/ext4/${d##*/}/errors_count' </dev/null)"
		ck "the security fixes are still on (services off, rules)" "off off 4 4" "$(O 'echo "$(pidof wfa_dut >/dev/null && echo ON || echo off) $(pidof modem_webapi >/dev/null && echo ON || echo off) $(iptables -S input_rule | grep -c limit-local-services) $(ip6tables -S input_rule | grep -c limit-local-services)"' </dev/null)"
		O 'dmesg | grep -E "coldtest:|ramsys:|ramguard:"' </dev/null | tail -n 12 | tee -a "$OUT/summary.txt"
		P1=$(O "$LOGPOS" </dev/null); say "crash-log position after the test: $P1 ($([ "$P1" = "$P0" ] && echo 'unchanged' || echo 'CHANGED: a new entry was saved'))"
	fi
fi
[ "${early:-0}" = 0 ] || bad=1
[ $bad = 0 ] && say "RESULT: ALL PASSED" || say "RESULT: SOME CHECKS FAILED"
echo; echo "Results: $OUT   (files with PRIVATE in the name can contain Wi-Fi or device details: do not post them publicly)"; exit $bad
