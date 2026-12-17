#!/bin/bash
# INSTALL FROM LINUX, BY CABLE. Made by flash/linux/make.py from the Mac installer (flash/mac/make.py), which was made from
# COLD-START TEST, made from ram/mac/run-test-mac.sh by cold/mac/make.py. It installs the one-time test, restarts the router, tests and cleans up.
# The same steps and checks as the Mac installer, over a network cable, in stages (run them in this order):
#   STAGE=dry ./run-install-linux.sh     copies and checks everything, writes nothing, restarts nothing
#   STAGE=cold ./run-install-linux.sh    cold start into memory, every check before the write, then back to the original system
#   STAGE=check ./run-install-linux.sh   the same, plus the flasher's read-only check of rootfs_b. Nothing is written
#   STAGE=flash ./run-install-linux.sh   the same, then, only after you type FLASH, writes rootfs_b (p41) ONLY
# Only /coldtest and one start script are written; both remove themselves. Router internet goes off until the router restarts by itself (about 10-15 minutes).
set -u; umask 077; cd "$(dirname "$(readlink -f "$0")")" || exit 1
NET=OpenWrt; STAGE=${STAGE:-}; [ -n "${DRYRUN:-}" ] && STAGE=dry
case "$STAGE" in dry|cold|check|flash) ;; *) echo "Choose a stage: STAGE=dry, then STAGE=cold, STAGE=check and STAGE=flash (see the top of this file). Nothing was changed."; exit 1;; esac
MODE=$(cat mode 2>/dev/null); R=192.168.1.1; PORT=22; SEC=300; LATE=900; GIVEUP=1500; WAITMIN=15; [ "$MODE" = wifi ] && SEC=480; [ "$MODE" = full ] || { echo "only for the full test"; exit 1; }; SEC=3600; LATE=3900; GIVEUP=4800; WAITMIN=65; MAXDL=32; MIN5=12; MIN2=6; PINGS=60; MINPING=300; PARTS="about an hour"; [ -f plan ] && . ./plan; [ "$MODE" = modem ] && { SEC=900; LATE=1500; GIVEUP=2400; WAITMIN=25; }; VM=${RAMTEST_VM:-}; PIN=$PWD/router_known_hosts; OLDAUTH=(-o PubkeyAuthentication=no -o NumberOfPasswordPrompts=1)
if [ -n "$VM" ]; then R=127.0.0.1; PORT=2201; SEC=${RAMTEST_SEC:-120}; PIN=$RAMTEST_PIN; OLDAUTH=(-i "$RAMTEST_OLDKEY" -o IdentitiesOnly=yes -o BatchMode=yes -o HostKeyAlgorithms=+ssh-rsa -o PubkeyAcceptedAlgorithms=+ssh-rsa); fi
for c in ssh ssh-keygen sha256sum timeout ip ping curl getent gzip tar awk grep; do command -v $c >/dev/null || { echo "STOPPED: please install '$c' first. Nothing was changed."; exit 1; }; done
sha256sum --quiet -c SHA256SUMS || { echo "STOPPED: the files did not copy correctly. Nothing was changed."; exit 1; }
[ "$(cat image.sum)" = 0000000000000000000000000000000000000000000000000000000000000000 ] && [ "$(gzip -dc new.img.gz | sha256sum | cut -d' ' -f1)" = "$(cat image.sum)" ] || { echo "STOPPED: this is not the expected image. Nothing was changed."; exit 1; }
[ "$(cat image.first)" = 17 ] || { echo "STOPPED: the write order is not the proven one. Nothing was changed."; exit 1; }
OUT=$PWD/results-$(date +%Y%m%d-%H%M%S); mkdir "$OUT"; W=$(mktemp -d); CTL=$W/c
say(){ echo "[$(date +%H:%M:%S)] $*" | tee -a "$OUT/summary.txt"; }
stop(){ say "STOPPED: $*"; say "The router was not restarted."; exit 1; }
cleanup(){ ssh -F /dev/null -S "$CTL" -O exit x >/dev/null 2>&1; rm -rf "$W"; }
trap cleanup EXIT
if [ -z "$VM" ]; then
	route=$(ip -o route get $R 2>/dev/null | head -1); dev=$(awk '{for(i=1;i<NF;i++) if($i=="dev") print $(i+1)}' <<<"$route")
	[ -n "$dev" ] || stop "there is no connection to the router"
	case " $route " in *" via "*) stop "the router is not reached directly ($dev). Turn off any VPN";; esac
	case "$dev" in tun*|wg*|tailscale*|docker*|veth*|virbr*|lo) stop "the connection uses $dev, not a network cable";; esac
	[ -e "/sys/class/net/$dev/wireless" ] || [ -e "/sys/class/net/$dev/phy80211" ] && stop "the connection uses Wi-Fi ($dev). Connect the cable and turn Wi-Fi off"
	[ "$(cat /sys/class/net/$dev/carrier 2>/dev/null)" = 1 ] || stop "no cable is connected on $dev"
	say "cable connection OK ($dev)"
