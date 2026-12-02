#!/bin/bash
# VM-only: the exact Wi-Fi bundle against an old system with FAKE radios (dummy devices), FAKE settings and FAKE calibration
set -u; cd /b/vmram || exit 1; pkill -x qemu-system-aar 2>/dev/null; sleep 1; cp disk.img x.img; rm -rf wt; mkdir wt
WIFI=1 bash /exp/ram/build-wired.sh >/dev/null || exit 1
qemu-system-aarch64 -machine virt,gic-version=3 -cpu cortex-a55 -smp 4 -m 1600 -nographic -kernel /exp/test-kernel/Image-4.19.190-TEST-ONLY -append "init=/etc/preinit root=/dev/vda1 rootwait console=ttyAMA0 loglevel=7" \
 -drive file=x.img,format=raw,if=none,id=d,cache=writethrough -device virtio-blk-pci,drive=d -device i6300esb -action watchdog=reset \
 -netdev user,id=n0,restrict=on,net=192.168.1.0/24,host=192.168.1.2,dns=192.168.1.3,dhcpstart=192.168.1.100,hostfwd=tcp:127.0.0.1:2201-192.168.1.1:22 -device virtio-net-pci,netdev=n0 \
 -netdev user,id=n1,restrict=on,net=192.168.1.0/24,host=192.168.1.4,dns=192.168.1.5,dhcpstart=192.168.1.120 -device virtio-net-pci,netdev=n1 > x.log 2>&1 </dev/null & Q=$!
O="-q -F /dev/null -i key -p 2201 -o IdentitiesOnly=yes -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o ConnectTimeout=5 -o BatchMode=yes -o HostKeyAlgorithms=+ssh-rsa -o PubkeyAcceptedAlgorithms=+ssh-rsa"
X(){ timeout 60 ssh $O root@127.0.0.1 "$1" 2>/dev/null </dev/null; }
for i in $(seq 1 30); do [ "$(X 'echo up')" = up ] && break; sleep 3; done; sleep 6
X 'mkdir -p /mnt/vendor/nvcfg; for b in 2g 5g; do { printf "\025\171"; head -c 131070 /dev/urandom; } > /mnt/vendor/nvcfg/e2p-$b; done; head -c 3584 /dev/urandom > /mnt/vendor/nvcfg/e2p
for n in 1 2; do f=/etc/wireless/mediatek/mt7915.$n.dat; sed -i -e "s/^SSID1=.*/SSID1=FAKE-TEST-$n/" -e "s/^WPAPSK1=.*/WPAPSK1=fakepassword$n/" -e "s/^AuthMode=.*/AuthMode=WPA2PSK;OPEN/" -e "s/^EncrypType=.*/EncrypType=AES/" -e "s/^BssidNum=.*/BssidNum=1/" $f; done
for i in ra0 rai0; do ip link add $i type dummy; ip link set $i up; brctl addif br-lan $i; done'
echo "fake setup: ports [$(X 'echo $(ls /sys/class/net/br-lan/brif)')], calibration sizes [$(X 'wc -c < /mnt/vendor/nvcfg/e2p-2g; wc -c < /mnt/vendor/nvcfg/e2p-5g' | tr '\n' ' ')], settings lines [$(X 'grep -cE "^(SSID1=FAKE|WPAPSK1=fake|AuthMode=WPA2PSK|EncrypType=AES|BssidNum=1$)" /etc/wireless/mediatek/mt7915.1.dat')]"
ssh-keyscan -p 2201 127.0.0.1 2>/dev/null > wt/pin; bash /exp/ram/make-bundle.sh /b/vmram/wt/pin wifi >/dev/null || echo "BUNDLE FAILED"; cp -a /exp/out/telstra-wifi-test wt/b; S=$(sha256sum wt/b/system.tgz | cut -d' ' -f1)
echo "##### unsafe setups must be refused (checks only, nothing can start)"
timeout 60 ssh $O root@127.0.0.1 'cat > /tmp/s.tgz' < wt/b/system.tgz; timeout 60 ssh $O root@127.0.0.1 'cat > /tmp/s.sh' < wt/b/ram-switch.sh
t(){ # name, breaking command, expected message
 X "cp -a /etc/wireless/mediatek /tmp/keepw; cp -a /mnt/vendor/nvcfg /tmp/keepc; $2"
 r=$(X "sh /tmp/s.sh /tmp/s.tgz $S 120 check-only"); echo "$r" | grep -q "STOPPED: .*$3" && echo "PASS refused: $1" || echo "FAIL $1 -> [$r]"
 X 'rm -rf /etc/wireless/mediatek/* /mnt/vendor/nvcfg/*; cp -a /tmp/keepw/. /etc/wireless/mediatek/; cp -a /tmp/keepc/. /mnt/vendor/nvcfg/; rm -rf /tmp/keepw /tmp/keepc; rmdir /tmp/ramsys /tmp/ramguard'; }
D=/etc/wireless/mediatek/mt7915; C=/mnt/vendor/nvcfg
t "open network" "sed -i 's/^AuthMode=.*/AuthMode=OPEN;OPEN/' $D.1.dat" "not protected"
t "no encryption" "sed -i 's/^EncrypType=.*/EncrypType=NONE/' $D.2.dat" "does not use AES"
t "old WPA1 only" "sed -i 's/^AuthMode=.*/AuthMode=WPAPSK/' $D.2.dat" "not protected"
t "short password" "sed -i 's/^WPAPSK1=.*/WPAPSK1=short/' $D.1.dat" "name or password is missing"
t "no network name" "sed -i 's/^SSID1=.*/SSID1=/' $D.2.dat" "name or password is missing"
t "two networks on one radio" "sed -i 's/^BssidNum=.*/BssidNum=2/' $D.1.dat" "exactly one network"
t "missing calibration" "rm $C/e2p-5g" "could not copy"
t "cut-off calibration" "head -c 1000 $C/e2p-2g > /tmp/z; cp /tmp/z $C/e2p-2g" "not MT7915"
t "calibration for another chip" "printf 'AA' | dd of=$C/e2p-2g conv=notrunc" "not MT7915"
t "missing settings file" "rm $D.1.dat; [ ! -e $D.1.dat ]" "could not copy"
h0=$(X "cat $C/e2p* | sha256sum | cut -d' ' -f1"); X 'rm -rf /tmp/s.tgz /tmp/s.sh'
echo "##### the exact Linux script, Wi-Fi mode"
RAMTEST_VM=1 RAMTEST_SEC=230 RAMTEST_PIN=/b/vmram/wt/pin RAMTEST_OLDKEY=/b/vmram/key timeout 330 bash wt/b/run-test.sh; echo "script exit: $?"
for i in $(seq 1 10); do h1=$(X "cat $C/e2p* | sha256sum | cut -d' ' -f1"); [ -n "$h1" ] && break; sleep 3; done
[ -n "$h0" ] && [ "$h0" = "$h1" ] && echo "PASS stored calibration unchanged after the restart" || echo "FAIL stored calibration: [$h0] [$h1]"
echo "passwords in the results or log: $(grep -rl fakepassword wt/b/results-* x.log 2>/dev/null | wc -l) (expected 0); panics: $(grep -cE 'Kernel panic|Oops|BUG:' x.log)"
kill $Q; wait $Q 2>/dev/null; rm -f x.img
