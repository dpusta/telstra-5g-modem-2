#!/bin/bash
# VM-only: switch from the old system to the exact first-test image; both wired ports must work, then the timer must bring the old system back
set -u; cd /b/vmram || exit 1; pkill -x qemu-system-aar 2>/dev/null; sleep 1; cp disk.img w.img; IMG=/exp/out/ram-wired.tgz; SUM=$(sha256sum $IMG | cut -d' ' -f1)
install -m 600 /exp/ram/private/ramtest_key /b/vmram/rk
qemu-system-aarch64 -machine virt,gic-version=3 -cpu cortex-a55 -smp 4 -m 1600 -nographic -kernel /exp/test-kernel/Image-4.19.190-TEST-ONLY -append "init=/etc/preinit root=/dev/vda1 rootwait console=ttyAMA0 loglevel=7" \
 -drive file=w.img,format=raw,if=none,id=d,cache=writethrough -device virtio-blk-pci,drive=d \
 -netdev user,id=n0,restrict=on,net=192.168.1.0/24,host=192.168.1.2,dns=192.168.1.3,dhcpstart=192.168.1.100,hostfwd=tcp:127.0.0.1:2201-192.168.1.1:22 -device virtio-net-pci,netdev=n0 \
 -netdev user,id=n1,restrict=on,net=192.168.1.0/24,host=192.168.1.4,dns=192.168.1.5,dhcpstart=192.168.1.120,hostfwd=tcp:127.0.0.1:2202-192.168.1.1:22 -device virtio-net-pci,netdev=n1 > w.log 2>&1 </dev/null & Q=$!
O="-q -F /dev/null -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o ConnectTimeout=5 -o BatchMode=yes -o IdentitiesOnly=yes -o HostKeyAlgorithms=+ssh-rsa -o PubkeyAcceptedAlgorithms=+ssh-rsa"
X(){ timeout 40 ssh $O -i $1 -p $2 root@127.0.0.1 "$3" 2>/dev/null </dev/null; }; V='sed -n "s/^DISTRIB_RELEASE=.\(.*\)./\1/p" /etc/openwrt_release'
w(){ for i in $(seq 1 $4); do [ "$(X $1 $2 "$V")" = "$3" ] && return 0; sleep 3; done; return 1; }
fail=0; ck(){ if [ "$2" = "$3" ]; then echo "PASS $1"; else echo "FAIL $1 (wanted '$2', got '$(echo "$3" | tr '\n' ' ' | head -c 140)')"; fail=1; fi; }
w key 2201 19.07.7 30 || { echo "old system did not start"; tail -15 w.log; kill -9 $Q; exit 1; }; sleep 6
for p in $IMG:/tmp/sys.tgz /exp/ram/ram-switch.sh:/tmp/ram-switch.sh; do timeout 60 ssh $O -i key -p 2201 root@127.0.0.1 "cat > ${p#*:}" < ${p%%:*}; done
X key 2201 "sh /tmp/ram-switch.sh /tmp/sys.tgz $SUM 90 > /tmp/switch.log 2>&1 &"; T0=$(date +%s); sleep 10
w rk 2201 25.12.7 25; ck "first port: our system answers with the test key" 25.12.7 "$(X rk 2201 "$V")"
ck "second port: our system answers too" 25.12.7 "$(X rk 2202 "$V")"
ck "both ports are in the home network" "eth0 eth1" "$(X rk 2201 'echo $(ls /sys/class/net/br-lan/brif)')"
ck "no internet connection is set up" "0" "$(X rk 2201 'uci show network | grep -cE "^network\.wan6?="')"
ck "password login refused" "refused" "$(timeout 15 ssh $O -o PubkeyAuthentication=no -p 2201 root@127.0.0.1 true 2>/dev/null && echo ACCEPTED || echo refused)"
w key 2201 19.07.7 60; ck "timer brought the old system back" 19.07.7 "$(X key 2201 "$V")"; echo "back after $(( $(date +%s)-T0 ))s"
echo "panics: $(grep -cE 'Kernel panic|Oops|BUG:' w.log)"; kill $Q 2>/dev/null; wait $Q 2>/dev/null; rm -f w.img rk
[ $fail = 0 ] && echo "WIRED IMAGE TEST: ALL PASSED" || echo "WIRED IMAGE TEST: SOME CHECKS FAILED"
[ $fail = 0 ]