fi
[ -n "${AVOID_HOST:-}" ] && ping -c 2 -W 1 "$AVOID_HOST" >/dev/null 2>&1 && stop "$AVOID_HOST answers: turn it off first (AVOID_HOST is an optional safety check)"
# a cable needs no network switching: these do nothing here, so the shared steps read the same as in the Mac version
join(){ :; }; forget(){ :; }; wifi_cycle(){ :; }; KEEPNET=""
# is the router reachable at all (used to see it go down for the restart); in the VM test, the forwarded SSH port
alive(){ if [ -n "$VM" ]; then timeout 5 bash -c 'exec 3<>/dev/tcp/$0/$1 && head -c 4 <&3' $R $PORT 2>/dev/null | grep -q SSH-; else ping -c 1 -W 1 $R >/dev/null 2>&1; fi; }
OLD=(ssh -F /dev/null -p $PORT -o StrictHostKeyChecking=yes -o UserKnownHostsFile="$PIN" -o GlobalKnownHostsFile=/dev/null -o ConnectTimeout=8 -o ServerAliveInterval=5 -o ServerAliveCountMax=3)
say "connecting (the router's saved identity is checked before your password is sent)"
"${OLD[@]}" "${OLDAUTH[@]}" -M -S "$CTL" -fN root@$R || stop "could not log in. If it said the host key failed, do not continue"
O(){ timeout 60 "${OLD[@]}" -S "$CTL" -o ControlMaster=no -o BatchMode=yes root@$R "$@"; }
B1=$(O 'cat /proc/sys/kernel/random/boot_id' </dev/null); [ -n "$B1" ] || stop "could not read the router's status"
MS0=$(O 'sha256sum /bin/modem_status 2>/dev/null | cut -d" " -f1' </dev/null)   # the router's own start file, which the image must carry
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
(cd "$W/b" && sha256sum system.tgz ram-switch.sh ramtest.pub params > SHA256SUMS) || stop "could not prepare the checksums"
CLEANTMP='rm -f /tmp/cold/system.tgz /tmp/cold/ram-switch.sh /tmp/cold/ramtest.pub /tmp/cold/params /tmp/cold/SHA256SUMS /tmp/cold/hook.sum /tmp/cold/S000zcoldtest /tmp/cold/cold-install.sh /tmp/cold/cold-remove.sh; rmdir /tmp/cold'
[ "$(O '[ -e /tmp/cold ] && echo yes || echo no' </dev/null)" = no ] || stop "/tmp/cold already exists on the router"
COPYFILE_DISABLE=1 tar --no-xattrs -C "$W/b" -cf "$W/b.tar" . && O 'mkdir /tmp/cold && tar -C /tmp/cold -xf -' < "$W/b.tar" || { O "$CLEANTMP" </dev/null; stop "could not copy the files to the router's memory"; }
[ "$(O 'cd /tmp/cold && sha256sum -c SHA256SUMS >/dev/null 2>&1 && echo "ok $(ls | wc -l) $(sha256sum S000zcoldtest | cut -d" " -f1)"' </dev/null)" = "ok 9 $HOOK" ] || { O "$CLEANTMP" </dev/null; stop "the copy on the router does not match"; }
[ "$(O 'for f in /coldtest /etc/rc.d/S000zcoldtest /etc/rc.d/.coldtest.tmp; do { [ -e $f ] || [ -L $f ]; } && echo $f; done; echo none' </dev/null)" = none ] || { O "$CLEANTMP" </dev/null; stop "something from an earlier cold-start test is still stored"; }
LOGPOS='dd if=/dev/mmcblk0p3 bs=8 skip=2621376 count=1 2>/dev/null | hexdump -v -e "1/1 \"%02x\""'; P0=$(O "$LOGPOS" </dev/null); say "crash-log position before the test (8 bytes read): $P0"
if [ "$STAGE" = dry ]; then O "$CLEANTMP" </dev/null; say "DRY RUN finished: the files copy correctly and nothing was stored or restarted (left in memory: $(O '[ -e /tmp/cold ] && echo yes || echo no' </dev/null))"; exit 0; fi
if [ -z "$VM" ]; then
	echo; echo "READY (stage $STAGE). The router restarts into a copy of our system that runs from memory only. Internet goes off, usually for 10-20 minutes (at most about $WAITMIN)."
	echo "While our system runs, its Wi-Fi is OPEN with NO password: keep file shares and other sensitive devices off the network.$([ "$STAGE" = flash ] && echo ' You are asked once more before anything is written.' || echo ' Nothing is written in this stage.')"
	echo "Do not unplug the power unless this script tells you to."
	read -r -p "Type START to begin: " a; [ "$a" = START ] || { O "$CLEANTMP" </dev/null; stop "you chose not to start"; }
