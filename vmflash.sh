#!/bin/bash
# VM only: the flash tool, run inside the memory system, against a copy of the original system. usage: vmflash.sh a|b|c (a: refusals and a real write, b: errors that can be recovered, c: the worst case)
set -u; W=/b/vmflash; mkdir -p $W; cd $W; pkill -x qemu-system-aar 2>/dev/null; sleep 1; part=${1:-a}
[ -f key ] || ssh-keygen -q -t ed25519 -N "" -C ramtest -f key; OK=/b/vmram/key
fail=0; ck(){ if [ "$2" = "$3" ]; then echo "PASS $1"; else echo "FAIL $1 (wanted '$2', got '$(echo "$3" | tr '\n' ' ' | head -c 220)')"; fail=1; fi; }
# the new system to flash (VM network and key), and the memory system that carries the flash tool
if [ ! -s new.img ] || [ "${REBUILD:-}" = 1 ]; then
 T=$(mktemp -d); bash /exp/build-full-base.sh $T/r >/dev/null; install -m 600 key.pub $T/r/etc/dropbear/authorized_keys; chmod 700 $T/r/etc/dropbear; echo 10 > $T/r/etc/bootguard.wait
 printf ". /lib/functions/uci-defaults.sh\nboard_config_update\nucidef_set_interface_lan 'eth0 eth1'\nboard_config_flush\nexit 0\n" > $T/r/etc/board.d/02_network; bash /exp/make-full-image.sh $T/r new.img; gzip -9c new.img > new.img.gz; fi
T=$(mktemp -d); cp -a /b/fin $T/r; printf ". /lib/functions/uci-defaults.sh\nboard_config_update\nucidef_set_interface_lan 'eth0 eth1'\nboard_config_flush\nexit 0\n" > $T/r/etc/board.d/02_network
install -m 755 /exp/flash/telstra-flash $T/r/usr/sbin/telstra-flash; install -m 644 /exp/full/files/lib/bootguard.sh $T/r/lib/bootguard.sh; bash /exp/ram/make-tgz.sh $T/r sys.tgz >/dev/null
NS=$(sha256sum new.img | cut -d' ' -f1); SS=$(sha256sum sys.tgz | cut -d' ' -f1)
# disk: rootfs_b (original system), boot_a-like (random), proinfo-like (random)
fresh(){ cp /b/vmram/disk.img d.img; sfdisk -q --part-label d.img 1 rootfs_b; sfdisk -q --part-label d.img 2 nvdata; sfdisk -q --part-label d.img 3 proinfo; }
O="-q -F /dev/null -p 2401 -o IdentitiesOnly=yes -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o ConnectTimeout=5 -o BatchMode=yes -o HostKeyAlgorithms=+ssh-rsa -o PubkeyAcceptedAlgorithms=+ssh-rsa"
X(){ timeout 60 ssh $O -i $OK root@127.0.0.1 "$1" 2>/dev/null </dev/null; }; N(){ timeout ${NT:-60} ssh $O -i key root@127.0.0.1 "$@" 2>/dev/null </dev/null; }
boot(){ qemu-system-aarch64 -machine virt,gic-version=3 -cpu cortex-a55 -smp 4 -m ${MEM:-1700} -nographic -kernel /exp/test-kernel/Image-4.19.190-TEST-ONLY -append "init=/etc/preinit root=/dev/vda1 rootwait console=ttyAMA0 loglevel=7" \
 -drive file=${1:-d.img},format=raw,if=none,id=d,cache=${CACHE:-none} -device virtio-blk-pci,drive=d -device i6300esb -action watchdog=reset \
 -netdev user,id=n0,restrict=on,net=192.168.1.0/24,host=192.168.1.2,dhcpstart=192.168.1.100,hostfwd=tcp:127.0.0.1:2401-192.168.1.1:22 -device virtio-net-pci,netdev=n0 -netdev user,id=n1,restrict=on -device virtio-net-pci,netdev=n1 >> serial.log 2>&1 </dev/null & Q=$!; }
off(){ kill -9 $Q 2>/dev/null; wait $Q 2>/dev/null; }
rel(){ { X 'sed -n "s/^DISTRIB_RELEASE=.\(.*\)./\1/p" /etc/openwrt_release' || true; } | head -1; }; nrel(){ N 'sed -n "s/^DISTRIB_RELEASE=.\(.*\)./\1/p" /etc/openwrt_release'; }
toram(){ for i in $(seq 1 30); do [ "$(rel)" = 19.07.7 ] && break; sleep 2; done; sleep 6; for f in sys.tgz:/tmp/s.tgz /exp/ram/ram-switch.sh:/tmp/s.sh key.pub:/tmp/ramtest.pub; do timeout 90 ssh $O -i $OK root@127.0.0.1 "cat > ${f#*:}" < ${f%%:*}; done
 X "sh /tmp/s.sh /tmp/s.tgz $SS ${TS:-900} >/dev/null 2>&1 &"; sleep 12; for i in $(seq 1 25); do [ "$(nrel)" = 25.12.7 ] && break; sleep 3; done; [ "$(nrel)" = 25.12.7 ] || { echo "memory system did not start"; return 1; }
 timeout 120 ssh $O -i key root@127.0.0.1 'cat > /tmp/new.gz' < ${1:-new.img.gz}; }
