#!/bin/bash
# VM-only: run the router's CURRENT system (isolated, hardware services off), switch to ours from memory, and prove nothing on disk changes
set -u; W=/b/vmram; rm -rf $W; mkdir -p $W; cd $W; pkill -x qemu-system-aar 2>/dev/null; sleep 1
echo "tools present in our system: $(for a in pivot_root chroot mount umount mknod awk sort rmdir sync; do find /b/fin/bin /b/fin/sbin /b/fin/usr/bin /b/fin/usr/sbin -name $a | grep -q . && printf '%s ' $a || printf 'MISSING-%s ' $a; done)"
ssh-keygen -q -t rsa -b 3072 -N "" -C vm-test-only -f key
# --- old system copy: same programs, but hardware/vendor/proxy services off and no kernel modules ---
cp -a /b/root old; rm -rf old/lib/modules
# these three programs only start on the licensed router: use the official 19.07.7 ones in this VM. procd (which does the handover) stays the router's own
for f in sbin/init sbin/mount_root sbin/ubusd; do [ -s /b/off1907/$f ] && install -m 755 /b/off1907/$f old/$f || { echo "missing official $f"; exit 1; }; done
[ ! -e old/lib/libubus.so ] && install -m 755 /b/off1907/lib/libubus.so old/lib/libubus.so || { echo "could not add official libubus.so"; exit 1; }
cmp -s /b/root/sbin/procd old/sbin/procd && cmp -s /b/root/lib/libfstools.so old/lib/libfstools.so && echo "procd and libfstools: the router's own" || { echo "procd/libfstools differ"; exit 1; }
 for l in old/etc/rc.d/S*; do case $(basename $l) in S10boot|S10system|S11sysctl|S12log|S12rpcd|S19dropbear|S19firewall|S20network|S95done) ;; *) rm -f $l;; esac; done