fi
inst=$(O 'sh /tmp/cold/cold-install.sh' </dev/null 2>&1); echo "$inst" > "$OUT/install.log"
case "$inst" in INSTALLED:*) say "$inst";; *) say "install answered: $(tr '\n' ' ' <<<"$inst")"; say "remove script: $(O 'sh /tmp/cold/cold-remove.sh' </dev/null 2>&1 | tail -n 1)"; stop "the test was not installed";; esac
T0=$(date +%s); el(){ echo $(( $(date +%s)-T0 )); }
say "restarting the router normally; our system should start from memory (its own automatic restart: ${SEC}s after it starts)"
O 'sync; (sleep 1; reboot) >/dev/null 2>&1 </dev/null & echo asked' </dev/null | grep -q asked || say "NOTE no answer to the restart request; watching anyway"
ssh -F /dev/null -S "$CTL" -O exit x >/dev/null 2>&1
isold(){ timeout 12 ssh -F /dev/null -p $PORT -o BatchMode=yes -o PubkeyAuthentication=no -o ControlPath=none -o StrictHostKeyChecking=yes -o UserKnownHostsFile="$PIN" -o GlobalKnownHostsFile=/dev/null -o ConnectTimeout=4 ${VM:+-o HostKeyAlgorithms=+ssh-rsa} root@$R true 2>&1 </dev/null | grep -q 'Permission denied'; }
N(){ timeout 25 ssh -q -F /dev/null -p $PORT -i "$W/key" -o IdentitiesOnly=yes -o BatchMode=yes -o ControlPath=none -o StrictHostKeyChecking=accept-new -o UserKnownHostsFile="$W/new_hosts" -o GlobalKnownHostsFile=/dev/null -o ConnectTimeout=4 root@$R "$@" </dev/null 2>/dev/null; }
nl=-99; netlog(){ [ -z "$VM" ] || return 0; [ $(( $(el)-nl )) -ge 15 ] || return 0; nl=$(el)
	echo "$(date +%H:%M:%S) +$(el)s link=$(cat /sys/class/net/$dev/carrier 2>/dev/null) addr=$(ip -4 -o addr show dev $dev 2>/dev/null | awk '{printf "%s,", $4}') ping=$(ping -I $dev -c 1 -W 1 $R >/dev/null 2>&1 && echo yes || echo no) ssh=$(timeout 5 bash -c 'exec 3<>/dev/tcp/$0/22 && head -c 4 <&3' $R 2>/dev/null | grep -q SSH- && echo yes || echo no) neigh=$(ip neigh show $R dev $dev 2>/dev/null | awk '{print $NF}')" >> "$OUT/network-wait-PRIVATE.txt"; }
netsum(){ [ -z "$VM" ] && [ -s "$OUT/network-wait-PRIVATE.txt" ] || return 0; local f="$OUT/network-wait-PRIVATE.txt"
	say "this computer's side while waiting ($(wc -l < "$f") checks): cable link up $(grep -c ' link=1 ' "$f"), with a 192.168.1.x address $(grep -c ' addr=192\.168\.1\.' "$f"), ping answered $(grep -c ' ping=yes ' "$f"), SSH port answered $(grep -c ' ssh=yes ' "$f"). Details: network-wait-PRIVATE.txt"; }
REL='sed -n "s/^DISTRIB_RELEASE=.\(.*\)./\1/p" /etc/openwrt_release'
up=""; oldback=""; lost=""; cycled=0; pf=0; never=""
# the original system still answers for a few seconds after the request. After contact was lost, it only answers if the test did not switch
while [ "$(el)" -lt 420 ]; do
	[ -z "$lost" ] || netlog
	if [ -z "$lost" ]; then
		if alive; then pf=0; else pf=$((pf+1)); fi
		[ $pf -ge 3 ] && { lost=$(el); say "the router went down for the restart after ${lost}s"; }
		[ -n "$lost" ] || { [ "$(el)" -ge 120 ] && { never=1; oldback=$(el); break; }; sleep 1; continue; }
	fi
	[ "$(N "$REL")" = 25.12.6 ] && { up=1; break; }
	isold && { oldback=$(el); break; }
	if [ "$(el)" -ge 240 ] && [ $(( $(el)-cycled )) -ge 70 ]; then forget; wifi_cycle; cycled=$(el); sleep 15; elif [ "$(el)" -ge 45 ] && [ $(( $(el)-cycled )) -ge 45 ]; then join; fi; sleep 3
