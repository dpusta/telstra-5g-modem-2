#!/bin/bash
# VM-only: see what the switch script itself prints (no handover)
cd /b/vmram; tr -d '\r' < serial.log > s.txt
echo "starts of Linux in the log: $(grep -c 'Booting Linux' s.txt)"
echo "##### lines just before each restart"; grep -n 'Booting Linux' s.txt | cut -d: -f1 | tail -n +2 | while read n; do sed -n "$((n-26)),$((n-1))p" s.txt | cut -c1-150; echo "-------- restart"; done
echo "##### messages from our scripts"; grep -nE 'ramsys|ramguard|upgraded|sysupgrade|chroot|panic|Oops|sysrq|Emergency|reboot:' s.txt | cut -c1-160 | head -30
pkill -x qemu-system-aar 2>/dev/null; sleep 1; cp disk.img dbg.img
qemu-system-aarch64 -machine virt,gic-version=3 -cpu cortex-a55 -smp 4 -m 1600 -nographic -kernel /exp/test-kernel/Image-4.19.190-TEST-ONLY -append "init=/etc/preinit root=/dev/vda1 rootwait console=ttyAMA0 loglevel=7" \
 -drive file=dbg.img,format=raw,if=none,id=d -device virtio-blk-pci,drive=d -netdev user,id=n0,restrict=on,net=192.168.1.0/24,host=192.168.1.2,dhcpstart=192.168.1.100,hostfwd=tcp:127.0.0.1:2201-192.168.1.1:22 -device virtio-net-pci,netdev=n0 > dbg.log 2>&1 </dev/null & Q=$!
O="-q -i key -F /dev/null -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o ConnectTimeout=5 -o BatchMode=yes -o HostKeyAlgorithms=+ssh-rsa -o PubkeyAcceptedAlgorithms=+ssh-rsa"
S(){ timeout 40 ssh $O -p 2201 root@127.0.0.1 "$1" 2>&1 </dev/null; }
for i in $(seq 1 25); do [ "$(S 'echo up')" = up ] && break; sleep 3; done
echo "##### copy files"; for p in sys.tgz:/tmp/sys.tgz /exp/ram/ram-switch.sh:/tmp/ram-switch.sh; do timeout 60 ssh $O -p 2201 root@127.0.0.1 "cat > ${p#*:}" < ${p%%:*}; echo "${p#*:} copy exit $?"; done
S 'ls -la /tmp/sys.tgz /tmp/ram-switch.sh; df -m /tmp | tail -1; grep -E "MemFree|MemAvail" /proc/meminfo; for a in id sha256sum cut awk cmp tar mount chroot gzip ubus sync; do command -v $a >/dev/null && printf "%s " $a || printf "MISSING-%s " $a; done; echo'
echo "##### wrong checksum"; S "sh /tmp/ram-switch.sh /tmp/sys.tgz 0000 120 check-only; echo exit \$?"
echo "##### right checksum, checks only"; S "sh -x /tmp/ram-switch.sh /tmp/sys.tgz $(sha256sum sys.tgz | cut -d' ' -f1) 120 check-only 2>&1 | tail -22; echo; ls -ld /tmp/ramsys /tmp/ramguard 2>&1"
kill $Q 2>/dev/null; wait $Q 2>/dev/null; rm -f dbg.img
