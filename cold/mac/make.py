# Makes cold/mac/run-cold-mac.sh from ram/mac/run-test-mac.sh. Every replacement must match exactly once.
import re
import os; D=os.path.join(os.path.dirname(os.path.abspath(__file__)),"..","..")+"/"; s=open(D+"ram/mac/run-test-mac.sh").read()
def r(a,b):
    global s
    assert s.count(a)==1,(s.count(a),a[:120]); s=s.replace(a,b)
def cut(a,z,b):  # replace from a up to (not including) z
    global s
    assert s.count(a)==1,(s.count(a),a); i=s.index(a); j=s.index(z,i); s=s[:i]+b+s[j:]
r("# Mac version, made from ram/linux/run-test.sh:","# COLD-START TEST, made from ram/mac/run-test-mac.sh by cold/mac/make.py. It installs the one-time test, restarts the router, tests and cleans up.\n# Mac version, made from ram/linux/run-test.sh:")
r("# Nothing is installed. Router internet","# Only /coldtest and one start script are written; both remove themselves. Router internet")
r('say "The switch was not started."; exit 1; }','say "The router was not restarted."; exit 1; }')
cut("SUM=$(sha256sum system.tgz | cut -d' ' -f1)\n","N(){ timeout 25 ssh",'''HOOK=$(sha256sum S000zcoldtest | cut -d' ' -f1); mkdir "$W/b" && cp system.tgz ram-switch.sh S000zcoldtest cold-install.sh cold-remove.sh "$W/b/" && cp "$W/key.pub" "$W/b/ramtest.pub" && echo "SEC=$SEC" > "$W/b/params" && echo "$HOOK" > "$W/b/hook.sum" || stop "could not prepare the files"
(cd "$W/b" && shasum -a 256 system.tgz ram-switch.sh ramtest.pub params > SHA256SUMS) || stop "could not prepare the checksums"
CLEANTMP='rm -f /tmp/cold/system.tgz /tmp/cold/ram-switch.sh /tmp/cold/ramtest.pub /tmp/cold/params /tmp/cold/SHA256SUMS /tmp/cold/hook.sum /tmp/cold/S000zcoldtest /tmp/cold/cold-install.sh /tmp/cold/cold-remove.sh; rmdir /tmp/cold'
[ "$(O '[ -e /tmp/cold ] && echo yes || echo no' </dev/null)" = no ] || stop "/tmp/cold already exists on the router"
COPYFILE_DISABLE=1 tar --no-xattrs -C "$W/b" -cf "$W/b.tar" . && O 'mkdir /tmp/cold && tar -C /tmp/cold -xf -' < "$W/b.tar" || { O "$CLEANTMP" </dev/null; stop "could not copy the files to the router's memory"; }
[ "$(O 'cd /tmp/cold && sha256sum -c SHA256SUMS >/dev/null 2>&1 && echo "ok $(ls | wc -l) $(sha256sum S000zcoldtest | cut -d" " -f1)"' </dev/null)" = "ok 9 $HOOK" ] || { O "$CLEANTMP" </dev/null; stop "the copy on the router does not match"; }
[ "$(O 'for f in /coldtest /etc/rc.d/S000zcoldtest /etc/rc.d/.coldtest.tmp; do { [ -e $f ] || [ -L $f ]; } && echo $f; done; echo none' </dev/null)" = none ] || { O "$CLEANTMP" </dev/null; stop "something from an earlier cold-start test is still stored"; }
LOGPOS='dd if=/dev/mmcblk0p3 bs=8 skip=2621376 count=1 2>/dev/null | hexdump -v -e "1/1 \\"%02x\\""'; P0=$(O "$LOGPOS" </dev/null); say "crash-log position before the test (8 bytes read): $P0"
if [ -n "${DRYRUN:-}" ]; then O "$CLEANTMP" </dev/null; say "DRY RUN finished: the files copy correctly and nothing was stored or restarted (left in memory: $(O '[ -e /tmp/cold ] && echo yes || echo no' </dev/null))"; exit 0; fi
inst=$(O 'sh /tmp/cold/cold-install.sh' </dev/null 2>&1); echo "$inst" > "$OUT/install.log"
case "$inst" in INSTALLED:*) say "$inst";; *) say "install answered: $(tr '\\n' ' ' <<<"$inst")"; say "remove script: $(O 'sh /tmp/cold/cold-remove.sh' </dev/null 2>&1 | tail -n 1)"; stop "the test was not installed";; esac
T0=$(date +%s); el(){ echo $(( $(date +%s)-T0 )); }
say "restarting the router normally; our system should start from memory (its own automatic restart: ${SEC}s after it starts)"
O 'sync; (sleep 1; reboot) >/dev/null 2>&1 </dev/null & echo asked' </dev/null | grep -q asked || say "NOTE no answer to the restart request; watching anyway"
ssh -F /dev/null -S "$CTL" -O exit x >/dev/null 2>&1
isold(){ timeout 12 ssh -F /dev/null -p $PORT -o BatchMode=yes -o PubkeyAuthentication=no -o ControlPath=none -o StrictHostKeyChecking=yes -o UserKnownHostsFile="$PIN" -o GlobalKnownHostsFile=/dev/null -o ConnectTimeout=4 root@$R true 2>&1 </dev/null | grep -q 'Permission denied'; }
wifi_cycle(){ networksetup -setairportpower $IF off; sleep 2; networksetup -setairportpower $IF on; }
''')
cut('up=""; while [ "$(el)" -lt $((SEC-20)) ]','bad=0; ck(){','''up=""; oldback=""; lost=""; cycled=0; pf=0; never=""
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
''')
r('''	ck "same kernel session, no restart" "$B1" "$(N 'cat /proc/sys/kernel/random/boot_id')"\n''','''	B0=$B1; B1=$(N 'cat /proc/sys/kernel/random/boot_id'); ck "a real restart happened (new kernel session)" yes "$([ -n "$B1" ] && [ "$B1" != "$B0" ] && echo yes || echo no)"
	ck "our one-time script ran once and cleaned up before the switch" "1 1 1" "$(N 'for x in "removed itself and checked" "nothing is left in storage" "coldtest: switching"; do dmesg | grep -c "$x"; done' | tr '\\n' ' ' | sed 's/ $//')"
	ck "the original modem programs never started in this session" 0 "$(N 'dmesg | sed "/ramsys: disconnecting/q" | grep -cE "ccci_mdinit|ccci_fsd\\]"')"
	for i in $(seq 1 12); do miss=$(N 'for m in $(cat /etc/modules.d/10-telstra); do grep -q "^$(echo $m | tr - _) " /proc/modules || echo -n "$m "; done; echo checked'); [ "$miss" = checked ] && break; sleep 5; done
	ck "our system loaded all 47 router drivers by itself (missing ones are listed)" "47 checked" "$(N 'wc -l < /etc/modules.d/10-telstra' | tr -d ' ') $miss"
	ck "hw_nat is loaded" 1 "$(N 'grep -c "^hw_nat " /proc/modules')"
	# the checks above are reported, but only the safety checks below decide whether the Wi-Fi and mobile tests may run
	early=$bad; bad=0; say "kernel log still starts at the beginning of this start: $(N 'dmesg | grep -c "Booting Linux"') (0 = early lines are gone, so the log checks above can fail for that reason alone)"
''')
r("sleep 50; ck \"still running after 50s","for i in $(seq 1 20); do [ \"$(N \"iptables -S INPUT | sed -n '1s/.* //p'\")\" = DROP ] && break; sleep 3; done; sleep 50; ck \"still running after 50s")
cut("		# before ANY internet traffic: the hw_nat hooks","		ck \"modem and cooling programs are running\"",'''		hk0=$(N 'echo "$([ -e /ram/want-nohwnat ] && echo wanted || echo not-wanted) $(grep -c "^hw_nat " /proc/modules)"'); ck "the original traffic driver is in use, with its normal settings" "not-wanted 1" "$hk0"
''')
cut("			hk=$(N 'echo","			 pn=0;","")
cut('			ck "the fast path was not used after','			say "helper processor:','''			say "fast-path messages in the kernel log: $(grep -c set_wifi_info "$ALL") (information only)"\n''')
r("# 5 GHz starts, 2.4 GHz starts, 5 GHz stops, 2.4 GHz stops (one stop each is the takeover from the original system), no stop after a start","# 5 GHz starts, 2.4 GHz starts, 5 GHz stops, 2.4 GHz stops. A cold start has no takeover, so there must be no stops at all")
r('"1 1 1 1 not-restarted"','"1 1 0 0 not-restarted"')
r('''else say "FAIL the new system never answered (this can be safe: the router restarts itself if a check fails)"; bad=1; fi''','''elif [ -n "$never" ]; then say "FAIL the router never went down, so the test did not start. It is removed below"; bad=1
elif [ -n "$oldback" ]; then say "FAIL our system was not seen; the ORIGINAL system is back after ${oldback}s. The reason is read below"; bad=1
else say "FAIL neither system answered within 7 minutes. Still watching for the original system"; bad=1; fi''')
r('back=""; told=""','back=$oldback; told=""')
r('while [ "$(el)" -lt $GIVEUP ]; do\n\tif [ -n "$up" ]','while [ -z "$back" ] && [ "$(el)" -lt $GIVEUP ]; do\n\tif [ -n "$up" ]')
i=s.index("# --- restart: ask for it now"); t=s[i:]; a=t.index("isold(){"); z=t.index("\n",a)+1; s=s[:i]+t[:a]+t[z:]
r('[ $bad = 0 ] && say "RESULT: ALL PASSED"','''# --- the original system is back: log in again, check that nothing is left, and read why (only small reads)
if [ -n "$back" ]; then
	forget; sleep 20; ok=""; for i in $(seq 1 10); do
		# only send the password when the router answers with its saved identity, and never again after it was refused
		if isold; then "${OLD[@]}" "${OLDAUTH[@]}" -M -S "$CTL" -fN root@$R 2> "$W/login.err" && { ok=1; break; }; grep -q 'Permission denied' "$W/login.err" && { say "the router refused the password; not trying again"; break; }
		else wifi_cycle; sleep 20; fi; sleep 5
	done
	if [ -z "$ok" ]; then say "FAIL could not log in for the cleanup check. Run cold-remove.sh by hand"; bad=1
	else
		O 'cat > /tmp/cold-remove.sh' < cold-remove.sh; ck "cleanup checked: nothing from the test is stored" "REMOVED: nothing from the cold-start test is left in storage" "$(O 'sh /tmp/cold-remove.sh; rm -f /tmp/cold-remove.sh' </dev/null 2>&1 | tail -n 1)"
		ck "the original system runs from its own partition, activation OK" "19.07.7 root=/dev/mmcblk0p41 success" "$(O 'echo "$(sed -n "s/^DISTRIB_RELEASE=.\\(.*\\)./\\1/p" /etc/openwrt_release) $(tr " " "\\n" < /proc/cmdline | grep ^root= | tail -1) $(cat /proc/ccci_res)"' </dev/null)"
		ck "settings storage has no errors" 0 "$(O 'd=$(awk "\\$2==\\"/overlay\\"{print \\$1}" /proc/mounts); cat /sys/fs/ext4/${d##*/}/errors_count' </dev/null)"
		ck "the security fixes are still on (services off, rules)" "off off 4 4" "$(O 'echo "$(pidof wfa_dut >/dev/null && echo ON || echo off) $(pidof modem_webapi >/dev/null && echo ON || echo off) $(iptables -S input_rule | grep -c limit-local-services) $(ip6tables -S input_rule | grep -c limit-local-services)"' </dev/null)"
		O 'dmesg | grep -E "coldtest:|ramsys:|ramguard:"' </dev/null | tail -n 12 | tee -a "$OUT/summary.txt"
		P1=$(O "$LOGPOS" </dev/null); say "crash-log position after the test: $P1 ($([ "$P1" = "$P0" ] && echo 'unchanged' || echo 'CHANGED: a new entry was saved'))"
	fi
fi
[ "${early:-0}" = 0 ] || bad=1
[ $bad = 0 ] && say "RESULT: ALL PASSED"''')
open(D+"cold/mac/run-cold-mac.sh","w").write(s)
print("written:",len(s.splitlines()),"lines; old switch command left:",s.count("ram-switch.log 2>&1"),"| hooks-off checks left:",len(re.findall("HWNAT-OFF",s)),"| isold definitions:",len(re.findall(r"(?m)^isold\(\)",s)))