done
bad=0; ck(){ if [ "$2" = "$3" ]; then say "PASS $1"; else say "FAIL $1 (wanted '$2', got '$(tr '\n' ' ' <<<"$3" | head -c 150)')"; bad=1; fi; }
hw(){ if [ -n "$VM" ]; then say "VM: not checked (router hardware only): $1"; else ck "$@"; fi; }
if [ -n "$up" ]; then
	say "the new system answered after $(el)s"
	B0=$B1; B1=$(N 'cat /proc/sys/kernel/random/boot_id'); ck "a real restart happened (new kernel session)" yes "$([ -n "$B1" ] && [ "$B1" != "$B0" ] && echo yes || echo no)"
	ck "our one-time script ran once and cleaned up before the switch" "1 1 1" "$(N 'for x in "removed itself and checked" "nothing is left in storage" "coldtest: switching"; do dmesg | grep -c "$x"; done' | tr '\n' ' ' | sed 's/ $//')"
	ck "the original modem programs never started in this session" 0 "$(N 'dmesg | sed "/ramsys: disconnecting/q" | grep -cE "ccci_mdinit|ccci_fsd\]"')"
	for i in $(seq 1 12); do miss=$(N 'for m in $(cat /etc/modules.d/10-telstra); do grep -q "^$(echo $m | tr - _) " /proc/modules || echo -n "$m "; done; echo checked'); [ "$miss" = checked ] && break; sleep 5; done
	hw "our system loaded all 47 router drivers by itself (missing ones are listed)" "47 checked" "$(N 'wc -l < /etc/modules.d/10-telstra' | tr -d ' ') $miss"
	hw "hw_nat is loaded" 1 "$(N 'grep -c "^hw_nat " /proc/modules')"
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
	IS=$(cat image.sum); rc=""; wrote=""
	P(){ timeout 150 ssh -q -F /dev/null -p $PORT -i "$W/key" -o IdentitiesOnly=yes -o BatchMode=yes -o ControlPath=none -o StrictHostKeyChecking=accept-new -o UserKnownHostsFile="$W/new_hosts" -o GlobalKnownHostsFile=/dev/null -o ConnectTimeout=6 root@$R "$@" 2>/dev/null; }
	DRV=$(N 'n=0; for m in $(cat /etc/modules.d/10-telstra); do grep -q "^$(echo $m | tr - _) " /proc/modules && n=$((n+1)); done; echo "$n $(grep -c "^hw_nat " /proc/modules)"')
	hw "all 47 drivers are loaded, including hw_nat (required)" "47 1" "$DRV"
	if [ $bad = 0 ]; then
		say "waiting for Wi-Fi and mobile internet (this start must be healthy before anything is written)"
		t1=$(el); st=""; while [ $(( $(el)-t1 )) -lt 240 ]; do
			st=$(N 'echo "$([ -e /tmp/telstra/OK ] && echo data-ok || echo data-not-ok) wan=$(ubus call network.interface.wan status | jsonfilter -e @.up) $(echo $(ls /sys/class/net/br-lan/brif))"')
			[ "$st" = "data-ok wan=true eth0 eth1 ra0 rai0" ] && break; [ -n "$st" ] || join; sleep 5
		done
		ck "modem data checked, mobile internet connected, both Wi-Fi radios on" "data-ok wan=true eth0 eth1 ra0 rai0" "$st"
		inet(){ ping ${dev:+-I $dev} -n -c 10 -i 0.5 1.1.1.1 2>/dev/null | awk '/packets transmitted/{print ($4>=8) ? "yes" : "no: " $4 " of " $1}'; }
		t2=$(el); net=$(inet)
		while [ "$net" != yes ] && [ $(( $(el)-t2 )) -lt 60 ]; do say "no internet through our system yet ($net), trying again (up to 60s)"; sleep 5; net=$(inet); done
		[ "$net" = yes ] && [ $(( $(el)-t2 )) -ge 10 ] && say "internet through our system worked after $(( $(el)-t2 ))s"
		if [ "$net" != yes ]; then
			N 'd=$(ubus call network.interface.wan status | jsonfilter -e @.l3_device); echo "## wan up=$(ubus call network.interface.wan status | jsonfilter -e @.up) device=$d data=$([ -e /tmp/telstra/OK ] && echo ok || echo not-ok)"; echo "## addresses and routes"; ip -4 addr; ip -4 route; echo "## the router itself, over the mobile link"; ping -c 5 -W 2 ${d:+-I $d} 1.1.1.1 2>&1 | tail -n 3; echo "## forwarding"; cat /proc/sys/net/ipv4/ip_forward; iptables -L FORWARD -v -n 2>&1 | head -n 25; echo "## NAT"; iptables -t nat -L POSTROUTING -v -n 2>&1 | head -n 25; echo "## connections"; cat /proc/sys/net/netfilter/nf_conntrack_count 2>&1; echo "## system log"; logread 2>&1 | tail -n 80; echo "## kernel log"; dmesg | tail -n 40' > "$OUT/internet-check-PRIVATE.txt"
			say "what the router saw is in internet-check-PRIVATE.txt (it contains the mobile addresses; check before sharing)"
		fi
		ck "this computer has internet through our system" yes "$net"
		ck "IMEI, calibration and activation copies unchanged" same "$(N '/usr/sbin/telstra-sigs | cmp -s - /tmp/telstra/sigs && echo same')"
	fi
	if [ $bad = 0 ] && [ "$STAGE" != cold ]; then
		say "copying the image and the flasher to the router's memory"
		P 'cat > /tmp/new.gz' < new.img.gz; P 'cat > /usr/sbin/telstra-flash' < telstra-flash; P 'cat > /usr/sbin/flash-run' < flash-run
		ck "the copies in memory are exact" "$(sha256sum new.img.gz telstra-flash flash-run | cut -d' ' -f1 | tr '\n' ' ')" "$(N 'chmod 755 /usr/sbin/telstra-flash /usr/sbin/flash-run; sha256sum /tmp/new.gz /usr/sbin/telstra-flash /usr/sbin/flash-run | cut -d" " -f1 | tr "\n" " "')"
	fi
	if [ $bad = 0 ] && [ "$STAGE" != cold ]; then
		N '/etc/init.d/telstra-modem stop'; sleep 8
		ck "modem and cooling programs stopped, modem off" "none off" "$(N 'echo "$(pidof ccci_mdinit ccci_fsd mtk_netagent thermal_core || echo none) $([ "$(/usr/sbin/telstra-state)" = 4 ] && echo on || echo off)"')"
		ck "kernel memory-error and crash flags are clear" 0 "$(N 'echo $(( $(cat /proc/sys/kernel/tainted) & 160 ))')"
	fi
	if [ $bad = 0 ] && [ "$STAGE" != cold ]; then
		say "flasher check (reads and compares only; writes nothing)"
		N "setsid telstra-flash check /tmp/new.gz $IS $(cat image.first) >/dev/null 2>&1 </dev/null &"; l=""
		t1=$(el); while [ $(( $(el)-t1 )) -lt 150 ]; do sleep 4; l=$(N 'tail -n 1 /tmp/flash/log'); [ -n "$l" ] || join; case "$l" in *RESULT:*) break;; esac; done
		N 'cat /tmp/flash/log' > "$OUT/flash-check.log"; cat "$OUT/flash-check.log" >> "$OUT/summary.txt"; N ': > /tmp/flash-checked'
		ck "flasher check" "RESULT: CHECK OK, nothing was written" "$(sed 's/^[0-9.]* //' <<<"$l")"
		ck "the target is p41 (rootfs_b), and the critical part is the proven first $(cat image.first) MiB" "1 1" "$(grep -c "checks passed: target $([ -n "$VM" ] && echo vda1 || echo mmcblk0p41)," "$OUT/flash-check.log") $(grep -c "critical: first $(cat image.first) MiB of the new one" "$OUT/flash-check.log")"
	fi
	stopped=""; [ $bad = 0 ] && [ "$STAGE" != flash ] && { stopped=1; say "STAGE $STAGE: every check before the write passed. Nothing was written; the router now restarts into the original system"; }
	if [ $bad = 0 ] && [ -z "$stopped" ]; then
		if [ -n "$VM" ]; then a=${RAMTEST_ANSWER:-FLASH}
		else echo; echo ">>> Every check passed. Type FLASH within 5 minutes to write rootfs_b now. Anything else keeps the original system. <<<"; a=""; read -r -t 300 -p "Type FLASH to write: " a || true; echo; fi
		[ "$a" = FLASH ] || { stopped=1; say "FLASH was not typed: nothing was written; the router now restarts into the original system"; }
	fi
	if [ $bad = 0 ] && [ -z "$stopped" ] && [ $(( SEC-$(el) )) -lt 400 ]; then say "FAIL too little time is left before the automatic restart; not writing"; bad=1; fi
	if [ $bad = 0 ] && [ -z "$stopped" ]; then
		say "FLASHING rootfs_b NOW. DO NOT UNPLUG THE ROUTER until this script says that it is safe"
		wrote=1; N "setsid /usr/sbin/flash-run $IS $(cat image.first) >/dev/null 2>&1 </dev/null & sleep 1; echo started" > "$OUT/flash-start.txt"
		t1=$(el); while [ $(( $(el)-t1 )) -lt 300 ]; do
			rc=$(N 'cat /tmp/flash-rc'); l=$(N 'cat /tmp/flash/log'); [ -n "$l" ] && echo "$l" > "$OUT/flash-write.log"; [ -n "$rc" ] && break; [ -n "$l" ] || join; sleep 2
		done
		sed 's/^/   /' "$OUT/flash-write.log" | cut -c1-170 | tee -a "$OUT/summary.txt"; say "flasher result code: ${rc:-unknown}"
		case "$rc" in
		0) say "PASS written and verified; the router restarts by itself within about a minute";;
		1) say "FAIL the flash failed, but the ORIGINAL is back and verified; the router restarts into it"; bad=1; wrote="";;
		2) say "FAIL the flasher refused and nothing was changed; the router restarts into the original system"; bad=1; wrote="";;
		3) say "FAIL THE ORIGINAL COULD NOT BE RESTORED. DO NOT UNPLUG OR RESTART THE ROUTER: the only good copy is in its memory"; KEEPNET=1; exit 3;;
		*) say "UNKNOWN: contact was lost during the flash. DO NOT UNPLUG THE ROUTER. flash-run finishes by itself and restarts only when that is safe. Now checking what comes back"; bad=1;;
		esac
	fi
	if [ -n "$wrote" ]; then
		# --- the flashed system: same Wi-Fi name, no password, new SSH identity
		KEEPNET=1; SEC=999999
		E(){ timeout ${ET:-25} ssh -q -F /dev/null -p $PORT -o PubkeyAuthentication=no -o PreferredAuthentications=none -o ControlPath=none -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o GlobalKnownHostsFile=/dev/null -o ConnectTimeout=5 root@$R "$1" 2>/dev/null </dev/null; }
		ROOTS='echo "$(sed -n "s/^DISTRIB_RELEASE=.\(.*\)./\1/p" /etc/openwrt_release) $(awk "\$2==\"/\"{t=\$3} END{print t}" /proc/mounts) $(cat /proc/sys/kernel/random/boot_id)"'
		waitflash(){ # $1 = boot id that must NOT be the current one, $2 = seconds
			t1=$(el); cyc=$(el); F=""; while [ $(( $(el)-t1 )) -lt $2 ]; do
				F=$(E "$ROOTS"); set -- "$1" "$2" $F; [ "${3:-}" = 25.12.6 ] && [ "${4:-}" = overlay ] && [ -n "${5:-}" ] && [ "$5" != "$1" ] && { B2=$5; return 0; }
				[ $(( $(el)-t1 )) -ge 150 ] && isold && { say "the ORIGINAL system is answering"; return 2; }
				if [ $(( $(el)-cyc )) -ge 100 ]; then wifi_cycle; cyc=$(el); sleep 8; fi; [ $(( $(el)-t1 )) -ge 25 ] && join; sleep 4
			done; return 1; }
		checkflash(){
			t1=$(el); fs=""; while [ $(( $(el)-t1 )) -lt 300 ]; do
				fs=$(E 'echo "$([ -e /tmp/telstra/OK ] && echo data-ok || echo data-not-ok) wan=$(ubus call network.interface.wan status | jsonfilter -e @.up) $(echo $(ls /sys/class/net/br-lan/brif)) $([ -e /tmp/bootguard.ok ] && echo healthy || echo not-yet)"')
				[ "$fs" = "data-ok wan=true eth0 eth1 ra0 rai0 healthy" ] && break; [ -n "$fs" ] || join; sleep 5
			done
			hw "$1: modem data, mobile internet, both radios, and start marked as successful" "data-ok wan=true eth0 eth1 ra0 rai0 healthy" "$fs"
			ck "$1: runs from storage (root, settings area)" "overlay ext4 rw" "$(E 'echo $(awk "\$2==\"/\"{t=\$3} END{print t}" /proc/mounts) $(awk "\$2==\"/overlay\"{print \$3, substr(\$4,1,2)}" /proc/mounts)')"
			hw "$1: all 52 drivers, including hw_nat" "52 1" "$(E 'n=0; for m in $(cat /etc/modules.d/10-telstra); do grep -q "^$(echo $m | tr - _) " /proc/modules && n=$((n+1)); done; echo "$n $(grep -c "^hw_nat " /proc/modules)"')"
			hw "$1: only our own partition can be written" "mmcblk0p41" "$(E 'echo $(for d in /sys/class/block/mmcblk0*; do [ "$(cat $d/ro)" = 0 ] && echo ${d##*/}; done)')"
			ck "$1: activation check passed, or is not reported" ok "$(E 'if [ -e /proc/ccci_res ]; then [ "$(cat /proc/ccci_res)" = success ] && echo ok || cat /proc/ccci_res; else echo ok; fi')"
			ck "$1: firewall blocks by default; mobile side is rejected" "DROP 1" "$(E 'echo $(iptables -S INPUT | sed -n "1s/.* //p") $(iptables -S zone_wan_input | grep -c zone_wan_src_REJECT)')"
			hw "$1: IMEI, calibration and activation copies unchanged" same "$(E '/usr/sbin/telstra-sigs | cmp -s - /tmp/telstra/sigs && echo same')"
			ck "$1: watchdog running, no crash flags" "1 0" "$(E 'echo $(ubus call system watchdog | grep -c "\"running\"") $(( $(cat /proc/sys/kernel/tainted) & 160 ))')"
			ck "$1: internet and DNS from this computer" "yes yes" "$(ping ${dev:+-I $dev} -n -c 20 -i 0.5 1.1.1.1 2>/dev/null | awk '/packets transmitted/{print ($4>=18) ? "yes" : "no"}') $(getent ahostsv4 openwrt.org >/dev/null && echo yes)"
		}
		say "waiting for the flashed system (up to 12 minutes)"; waitflash "$B1" 720; w=$?
		if [ $w != 0 ]; then
			if [ "$(N 'cat /proc/sys/kernel/random/boot_id')" = "$B1" ]; then
				N 'cat /tmp/flash/log' | tail -n 5 | cut -c1-170 | tee -a "$OUT/summary.txt"; say "THE MEMORY SYSTEM IS STILL RUNNING (flasher result code: $(N 'cat /tmp/flash-rc')). DO NOT UNPLUG OR RESTART THE ROUTER: its memory may hold the only good copy"
				say "RESULT: FLASH NOT CONFIRMED"; exit 3
			fi
			[ $w = 2 ] && say "FAIL the original system started instead of the flashed one" || say "FAIL the flashed system did not answer. If it starts, it restarts by itself after 10 minutes without success. After 3 such starts it opens a WIRED-only rescue system (SSH at $R). If the bootloader rejects it, none of that can run"
			say "RESULT: FLASH NOT CONFIRMED"; exit 1
		fi
		say "PASS THE FLASHED SYSTEM STARTED FROM STORAGE"; ck "the start file the kernel requires is the router's own, and nothing runs it" "$MS0 cannot-run none" "$(E 'echo $(sha256sum /bin/modem_status | cut -d" " -f1) $([ -x /bin/modem_status ] && echo can-run || echo cannot-run) $(pidof modem_status || echo none)')"; BF=$B2; early2=$bad; bad=0; checkflash "first start"
		ok=0; for i in 1 2 3 4; do v=$(curl ${dev:+--interface $dev} -4 -s -o /dev/null -m 60 -w '%{http_code} %{size_download}' 'https://speed.cloudflare.com/__down?bytes=25000000' 2>/dev/null); [ "${v%% *}" = 200 ] && [ "${v##* }" = 25000000 ] && ok=$((ok+1)); done; ck "first start: 4 downloads of 25 MB" 4 "$ok"
		E dmesg > "$OUT/flashed-kernel-log-PRIVATE.txt"; E logread > "$OUT/flashed-system-log-PRIVATE.txt"
		ck "first start: no serious kernel problems" "yes 0" "$([ "$(wc -l < "$OUT/flashed-kernel-log-PRIVATE.txt")" -ge 100 ] && echo yes || echo no) $(grep -cE 'Oops|BUG:|Kernel panic|Call trace|Bad page state' "$OUT/flashed-kernel-log-PRIVATE.txt")"
		if [ $bad = 0 ]; then
			say "restarting once more, to check that it starts again and keeps its settings"; E 'echo kept > /etc/flash-check && sync && (sleep 1; reboot) >/dev/null 2>&1 </dev/null & sleep 0.5'; sleep 20
			if waitflash "$BF" 720; then say "PASS it started from storage again"; checkflash "second start"; ck "second start: saved settings were kept" kept "$(E 'cat /etc/flash-check; rm -f /etc/flash-check; sync')"; else say "FAIL it did not come back after the second restart"; bad=1; fi
		else say "the second restart was skipped because a check failed"; fi
		[ "$early2" = 0 ] || bad=1
		[ $bad = 0 ] && say "RESULT: FLASHED, ALL PASSED" || say "RESULT: FLASHED, BUT SOME CHECKS FAILED"
		say "Wi-Fi is OPEN (no password) and there is no admin password yet: set both now in LuCI, http://$R"
		exit $bad
	fi
