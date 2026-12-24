#!/bin/bash
. /exp/vmguard-lib.sh; truncate -s 0 serial.log
echo "##### 1. normal start"; mk good ':'; boot good.img; waitmode main 30 || { tail -25 serial.log; off; exit 1; }
ck "this start was counted before the system ran" "1 1" "$(rec good.img)"; ck "the settings area is ours and writable" ext4 "$(S "awk '\$2==\"/overlay\"{print \$3}' /proc/mounts")"
for i in $(seq 1 20); do [ "$(rec good.img)" = "0 0" ] && break; sleep 2; done; ck "counter reset once healthy" "0 0" "$(rec good.img)"; ck "the independent timer stopped" yes "$(S '[ -e /tmp/bootguard.ok ] && echo yes')"
S 'echo hello > /etc/my-setting; uci set system.@system[0].hostname=kept; uci commit; sync'; sleep 65; ck "still running after the 60s deadline" main "$(mode)"; S reboot; sleep 12; waitmode main 30; ck "settings kept after a restart" "hello kept" "$(S 'echo $(cat /etc/my-setting) $(uci get system.@system[0].hostname)')"
echo "##### 2. three interrupted starts open the rescue"; for i in $(seq 1 20); do [ "$(rec good.img)" = "0 0" ] && break; sleep 2; done; off
for i in 1 2 3; do b0=$(rec good.img); boot good.img; for j in $(seq 1 40); do [ "$(rec good.img)" != "$b0" ] && break; sleep 0.3; done; sleep 1; off; echo "   counter after interrupted start $i: $(rec good.img)"; done
boot good.img; waitmode rescue 30 || { tail -25 serial.log; }; ck "rescue started" rescue "$(mode)"; ck "rescue runs from memory, nothing from storage attached" "tmpfs 0" "$(S 'echo $(awk "\$2==\"/\"{t=\$3} END{print t}" /proc/mounts) $(grep -cE "^/dev/(root|vd|loop)| (ext4|squashfs|overlay) " /proc/mounts)')"
ck "rescue ignores saved settings" "no" "$(S '[ -e /etc/my-setting ] || [ "$(uci get system.@system[0].hostname)" = kept ] && echo yes || echo no')"
ck "every disk is locked (number NOT locked)" 0 "$(S 'n=0; for d in /sys/class/block/vd*; do [ "$(cat $d/ro)" = 1 ] || n=$((n+1)); done; echo $n')"; ck "no ext4 active" features "$(S 'ls /sys/fs/ext4')"
ck "password login refused" refused "$(timeout 12 ssh -q -F /dev/null -o PubkeyAuthentication=no -o BatchMode=yes -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -p 2301 root@127.0.0.1 true 2>/dev/null </dev/null && echo ACCEPTED || echo refused)"
ck "rescue services only" "dnsmasq dropbear netifd odhcpd rpcd" "$(S 'for p in dnsmasq dropbear netifd odhcpd rpcd uhttpd bootguard-ok; do pidof $p >/dev/null && echo $p; done | sort | tr "\n" " " | sed "s/ $//"')"
echo "   memory used in rescue: $(S "free | awk '/Mem:/{printf \"%d MB\", \$3/1024}'")"; off
echo "##### 3. after the rescue, the main system gets one more try"; boot good.img; waitmode main 30; ck "main system tried again" main "$(mode)"; ck "its settings are still there" hello "$(S 'cat /etc/my-setting')"
for i in $(seq 1 20); do [ "$(rec good.img)" = "0 0" ] && break; sleep 2; done; ck "healthy again: counter reset" "0 0" "$(rec good.img)"; off
echo "##### messages"; tr -d '\r' < serial.log | grep -oE '(bootguard|rescue): .*' | sort | uniq -c | head -14; echo "panics: $(grep -cE 'Kernel panic|Oops' serial.log)"
[ $fail = 0 ] && echo "GUARD TEST 1: ALL PASSED" || echo "GUARD TEST 1: SOME CHECKS FAILED"
[ $fail = 0 ]