rm -f old/etc/uci-defaults/* old/etc/hotplug.d/iface/9* ; install -m 600 key.pub old/etc/dropbear/authorized_keys; chmod 700 old/etc/dropbear
printf "config interface 'loopback'\n\toption ifname 'lo'\n\toption proto 'static'\n\toption ipaddr '127.0.0.1'\n\toption netmask '255.0.0.0'\n\nconfig interface 'lan'\n\toption type 'bridge'\n\toption ifname 'eth0'\n\toption proto 'static'\n\toption ipaddr '192.168.1.1'\n\toption netmask '255.255.255.0'\n" > old/etc/config/network
printf '#!/bin/sh\nmkdir -p /tmp/calib; mount -t ext4 /dev/vda2 /tmp/calib\nexit 0\n' > old/etc/rc.local; chmod 755 old/etc/rc.local
bash /exp/make-image.sh $W/old old.img >/dev/null || exit 1
truncate -s 16M cal.ext4; mkdir cal.d; head -c 300000 /dev/urandom > cal.d/imei-like.bin; mkfs.ext4 -q -F -d cal.d -O ^metadata_csum,^metadata_csum_seed,^orphan_file,^64bit cal.ext4
head -c 4194304 /dev/urandom > boot.raw
truncate -s 300M disk.img; printf 'start=2048,size=524288\nsize=32768\nsize=8192\n' | sfdisk -q --label gpt disk.img
dd if=old.img of=disk.img bs=1M seek=1 conv=notrunc,sparse status=none; dd if=cal.ext4 of=disk.img bs=512 seek=526336 conv=notrunc status=none; dd if=boot.raw of=disk.img bs=512 seek=559104 conv=notrunc status=none
CAL=$(sha256sum cal.d/imei-like.bin | cut -d' ' -f1); RAW=$(sha256sum boot.raw | cut -d' ' -f1)
# --- our system, VM network + test key ---
cp -a /b/fin new; install -m 600 key.pub new/etc/dropbear/authorized_keys; chmod 700 new/etc/dropbear
printf ". /lib/functions/uci-defaults.sh\nboard_config_update\nucidef_set_interfaces_lan_wan 'eth0' 'eth1'\nboard_config_flush\nexit 0\n" > new/etc/board.d/02_network
bash /exp/ram/make-tgz.sh $W/new sys.tgz | tr '\n' ' '; echo; SUM=$(sha256sum sys.tgz | cut -d' ' -f1)
start(){ qemu-system-aarch64 -machine virt,gic-version=3 -cpu cortex-a55 -smp 4 -m 1600 -nographic -kernel /exp/test-kernel/Image-4.19.190-TEST-ONLY \
 -append "init=/etc/preinit root=/dev/vda1 rootwait console=ttyAMA0 loglevel=7" -drive file=disk.img,format=raw,if=none,id=d,cache=writethrough -device virtio-blk-pci,drive=d \
 -netdev user,id=n0,restrict=on,net=192.168.1.0/24,host=192.168.1.2,dhcpstart=192.168.1.100,hostfwd=tcp:127.0.0.1:2201-192.168.1.1:22 -device virtio-net-pci,netdev=n0 \
 -netdev user,id=n1,restrict=on,net=10.0.3.0/24,dhcpstart=10.0.3.15,hostfwd=tcp:127.0.0.1:8002-10.0.3.15:80 -device virtio-net-pci,netdev=n1 >> serial.log 2>&1 </dev/null & QP=$!; }
S(){ timeout 60 ssh -q -i key -p 2201 -F /dev/null -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o ConnectTimeout=5 -o BatchMode=yes -o HostKeyAlgorithms=+ssh-rsa -o PubkeyAcceptedAlgorithms=+ssh-rsa root@127.0.0.1 "$1" 2>/dev/null; }
put(){ timeout 60 ssh -q -i key -p 2201 -F /dev/null -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o BatchMode=yes -o HostKeyAlgorithms=+ssh-rsa -o PubkeyAcceptedAlgorithms=+ssh-rsa root@127.0.0.1 "cat > $2" < "$1" 2>/dev/null; }
rel(){ S "sed -n \"s/^DISTRIB_RELEASE='\\(.*\\)'/\\1/p\" /etc/openwrt_release"; }
waitrel(){ for i in $(seq 1 ${2:-40}); do [ "$(rel)" = "$1" ] && return 0; kill -0 $QP 2>/dev/null || return 1; sleep 4; done; return 1; }
fail=0; ck(){ if [ "$2" = "$3" ]; then echo "PASS $1"; else echo "FAIL $1 (wanted '$2', got '$(echo "$3" | tr '\n' ' ' | head -c 160)')"; fail=1; fi; }
bye(){ tr -d '\r' < serial.log > s.txt; echo "##### log before the last restart (if any)"; n=$(grep -n "Booting Linux" s.txt | tail -1 | cut -d: -f1); [ "$(grep -c "Booting Linux" s.txt)" -gt 1 ] && head -n $((n-1)) s.txt | tail -40 | cut -c1-150; echo "##### serial log (end)"; tail -${1:-30} s.txt | cut -c1-150; kill -9 $QP 2>/dev/null; exit 1; }
start; waitrel 19.07.7 45 || { echo "OLD SYSTEM DID NOT START"; bye 45; }; sleep 8
echo "##### old system (your current firmware's own programs)"; B1=$(S 'cat /proc/sys/kernel/random/boot_id'); S 'echo keep > /etc/old-setting; sync'
ck "calibration-like partition mounted for writing" "rw" "$(S "awk '\$1==\"/dev/vda2\"{print substr(\$4,1,2)}' /proc/mounts")"
put sys.tgz /tmp/sys.tgz; put /exp/ram/ram-switch.sh /tmp/ram-switch.sh
echo "##### bad files must be refused"
ck "wrong checksum refused" "yes" "$(S "sh /tmp/ram-switch.sh /tmp/sys.tgz $(printf '0%.0s' $(seq 64)) 120" | grep -q 'STOPPED.*checksum' && echo yes)"
mkdir bad && tar -xzf sys.tgz -C bad && rm bad/sbin/upgraded && tar -C bad -czf bad.tgz . ; put bad.tgz /tmp/bad.tgz
ck "incomplete system refused" "yes" "$(S "sh /tmp/ram-switch.sh /tmp/bad.tgz $(sha256sum bad.tgz | cut -d' ' -f1) 120" | grep -q 'STOPPED: missing sbin/upgraded' && echo yes)"
S 'rm -f /tmp/bad.tgz; rmdir /tmp/ramsys /tmp/ramguard 2>/dev/null'
ck "still running normally after refusals" "$B1" "$(S 'cat /proc/sys/kernel/random/boot_id')"
echo "##### switch to our system in memory (restart timer: 150s)"; T0=$(date +%s)
S "sh /tmp/ram-switch.sh /tmp/sys.tgz $SUM 150 > /tmp/switch.log 2>&1 &"; sleep 12
waitrel 25.12.7 25 || { echo "OUR SYSTEM DID NOT START FROM MEMORY"; bye 60; }; echo "our system answered over SSH after $(( $(date +%s)-T0 ))s"; sleep 12
ck "same running kernel, no restart" "$B1" "$(S 'cat /proc/sys/kernel/random/boot_id')"
ck "runs from memory" "tmpfs" "$(S "awk '\$2==\"/\"{t=\$3} END{print t}' /proc/mounts")"
ck "nothing from storage is mounted" "0" "$(S "grep -cE '^/dev/(vd|mmc|loop)| (squashfs|ext4|overlay) ' /proc/mounts")"
ck "kernel helpers use our system, not the old one" "telstra-own-build" "$(S 'cut -d" " -f1 /proc/2/root/etc/telstra-build')"
ck "no old programs running" "0" "$(S 'n=0; for p in /proc/[0-9]*; do e=$(readlink $p/exe) || continue; [ -e "$e" ] || n=$((n+1)); done; echo $n')"
ck "core services running" "procd ubusd netifd rpcd uhttpd dnsmasq dropbear" "$(S 'r=""; for p in procd ubusd netifd rpcd uhttpd dnsmasq dropbear; do pidof $p >/dev/null && r="$r $p"; done; echo $r')"
ck "kernel has no old ext4 filesystem active" "0" "$(S 'ls /sys/fs/ext4 2>/dev/null | grep -vc "^features$"')"
ck "all storage locked read-only" "1 1 1 1" "$(S 'r=""; for d in vda vda1 vda2 vda3; do r="$r $(cat /sys/class/block/$d/ro)"; done; echo $r' | sed 's/^ //')"
ck "raw write to boot-like partition refused" "refused" "$(S 'dd if=/dev/zero of=/dev/vda3 bs=4096 count=1 conv=fsync 2>/dev/null && echo WRITTEN || echo refused')"
ck "raw write to the whole disk refused" "refused" "$(S 'dd if=/dev/zero of=/dev/vda bs=4096 seek=70000 count=1 conv=fsync 2>/dev/null && echo WRITTEN || echo refused')"
ck "calibration-like partition can't be mounted for writing" "not writable" "$(S 'mkdir -p /tmp/m; mount -t ext4 -o rw /dev/vda2 /tmp/m 2>/dev/null; echo x > /tmp/m/x 2>/dev/null && echo WRITTEN || echo "not writable"; umount /tmp/m 2>/dev/null')"
ck "firewall blocks by default (IPv4/IPv6)" "DROP DROP" "$(S "echo \$(iptables -S INPUT | sed -n '1s/.* //p') \$(ip6tables -S INPUT | sed -n '1s/.* //p')")"
ck "home network has the right address" "192.168.1.1" "$(S "ip -4 -o addr show br-lan | awk '{sub(/\\/.*/,\"\",\$4); print \$4}'")"
ck "control page closed on internet side" "000" "$(curl -s -o /dev/null --max-time 6 -w '%{http_code}' http://127.0.0.1:8002/)"
echo "     memory used: $(S "free | awk '/Mem:/{printf \"%d MB of %d MB\", \$3/1024, \$2/1024}'")"
echo "##### automatic restart"; waitrel 19.07.7 70 || { echo "ORIGINAL DID NOT COME BACK"; bye 40; }; echo "original system back $(( $(date +%s)-T0 ))s after the switch began"; sleep 6
B2=$(S 'cat /proc/sys/kernel/random/boot_id'); ck "it really restarted" "yes" "$([ -n "$B2" ] && [ "$B2" != "$B1" ] && echo yes)"
ck "original settings kept" "keep" "$(S 'cat /etc/old-setting')"; ck "calibration-like file unchanged" "$CAL" "$(S 'sha256sum /tmp/calib/imei-like.bin | cut -d" " -f1')"
ck "nothing of ours left behind" "0" "$(S 'find /overlay -name "*ramsys*" -o -name "telstra-build" -o -name "ram-switch*" | wc -l')"
echo "##### second switch, then sudden power cut"
put sys.tgz /tmp/sys.tgz; put /exp/ram/ram-switch.sh /tmp/ram-switch.sh; S "sh /tmp/ram-switch.sh /tmp/sys.tgz $SUM 600 > /dev/null 2>&1 &"; sleep 12
waitrel 25.12.7 25 || { echo "SECOND SWITCH FAILED"; bye 50; }; sleep 5; H1=$(sha256sum disk.img | cut -d' ' -f1); sleep 25; S 'dd if=/dev/zero of=/dev/vda2 bs=4096 count=8 2>/dev/null; sync'; kill -9 $QP; wait $QP 2>/dev/null
H2=$(sha256sum disk.img | cut -d' ' -f1); ck "whole disk byte-for-byte identical while our system ran" "$H1" "$H2"
ck "boot-like partition unchanged" "$RAW" "$(dd if=disk.img bs=512 skip=559104 count=8192 status=none | sha256sum | cut -d' ' -f1)"
dd if=disk.img of=c.ext4 bs=512 skip=526336 count=32768 status=none; e2fsck -fn c.ext4 > fsck.txt 2>&1; ck "calibration-like partition has no damage" "0" "$?"
start; waitrel 19.07.7 45; ck "original starts after the power cut" "19.07.7" "$(rel)"; ck "its settings are still there" "keep" "$(S 'cat /etc/old-setting')"
echo "kernel panics/oops: $(grep -cE 'Kernel panic|Oops|BUG:' serial.log)"; echo "##### switch messages"; tr -d '\r' < serial.log | grep -E 'ramsys:|ramguard' | sed -E 's/\[ *[0-9.]+\] //' | sort | uniq -c | head -14
cp serial.log /exp/out/vm-ram-serial.log; kill $QP 2>/dev/null; wait $QP 2>/dev/null
[ $fail = 0 ] && echo "MEMORY SWITCH TEST: ALL PASSED" || echo "MEMORY SWITCH TEST: SOME CHECKS FAILED"
[ $fail = 0 ]