elif [ -n "$never" ]; then say "FAIL the router never went down, so the test did not start. It is removed below"; bad=1
elif [ -n "$oldback" ]; then say "FAIL our system was not seen; the ORIGINAL system is back after ${oldback}s. The reason is read below"; bad=1
else say "FAIL neither system answered within 7 minutes. Still watching for the original system"; bad=1; netsum; fi
# --- restart: ask for it now (the timer stays as a backup), and watch when the new system really stops answering
clock(){ date -d "@$((T0+$1))" +%H:%M:%S; }
req=""; seen=""; [ -n "$up" ] && [ "$(N 'cat /proc/sys/kernel/random/boot_id')" = "$B1" ] && seen=$(el); [ -n "$seen" ] || say "our system does not answer at the end of the tests"
if [ -n "$up" ] && { [ "${rc:-}" = 1 ] || [ "${rc:-}" = 2 ]; }; then req=$(el); say "flash-run restarts the router by itself"
elif [ -n "$up" ] && [ -z "${RAMTEST_NOREQ:-}" ]; then
	b=$(el); if [ "$(N ': > /tmp/ram-restart-now && echo asked')" = asked ]; then req=$b; say "tests finished: asked the router to restart now (it normally takes 1-2 minutes)"; else say "NOTE could not ask for a restart; waiting for the timer"; fi
