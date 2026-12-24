#!/bin/bash
. /exp/vmguard-lib.sh; truncate -s 0 serial.log; part=${1:-a}
torescue(){ waitmode rescue ${1:-80} && echo "PASS $2: rescue started by itself" || { echo "FAIL $2: no rescue (mode '$(mode)', records $(rec $3))"; tr -d '\r' < serial.log | tail -12 | cut -c1-130; fail=1; }; }
if [ $part = a ]; then
echo "##### 1. the main system crashes the kernel at every start"; mk crash 'printf "#!/bin/sh /etc/rc.common\nSTART=15\nstart(){ echo c > /proc/sysrq-trigger; }\n" > $R/etc/init.d/zcrash; chmod 755 $R/etc/init.d/zcrash; ln -s ../init.d/zcrash $R/etc/rc.d/S15zcrash'
boot crash.img; torescue 90 "kernel crash" crash.img; ck "crashes seen before the rescue" 3 "$(grep -c 'Kernel panic' serial.log)"; off; truncate -s 0 serial.log
echo "##### 2. startup hangs, but the watchdog is still fed (only the independent timer can help)"; mk hang 'printf "#!/bin/sh /etc/rc.common\nSTART=15\nstart(){ while :; do sleep 100; done; }\n" > $R/etc/init.d/zhang; chmod 755 $R/etc/init.d/zhang; ln -s ../init.d/zhang $R/etc/rc.d/S15zhang; echo 25 > $R/etc/bootguard.deadline'
boot hang.img; torescue 90 "hang" hang.img; ck "restarts by the independent timer" 3 "$(grep -c 'not healthy after' serial.log)"; off; truncate -s 0 serial.log
echo "##### 3. SSH never starts (the network is up, but the system is not healthy)"; mk nossh 'unlink $R/etc/rc.d/S19dropbear; echo 25 > $R/etc/bootguard.deadline'
boot nossh.img; for i in $(seq 1 100); do [ "$(grep -c 'RESCUE' serial.log)" -ge 1 ] && break; sleep 2; done; ck "rescue chosen after 3 unhealthy starts" "1 3" "$(grep -c 'RESCUE' serial.log) $(grep -c 'not healthy after' serial.log)"; off; truncate -s 0 serial.log
fi
if [ $part = b ]; then
[ -s good.img ] || { echo "run vmguard1.sh first"; exit 1; }; cp good.img t.img
echo "##### 4. damaged counter records"
for c in "bad 1:one damaged, other 1:main:2 2" "0 bad:one damaged, other 0:main:1 1" "bad bad:both damaged:main:1 1" "3 0:different, the higher one counts:rescue:2 2" "bad 3:one damaged, other 3:rescue:2 2" "8 8:very high:rescue:2 2"; do
 IFS=: read -r v nm want after <<< "$c"; setrec t.img $v; boot t.img; for j in $(seq 1 60); do [ "$(rec t.img)" = "$after" ] && break; sleep 0.25; done; r=$(rec t.img); waitmode $want 30; ck "$nm: $want, records rewritten" "$want $after" "$(mode) $r"; off; done
echo "##### 5. storage that cannot be written: must not start the main system uncounted"; setrec t.img 0 0; boot t.img ",readonly=on"; waitmode rescue 30; ck "rescue on read-only storage" rescue "$(mode)"; off
echo "##### 6. factory reset keeps the counter working"; setrec t.img 0 0; boot t.img; waitmode main 30; S 'echo x > /etc/my-setting; sync; firstboot -y >/dev/null 2>&1; sync; reboot'; sleep 14; waitmode main 40; ck "main system after a factory reset, old setting gone" "main no" "$(mode) $(S '[ -e /etc/my-setting ] && echo yes || echo no')"
for i in $(seq 1 25); do [ "$(rec t.img)" = "0 0" ] && break; sleep 2; done; ck "counter reset after it" "0 0" "$(rec t.img)"; off
echo "##### 7. destroyed settings area"; python3 -I -c '
import struct; f=open("t.img","r+b"); b=1<<20; f.seek(b); u=struct.unpack_from("<Q",f.read(96),40)[0]; f.seek(b+(u+65535)//65536*65536); f.write(b"\x5a"*8388608)'
setrec t.img 0 0; boot t.img; for i in $(seq 1 100); do m=$(mode); [ "$m" = main ] || [ "$m" = rescue ] && break; sleep 2; done; echo "   result: $m, records $(rec t.img)"; ck "reachable over SSH" yes "$([ "$m" = main ] || [ "$m" = rescue ] && echo yes)"; ck "the system itself is undamaged" yes "$(cmp -s <(head -c $((1048576+3800000)) t.img) <(head -c $((1048576+3800000)) good.img) && echo yes)"; off
fi
if [ $part = c ]; then
[ -s good.img ] || exit 1; cp good.img t.img; setrec t.img 0 0; echo "##### 8. random power cuts"; n=0; badrec=0
for i in $(seq 1 24); do boot t.img; sleep $(python3 -c 'import random;print(round(random.choice([random.uniform(.2,1.6),random.uniform(1.6,9)]),2))'); off; r=$(rec t.img); case "$r" in "bad bad") badrec=$((badrec+1));; esac; n=$((n+1)); done
ck "both records damaged by a power cut (times)" 0 "$badrec"; echo "   records after $n power cuts: $(rec t.img)"
boot t.img; for i in $(seq 1 40); do m=$(mode); [ "$m" = main ] || [ "$m" = rescue ] && break; sleep 2; done; echo "   next start: $m"; ck "reachable after $n power cuts" yes "$([ "$m" = main ] || [ "$m" = rescue ] && echo yes)"
off; boot t.img; waitmode main 40; ck "main system works afterwards" main "$(mode)"; for i in $(seq 1 25); do [ "$(rec t.img)" = "0 0" ] && break; sleep 2; done; ck "counter reset" "0 0" "$(rec t.img)"
ck "the system is byte-for-byte unchanged" yes "$(cmp -s <(head -c $((1048576+3800000)) t.img) <(head -c $((1048576+3800000)) good.img) && echo yes)"; off
fi
[ $fail = 0 ] && echo "GUARD TEST 2$part: ALL PASSED" || echo "GUARD TEST 2$part: SOME CHECKS FAILED"
[ $fail = 0 ]
