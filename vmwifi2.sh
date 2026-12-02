#!/bin/bash
# VM-only: (1) a changed calibration copy must be reported, (2) the device counter must count a real device (checked on eth0, where the VM's own network answers)
set -u; cd /b/vmram || exit 1; pkill -x qemu-system-aar 2>/dev/null; sleep 1; cp disk.img y.img; rm -rf yk yk.pub; ssh-keygen -q -t ed25519 -N "" -C ramtest -f yk
qemu-system-aarch64 -machine virt,gic-version=3 -cpu cortex-a55 -smp 4 -m 1600 -nographic -kernel /exp/test-kernel/Image-4.19.190-TEST-ONLY -append "init=/etc/preinit root=/dev/vda1 rootwait console=ttyAMA0 loglevel=7" \
 -drive file=y.img,format=raw,if=none,id=d -device virtio-blk-pci,drive=d -device i6300esb -action watchdog=reset \
 -netdev user,id=n0,restrict=on,net=192.168.1.0/24,host=192.168.1.2,dns=192.168.1.3,dhcpstart=192.168.1.100,hostfwd=tcp:127.0.0.1:2201-192.168.1.1:22 -device virtio-net-pci,netdev=n0 > y.log 2>&1 </dev/null & Q=$!
C0="-q -F /dev/null -p 2201 -o IdentitiesOnly=yes -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o ConnectTimeout=5 -o BatchMode=yes -o HostKeyAlgorithms=+ssh-rsa -o PubkeyAcceptedAlgorithms=+ssh-rsa"
X(){ timeout 60 ssh $C0 -i key root@127.0.0.1 "$1" 2>/dev/null </dev/null; }; N(){ timeout 30 ssh $C0 -i yk root@127.0.0.1 "$@" 2>/dev/null </dev/null; }
for i in $(seq 1 30); do [ "$(X 'echo up')" = up ] && break; sleep 3; done; sleep 6
X 'mkdir -p /mnt/vendor/nvcfg; for b in 2g 5g; do { printf "\025\171"; head -c 131070 /dev/urandom; } > /mnt/vendor/nvcfg/e2p-$b; done; head -c 3584 /dev/urandom > /mnt/vendor/nvcfg/e2p
for n in 1 2; do sed -i -e "s/^SSID1=.*/SSID1=FAKE-$n/" -e "s/^WPAPSK1=.*/WPAPSK1=fakepassword$n/" -e "s/^AuthMode=.*/AuthMode=WPA2PSK/" -e "s/^EncrypType=.*/EncrypType=AES/" -e "s/^BssidNum=.*/BssidNum=1/" /etc/wireless/mediatek/mt7915.$n.dat; done
for i in ra0 rai0; do ip link add $i type dummy; ip link set $i up; done'
for f in /exp/out/ram-wifi.tgz:/tmp/s.tgz /exp/ram/ram-switch.sh:/tmp/s.sh yk.pub:/tmp/ramtest.pub; do timeout 60 ssh $C0 -i key root@127.0.0.1 "cat > ${f#*:}" < ${f%%:*}; done
X "sh /tmp/s.sh /tmp/s.tgz $(sha256sum /exp/out/ram-wifi.tgz | cut -d' ' -f1) 200 >/dev/null 2>&1 &"; sleep 12
for i in $(seq 1 25); do [ "$(N 'echo new')" = new ] && break; sleep 3; done; sleep 12
N 'sed "s|^sha256sum .* > /tmp/e2p.after|printf Z >> /mnt/vendor/nvcfg/e2p-5g; &|" /ram/wifi-test.sh > /tmp/wt.sh; grep -c "printf Z" /tmp/wt.sh; sh /tmp/wt.sh'
N 'grep -q "copies CHANGED" /tmp/wifi-test.log && echo "PASS a changed calibration copy is reported" || { echo "FAIL not reported:"; cat /tmp/wifi-test.log; }'
# run the script's own counting command, with eth0 in place of ra0
L=$(grep -m1 'showmacs' /exp/ram/linux/run-test.sh); eval "$(echo "$L" | sed 's/; set -- .*//; s/for i in ra0 rai0/for i in eth0 rai0/')"
echo "device counter: [$c]"; set -- $c 0 0; [ "$1" -ge 1 ] && [ "$2" = 0 ] && echo "PASS counter sees the device on one port and none on the empty one" || echo "FAIL counter"
kill $Q; wait $Q 2>/dev/null; rm -f y.img yk yk.pub