fi
say "backup timer: about $(clock $SEC). Please do NOT unplug the router before $(clock $LATE), unless this script tells you to"
back=$oldback; told=""; note=0; forgot=""; cyc=$(el)
while [ -z "$back" ] && [ "$(el)" -lt $GIVEUP ]; do
	[ -n "$seen" ] && [ $(( $(el)-seen )) -lt 25 ] || netlog
	if [ -n "$up" ] && [ "$(N 'cat /proc/sys/kernel/random/boot_id')" = "$B1" ]; then seen=$(el)
	elif isold; then back=$(el); break
	elif [ $(( $(el)-${seen:-0} )) -ge 25 ]; then
		if [ -n "$req" ] || [ "$(el)" -ge $SEC ]; then
			[ -n "$forgot" ] || { forget; forgot=1; cyc=$(el); wifi_cycle; }
			[ $(( $(el)-cyc )) -ge 75 ] && { cyc=$(el); wifi_cycle; }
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
	elif [ -z "$seen" ]; then say "NOT PROVEN our system never answered, so the reason for the restart is unknown"; bad=1; [ -n "$up" ] || netsum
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
		hw "the original system runs from its own partition, activation OK" "19.07.7 root=/dev/mmcblk0p41 success" "$(O 'echo "$(sed -n "s/^DISTRIB_RELEASE=.\(.*\)./\1/p" /etc/openwrt_release) $(tr " " "\n" < /proc/cmdline | grep ^root= | tail -1) $(cat /proc/ccci_res)"' </dev/null)"
		ck "settings storage has no errors" 0 "$(O 'd=$(awk "\$2==\"/overlay\"{print \$1}" /proc/mounts); cat /sys/fs/ext4/${d##*/}/errors_count' </dev/null)"
		say "information only (settings of the author's own router): wfa_dut, modem_webapi, rules: $(O 'echo "$(pidof wfa_dut >/dev/null && echo ON || echo off) $(pidof modem_webapi >/dev/null && echo ON || echo off) $(iptables -S input_rule | grep -c limit-local-services) $(ip6tables -S input_rule | grep -c limit-local-services)"' </dev/null)"
		O 'dmesg | grep -E "coldtest:|ramsys:|ramguard:"' </dev/null | tail -n 12 | tee -a "$OUT/summary.txt"
		P1=$(O "$LOGPOS" </dev/null); say "crash-log position after the test: $P1 ($([ "$P1" = "$P0" ] && echo 'unchanged' || echo 'CHANGED: a new entry was saved'))"
	fi
fi
[ "${early:-0}" = 0 ] || bad=1
if [ -n "${stopped:-}" ] && [ $bad = 0 ] && [ "$STAGE" != flash ]; then say "RESULT: STAGE $STAGE PASSED. Nothing was written; the original system is back"
else say "RESULT: NOT FLASHED. The original system was kept"; bad=1; fi
echo; echo "Results: $OUT   (files with PRIVATE in the name can contain Wi-Fi or device details: do not post them publicly)"; exit $bad
