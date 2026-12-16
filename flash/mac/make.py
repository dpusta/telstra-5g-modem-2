# Makes flash/mac/run-flash-mac.sh from cold/mac/run-cold-mac.sh (which passed on the router). Every replacement must match exactly once.
import os; D=os.path.join(os.path.dirname(os.path.abspath(__file__)),"..","..")+"/"; s=open(D+"cold/mac/run-cold-mac.sh").read()
def r(a,b):
    global s
    assert s.count(a)==1,(s.count(a),a[:140]); s=s.replace(a,b)
r("# COLD-START TEST, made from","# FLASH: the tested cold start, then telstra-flash writes rootfs_b (p41) ONLY. Made by flash/mac/make.py from\n# COLD-START TEST, made from")
r("OUT=$PWD/results-","[ \"$(cat image.sum)\" = "+os.environ["IMAGE_SHA"]+" ] && [ \"$(gzip -dc new.img.gz | shasum -a 256 | cut -d' ' -f1)\" = \"$(cat image.sum)\" ] || { echo \"STOPPED: this is not the expected image. Nothing was changed.\"; exit 1; }\n[ \"$(cat image.first)\" = "+os.environ["IMAGE_FIRST"]+" ] || { echo \"STOPPED: the write order is not the proven one. Nothing was changed.\"; exit 1; }\nOUT=$PWD/results-")
r("cleanup(){ forget;","KEEPNET=\"\"; cleanup(){ [ -n \"$KEEPNET\" ] || forget;")
a=s.index('\tif [ "$MODE" = wifi ] && [ $bad = 0 ]; then'); z=s.index('elif [ -n "$never" ]; then say "FAIL the router never went down')
s=s[:a]+r'''	IS=$(cat image.sum); rc=""; wrote=""
	P(){ timeout 150 ssh -q -F /dev/null -p $PORT -i "$W/key" -o IdentitiesOnly=yes -o BatchMode=yes -o ControlPath=none -o StrictHostKeyChecking=accept-new -o UserKnownHostsFile="$W/new_hosts" -o GlobalKnownHostsFile=/dev/null -o ConnectTimeout=6 root@$R "$@" 2>/dev/null; }
	DRV=$(N 'n=0; for m in $(cat /etc/modules.d/10-telstra); do grep -q "^$(echo $m | tr - _) " /proc/modules && n=$((n+1)); done; echo "$n $(grep -c "^hw_nat " /proc/modules)"')
	ck "all 47 drivers are loaded, including hw_nat (required)" "47 1" "$DRV"
	if [ $bad = 0 ]; then
		say "waiting for Wi-Fi and mobile internet (this start must be healthy before anything is written)"
		t1=$(el); st=""; while [ $(( $(el)-t1 )) -lt 240 ]; do
			st=$(N 'echo "$([ -e /tmp/telstra/OK ] && echo data-ok || echo data-not-ok) wan=$(ubus call network.interface.wan status | jsonfilter -e @.up) $(echo $(ls /sys/class/net/br-lan/brif))"')
			[ "$st" = "data-ok wan=true eth0 eth1 ra0 rai0" ] && break; [ -n "$st" ] || join; sleep 5
		done
		ck "modem data checked, mobile internet connected, both Wi-Fi radios on" "data-ok wan=true eth0 eth1 ra0 rai0" "$st"
		ck "this Mac has internet through our system" yes "$(ping -n -c 10 -i 0.5 1.1.1.1 2>/dev/null | awk '/packets transmitted/{print ($4>=8) ? "yes" : "no: " $4 " of " $1}')"
		ck "IMEI, calibration and activation copies unchanged" same "$(N '/usr/sbin/telstra-sigs | cmp -s - /tmp/telstra/sigs && echo same')"
	fi
	if [ $bad = 0 ]; then
		say "copying the image and the flasher to the router's memory"
		P 'cat > /tmp/new.gz' < new.img.gz; P 'cat > /usr/sbin/telstra-flash' < telstra-flash; P 'cat > /usr/sbin/flash-run' < flash-run
		ck "the copies in memory are exact" "$(shasum -a 256 new.img.gz telstra-flash flash-run | cut -d' ' -f1 | tr '\n' ' ')" "$(N 'chmod 755 /usr/sbin/telstra-flash /usr/sbin/flash-run; sha256sum /tmp/new.gz /usr/sbin/telstra-flash /usr/sbin/flash-run | cut -d" " -f1 | tr "\n" " "')"
	fi
	if [ $bad = 0 ]; then
		N '/etc/init.d/telstra-modem stop'; sleep 8
		ck "modem and cooling programs stopped, modem off" "none off" "$(N 'echo "$(pidof ccci_mdinit ccci_fsd mtk_netagent thermal_core || echo none) $([ "$(/usr/sbin/telstra-state)" = 4 ] && echo on || echo off)"')"
		ck "kernel memory-error and crash flags are clear" 0 "$(N 'echo $(( $(cat /proc/sys/kernel/tainted) & 160 ))')"
	fi
	if [ $bad = 0 ]; then
		say "flasher check (reads and compares only; writes nothing)"
		N "setsid telstra-flash check /tmp/new.gz $IS $(cat image.first) >/dev/null 2>&1 </dev/null &"; l=""
		t1=$(el); while [ $(( $(el)-t1 )) -lt 150 ]; do sleep 4; l=$(N 'tail -n 1 /tmp/flash/log'); [ -n "$l" ] || join; case "$l" in *RESULT:*) break;; esac; done
		N 'cat /tmp/flash/log' > "$OUT/flash-check.log"; cat "$OUT/flash-check.log" >> "$OUT/summary.txt"; N ': > /tmp/flash-checked'
		ck "flasher check" "RESULT: CHECK OK, nothing was written" "$(sed 's/^[0-9.]* //' <<<"$l")"
		ck "the target is p41 (rootfs_b), and the critical part is the proven first $(cat image.first) MiB" "1 1" "$(grep -c 'checks passed: target mmcblk0p41,' "$OUT/flash-check.log") $(grep -c "critical: first $(cat image.first) MiB of the new one" "$OUT/flash-check.log")"
	fi
	if [ $bad = 0 ] && [ $(( SEC-$(el) )) -lt 400 ]; then say "FAIL too little time is left before the automatic restart; not writing"; bad=1; fi
	if [ $bad = 0 ]; then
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
		E(){ timeout ${ET:-25} ssh -q -F /dev/null -p 22 -o PubkeyAuthentication=no -o PreferredAuthentications=none -o ControlPath=none -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o GlobalKnownHostsFile=/dev/null -o ConnectTimeout=5 root@$R "$1" 2>/dev/null </dev/null; }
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
			ck "$1: modem data, mobile internet, both radios, and start marked as successful" "data-ok wan=true eth0 eth1 ra0 rai0 healthy" "$fs"
			ck "$1: runs from storage (root, settings area)" "overlay ext4 rw" "$(E 'echo $(awk "\$2==\"/\"{t=\$3} END{print t}" /proc/mounts) $(awk "\$2==\"/overlay\"{print \$3, substr(\$4,1,2)}" /proc/mounts)')"
			ck "$1: all 52 drivers, including hw_nat" "52 1" "$(E 'n=0; for m in $(cat /etc/modules.d/10-telstra); do grep -q "^$(echo $m | tr - _) " /proc/modules && n=$((n+1)); done; echo "$n $(grep -c "^hw_nat " /proc/modules)"')"
			ck "$1: only our own partition can be written" "mmcblk0p41" "$(E 'echo $(for d in /sys/class/block/mmcblk0*; do [ "$(cat $d/ro)" = 0 ] && echo ${d##*/}; done)')"
			ck "$1: activation check passed, or is not reported" ok "$(E 'if [ -e /proc/ccci_res ]; then [ "$(cat /proc/ccci_res)" = success ] && echo ok || cat /proc/ccci_res; else echo ok; fi')"
			ck "$1: firewall blocks by default; mobile side is rejected" "DROP 1" "$(E 'echo $(iptables -S INPUT | sed -n "1s/.* //p") $(iptables -S zone_wan_input | grep -c zone_wan_src_REJECT)')"
			ck "$1: IMEI, calibration and activation copies unchanged" same "$(E '/usr/sbin/telstra-sigs | cmp -s - /tmp/telstra/sigs && echo same')"
			ck "$1: watchdog running, no crash flags" "1 0" "$(E 'echo $(ubus call system watchdog | grep -c "\"running\"") $(( $(cat /proc/sys/kernel/tainted) & 160 ))')"
			ck "$1: internet and DNS from this Mac" "yes yes" "$(ping -n -c 20 -i 0.5 1.1.1.1 2>/dev/null | awk '/packets transmitted/{print ($4>=18) ? "yes" : "no"}') $(dig +short +time=5 +tries=2 openwrt.org @$R 2>/dev/null | grep -qE '^[0-9.]+$' && echo yes)"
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
		say "PASS THE FLASHED SYSTEM STARTED FROM STORAGE"; ck "the start file the kernel requires is the router's own, and nothing runs it" "bc58ec4e923c7873bcd3759d67294e69a40dbcc9a5757d9a217113cd96b3edfd cannot-run none" "$(E 'echo $(sha256sum /bin/modem_status | cut -d" " -f1) $([ -x /bin/modem_status ] && echo can-run || echo cannot-run) $(pidof modem_status || echo none)')"; BF=$B2; early2=$bad; bad=0; checkflash "first start"
		ok=0; for i in 1 2 3 4; do v=$(curl -4 -s -o /dev/null -m 60 -w '%{http_code} %{size_download}' 'https://speed.cloudflare.com/__down?bytes=25000000' 2>/dev/null); [ "${v%% *}" = 200 ] && [ "${v##* }" = 25000000 ] && ok=$((ok+1)); done; ck "first start: 4 downloads of 25 MB" 4 "$ok"
		E dmesg > "$OUT/flashed-kernel-log-PRIVATE.txt"; E logread > "$OUT/flashed-system-log-PRIVATE.txt"
		ck "first start: no serious kernel problems" "yes 0" "$([ "$(wc -l < "$OUT/flashed-kernel-log-PRIVATE.txt")" -ge 100 ] && echo yes || echo no) $(grep -cE 'Oops|BUG:|Kernel panic|Call trace|Bad page state' "$OUT/flashed-kernel-log-PRIVATE.txt")"
		if [ $bad = 0 ]; then
			say "restarting once more, to check that it starts again and keeps its settings"; E 'echo kept > /etc/flash-check && sync && (sleep 1; reboot) >/dev/null 2>&1 </dev/null & sleep 0.5'; sleep 20
			if waitflash "$BF" 720; then say "PASS it started from storage again"; checkflash "second start"; ck "second start: saved settings were kept" kept "$(E 'cat /etc/flash-check; rm -f /etc/flash-check; sync')"; else say "FAIL it did not come back after the second restart"; bad=1; fi
		else say "the second restart was skipped because a check failed"; fi
		[ "$early2" = 0 ] || bad=1
		[ $bad = 0 ] && say "RESULT: FLASHED, ALL PASSED" || say "RESULT: FLASHED, BUT SOME CHECKS FAILED"
		say "this Mac stays on the open network $NET. Set a Wi-Fi password and an admin password soon"
		exit $bad
	fi
'''+s[z:]
# the flasher stopped the memory system's own restart request: do not ask again if flash-run is already restarting
r('if [ -n "$up" ] && [ -z "${RAMTEST_NOREQ:-}" ]; then','if [ -n "$up" ] && { [ "${rc:-}" = 1 ] || [ "${rc:-}" = 2 ]; }; then req=$(el); say "flash-run restarts the router by itself"\nelif [ -n "$up" ] && [ -z "${RAMTEST_NOREQ:-}" ]; then')
r('[ $bad = 0 ] && say "RESULT: ALL PASSED" || say "RESULT: SOME CHECKS FAILED"','say "RESULT: NOT FLASHED. The original system was kept"; bad=1')
open(os.environ.get("FLASH_OUT",D+"flash/mac/run-flash-mac.sh"),"w").write(s); print("written:",len(s.splitlines()),"lines")