fl(){ N "mv /tmp/flash/log /tmp/flash/log.prev; setsid telstra-flash $1 /tmp/new.gz $2 >/dev/null 2>&1 </dev/null &"; for i in $(seq 1 100); do N 'tail -n 1 /tmp/flash/log' | grep -q 'RESULT:' && break; sleep 2; done; N 'tail -n 1 /tmp/flash/log' | sed 's/^[0-9.]* //'; }
others(){ python3 -I - $1 <<'PY'
import sys,hashlib
f=open(sys.argv[1],"rb"); h=hashlib.sha256(); h.update(f.read(1<<20)); f.seek((1<<20)+268435456); h.update(f.read()); print(h.hexdigest())
PY
}
p1(){ python3 -I -c 'import sys,hashlib;f=open(sys.argv[1],"rb");f.seek(1<<20);print(hashlib.sha256(f.read(268435456)).hexdigest())' $1; }
truncate -s 0 serial.log
if [ $part = a ]; then
echo "##### A. refusals (nothing may be written)"; fresh; boot; toram || exit 1; h0=$(p1 d.img)
ck "check mode with the right image" "RESULT: CHECK OK, nothing was written" "$(fl check $NS)"
ck "wrong checksum" "RESULT: REFUSED, nothing was written: the image checksum is wrong" "$(fl write $(printf '0%.0s' $(seq 64)))"
N 'cp /tmp/new.gz /tmp/ok.gz; head -c 3000000 /tmp/ok.gz > /tmp/new.gz'; ck "cut-off image" "RESULT: REFUSED, nothing was written: the image is not exactly 256 MiB" "$(fl write $NS)"; N 'cp /tmp/ok.gz /tmp/new.gz'
N 'blockdev --setrw /dev/vda3'; ck "another partition unlocked" "RESULT: REFUSED, nothing was written: 1 storage devices are not locked" "$(fl write $NS)"; N 'blockdev --setro /dev/vda3'
N 'mkdir -p /tmp/mm; mount -t ext4 -o ro /dev/vda2 /tmp/mm'; ck "a filesystem is mounted" "RESULT: REFUSED, nothing was written: an ext4 filesystem is active" "$(fl write $NS)"; N 'umount /tmp/mm'
ck "the partition was not touched by any of these" "$h0" "$(p1 d.img)"
N "setsid sh -c 'exec 8>/proc/sysrq-trigger; sleep 300' >/dev/null 2>&1 </dev/null & echo \$! > /tmp/holder"; ck "a restart timer that does not stop" "RESULT: REFUSED, nothing was written: the restart timer could not be stopped" "$(fl write $NS)"
ck "still not touched" "$h0" "$(p1 d.img)"; N 'for p in /proc/[0-9]*; do ls -l $p/fd 2>/dev/null | grep -q "sysrq-trigger$" && kill ${p#/proc/}; done'; sleep 2
N 'setsid sh -c "exec 9>/tmp/flash/lock; flock 9; sleep 8" >/dev/null 2>&1 </dev/null &'; sleep 2; ck "a second copy cannot run" 4 "$(N "telstra-flash write /tmp/new.gz $NS; echo \$?")"; ck "and it changed nothing" "$h0" "$(p1 d.img)"; sleep 10
echo "##### B. the real thing"; o0=$(others d.img); r=$(fl write $NS); ck "written and verified" "RESULT: WRITTEN AND VERIFIED. The new system will start at the next restart" "$r"; N 'cat /tmp/flash/log' | sed -E 's/copy in memory [0-9a-f]+/copy in memory .../' | sed 's/^/   /'
ck "the partition is exactly the new image" "$NS" "$(p1 d.img)"; ck "nothing else on the disk changed" "$o0" "$(others d.img)"; ck "target locked again" 1 "$(N 'cat /sys/class/block/vda1/ro')"
off; boot; for i in $(seq 1 40); do [ "$(nrel)" = 25.12.7 ] && break; sleep 2; done; ck "the NEW system starts by itself from storage" "25.12.7 overlay ext4" "$(nrel) $(N 'echo $(awk "\$2==\"/\"{t=\$3} END{print t}" /proc/mounts) $(awk "\$2==\"/overlay\"{print \$3}" /proc/mounts)')"; off
fi
rule(){ printf '[inject-error]\nevent = "none"\niotype = "write"\nerrno = "5"\nsector = "%s"\nonce = "%s"\n' $((2048+190000)) $1 > bd.conf; }   # about 93 MiB into rootfs_b, inside the original system; only WRITES fail
lg(){ N "grep -c '$1' /tmp/flash/log"; }
if [ $part = b ]; then
echo "##### C. one write error: the second attempt must work"
fresh; rule on; boot blkdebug:bd.conf:d.img; toram || exit 1; h0=$(p1 d.img)
ck "second attempt written and verified" "RESULT: WRITTEN AND VERIFIED. The new system will start at the next restart" "$(fl write $NS)"
ck "the error really happened (failed attempts, restores)" "1 0" "$(lg 'did not verify') $(lg 'putting the original back')"; N 'cat /tmp/flash/log' | grep -E 'timer|attempt|error|CRIT' | sed 's/^/   /'
off; ck "the partition is exactly the new image" "$NS" "$(p1 d.img)"
echo "##### D. new data always arrives damaged: the original must be put back"
python3 -I - <<'PY2'
s=open("/exp/flash/telstra-flash").read()
hook="""dd() {
	case "$*" in *"of=$D/t "*"seek=0 "*) if ! grep -q 'putting the original back' $LOG; then
		command dd "$@"; r=$?; printf X | command dd of=$D/t bs=1 seek=5000000 conv=notrunc,fsync 2>/dev/null; echo hit >> $W/hook; return $r; fi;; esac
	command dd "$@"
}
"""
a="# --- 5. write"; assert s.count(a)==1
open("/b/vmflash/flash-damage-VM-ONLY","w").write(s.replace(a,hook+a))
PY2
sh -n flash-damage-VM-ONLY || exit 1
fresh; boot; toram || exit 1; h0=$(p1 d.img); timeout 60 ssh $O -i key root@127.0.0.1 'cat > /usr/sbin/telstra-flash' < flash-damage-VM-ONLY
ck "original put back and verified" "RESULT: FAILED, but the ORIGINAL is back and verified" "$(fl write $NS)"
ck "the damage really happened (times, failed attempts, restores)" "2 2 1" "$(N 'grep -c hit /tmp/flash/hook') $(lg 'did not verify') $(lg 'putting the original back')"
ck "the partition is byte-for-byte the original" "$h0" "$(p1 d.img)"; ck "target locked again" 1 "$(N 'cat /sys/class/block/vda1/ro')"
off; boot; for i in $(seq 1 40); do [ "$(rel)" = 19.07.7 ] && break; sleep 2; done; ck "the original system starts again" 19.07.7 "$(rel)"; off
fi
if [ $part = c ]; then
echo "##### E. worst case: every write to one spot fails, so nothing can be put back. It must stay on and keep the copy"
fresh; rule off; TS=150; boot blkdebug:bd.conf:d.img; toram || exit 1; t0=$(date +%s); h0=$(p1 d.img); id=$(N 'cat /proc/sys/kernel/random/boot_id')
ck "says clearly not to restart" "RESULT: FAILED AND THE ORIGINAL COULD NOT BE RESTORED. DO NOT RESTART OR UNPLUG THE ROUTER" "$(fl write $NS)"
ck "both attempts and all three restores failed" "2 3" "$(lg 'did not verify') $(lg 'putting the original back')"
ck "the copy in memory is the exact original" "$h0" "$(N 'sha256sum < /tmp/flash/keep/old' | cut -d' ' -f1)"
ck "target locked again" 1 "$(N 'cat /sys/class/block/vda1/ro')"
ck "a second run refuses" "RESULT: REFUSED, nothing was written: an earlier write did not finish; the copy in memory is kept" "$(fl write $NS)"
ck "the copy is still there afterwards" "$h0" "$(N 'sha256sum < /tmp/flash/keep/old' | cut -d' ' -f1)"
while [ $(( $(date +%s)-t0 )) -lt 200 ]; do sleep 5; done
ck "no restart, 50s after the 150s timer would have ended" "$id" "$(N 'cat /proc/sys/kernel/random/boot_id')"; ck "kernel starts in the log" 1 "$(grep -ac 'Booting Linux' serial.log)"; off
fi
echo "panics: $(grep -cE 'Kernel panic|Oops' serial.log)"; [ $fail = 0 ] && echo "FLASH TEST $part: ALL PASSED" || echo "FLASH TEST $part: SOME CHECKS FAILED"
[ $fail = 0 ]
