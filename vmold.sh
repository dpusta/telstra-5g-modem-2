#!/bin/bash
# VM-only: why doesn't the old system become reachable?
cd /b/vmram; pkill -x qemu-system-aar 2>/dev/null; sleep 1; cp disk.img old-dbg.img
echo "old SSH server: $(strings -a /b/root/usr/sbin/dropbear | grep -m1 -E '^(SSH-2.0-)?dropbear_?[0-9v ]|^20(1[0-9]|2[0-9])\.[0-9]+$'); knows ed25519 keys: $(strings -a /b/root/usr/sbin/dropbear | grep -c 'ssh-ed25519')"
echo "old /etc/preinit:"; head -20 /b/root/etc/preinit; echo "old /sbin/init: $(file -b /b/root/sbin/init | cut -c1-70)"; ls -la /b/vmram/old/dev | head -5; echo "preinit hooks: $(ls /b/root/lib/preinit | tr '\n' ' ')"
timeout 50 qemu-system-aarch64 -machine virt,gic-version=3 -cpu cortex-a55 -smp 4 -m 1600 -nographic -kernel /exp/test-kernel/Image-4.19.190-TEST-ONLY \
 -append "init=/etc/preinit root=/dev/vda1 rootwait console=ttyAMA0 ignore_loglevel printk.devkmsg=on init_debug=3" -drive file=old-dbg.img,format=raw,if=none,id=d -device virtio-blk-pci,drive=d \
 -netdev user,id=n0,restrict=on,net=192.168.1.0/24,host=192.168.1.2,dhcpstart=192.168.1.100 -device virtio-net-pci,netdev=n0 > old.log 2>&1 </dev/null
tr -d '\r' < old.log > old.txt; echo "##### after the old system starts ($(wc -l < old.txt) lines)"; sed -n '/Run \/etc\/preinit/,$p' old.txt | grep -vE 'Command: |Message:|rule_handle|SUBSYSTEM|DEVPATH|MODALIAS|hotplug|SEQNUM|ACTION=|MAJOR=|MINOR=|DEVNAME|DEVMODE|/dev/(tty|loop|ram|mem|port)|0666|0600' | head -70 | cut -c1-150
echo "##### last lines"; tail -6 old.txt | cut -c1-150
