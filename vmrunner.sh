#!/bin/bash
# VM-only: run the exact Linux script against a VM with a working watchdog, then two deliberate freezes
set -u; cd /b/vmram || exit 1; pkill -x qemu-system-aar 2>/dev/null; sleep 1; rm -rf rt; mkdir rt
bash /exp/ram/build-wired.sh || exit 1
vm(){ cp disk.img r.img; qemu-system-aarch64 -machine virt,gic-version=3 -cpu cortex-a55 -smp 4 -m 1600 -nographic -kernel /exp/test-kernel/Image-4.19.190-TEST-ONLY -append "init=/etc/preinit root=/dev/vda1 rootwait console=ttyAMA0 loglevel=7" \
 -drive file=r.img,format=raw,if=none,id=d,cache=writethrough -device virtio-blk-pci,drive=d $1 \
 -netdev user,id=n0,restrict=on,net=192.168.1.0/24,host=192.168.1.2,dns=192.168.1.3,dhcpstart=192.168.1.100,hostfwd=tcp:127.0.0.1:2201-192.168.1.1:22 -device virtio-net-pci,netdev=n0 \
 -netdev user,id=n1,restrict=on,net=192.168.1.0/24,host=192.168.1.4,dns=192.168.1.5,dhcpstart=192.168.1.120 -device virtio-net-pci,netdev=n1 > $2 2>&1 </dev/null & Q=$!; }
O="-q -F /dev/null -i key -p 2201 -o IdentitiesOnly=yes -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o ConnectTimeout=5 -o BatchMode=yes -o HostKeyAlgorithms=+ssh-rsa -o PubkeyAcceptedAlgorithms=+ssh-rsa"
X(){ timeout 40 ssh $O root@127.0.0.1 "$1" 2>/dev/null </dev/null; }; w(){ for i in $(seq 1 $1); do [ "$(X 'sed -n "s/^DISTRIB_RELEASE=.\(.*\)./\1/p" /etc/openwrt_release')" = 19.07.7 ] && return 0; sleep 3; done; return 1; }
WD="-device i6300esb -action watchdog=reset"
part=${1:-all}
if [ $part = all ] || [ $part = run ]; then
echo "##### A. the real Linux script"; vm "$WD" ra.log; w 30 || { echo "old system did not start"; tail -8 ra.log; kill -9 $Q; exit 1; }; sleep 6
echo "old system watchdog: $(X 'ubus call system watchdog' | tr -d '\n\t')"; ssh-keyscan -p 2201 127.0.0.1 2>/dev/null > rt/pin; echo "old identity lines: $(grep -c . rt/pin)"
bash /exp/ram/make-bundle.sh /b/vmram/rt/pin >/dev/null; rm -rf rt/b; cp -a /exp/out/telstra-ram-test rt/b
RAMTEST_VM=1 RAMTEST_SEC=150 RAMTEST_PIN=/b/vmram/rt/pin RAMTEST_OLDKEY=/b/vmram/key timeout 400 bash rt/b/run-test.sh; echo "script exit: $?"
echo "wrong identity: $(sed 's/AAAA[A-Za-z0-9+\/]*/AAAAC3NzaC1lZDI1NTE5AAAAIGq5Q1p4n7c1Zb5d0yY3m0m0b1Qm1l8xJm2c3f4h5j6k/' rt/pin > rt/badpin; RAMTEST_VM=1 RAMTEST_PIN=/b/vmram/rt/badpin RAMTEST_OLDKEY=/b/vmram/key timeout 60 bash rt/b/run-test.sh 2>&1 | grep -c 'STOPPED: could not log in') refusal"
echo "panics: $(grep -cE 'Kernel panic|Oops|BUG:' ra.log)"; kill $Q; wait $Q 2>/dev/null; fi
freeze(){ # name, device options, timer seconds
 vm "$2" rf.log; w 30 || { echo "old system did not start"; kill -9 $Q; return; }; sleep 5; rm -rf fz; mkdir fz; tar -xzf /exp/out/ram-wired.tgz -C fz
 sed -i 's/^echo "ramsys: disconnecting the old system"$/echo "ramsys: TEST FREEZE"; while :; do sleep 1000; done/' fz/ram/start.sh; grep -q 'TEST FREEZE' fz/ram/start.sh || { echo "freeze not added"; kill -9 $Q; return; }
 tar -C fz -czf fz.tgz .; S=$(sha256sum fz.tgz | cut -d' ' -f1); B=$(X 'cat /proc/sys/kernel/random/boot_id')
 timeout 60 ssh $O root@127.0.0.1 'cat > /tmp/s.tgz' < fz.tgz; timeout 60 ssh $O root@127.0.0.1 'cat > /tmp/s.sh' < /exp/ram/ram-switch.sh
 X "sh /tmp/s.sh /tmp/s.tgz $S $3 >/dev/null 2>&1 &"; T=$(date +%s); sleep 12; w 50; B2=$(X 'cat /proc/sys/kernel/random/boot_id')
 { [ -n "$B2" ] && [ "$B2" != "$B" ] && grep -q 'TEST FREEZE' rf.log; } && echo "PASS $1: froze, original back after $(( $(date +%s)-T ))s (timer fired: $(grep -c 'time limit reached' rf.log))" || { echo "FAIL $1"; tail -6 rf.log | cut -c1-140; }
 kill $Q; wait $Q 2>/dev/null; }
if [ $part = all ] || [ $part = freeze ]; then echo "##### B. deliberate freezes"; freeze "watchdog only (timer set to 1 hour)" "$WD" 3600; freeze "timer only (no watchdog)" "" 60; fi
rm -f r.img
