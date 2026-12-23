#!/bin/bash
# VM only: firmware upgrade from our own system (sysupgrade + full/upgrade/platform.sh). usage: vmupgrade.sh a|b|c
#  a: image 4 (with the upgrade parts added to its settings area, as on the router) -> image 5, keep settings; then 5 -> 5
#  b: refusals (not an upgrade file, wrong checksum, image without /bin/modem_status): nothing written
#  c: power cuts: during the first (safe) phase -> the old system must start; right after the critical part -> the new one
set -u; W=/b/vmup; mkdir -p $W; cd $W; pkill -x qemu-system-aar 2>/dev/null; sleep 1; part=${1:-a}
KIMG=/exp/test-kernel/Image-4.19.190-TEST-CHECK-ONLY; I4=/exp/out/telstra-full4-PRIVATE.img; I5=/exp/out/telstra-full5-PRIVATE.img
fail=0; ck(){ if [ "$2" = "$3" ]; then echo "PASS $1"; else echo "FAIL $1 (wanted '$2', got '$(echo "$3" | tr '\n' ' ' | head -c 220)')"; fail=1; fi; }
[ -s up5.bin ] && [ up5.bin -nt $I5 ] || bash /exp/make-upgrade.sh $I5 up5.bin
X5=$(mktemp -d); unsquashfs -q -n -no-xattrs -d $X5/r $I5 >/dev/null
fresh(){ cp /b/vmram/disk.img d.img; sfdisk -q --part-label d.img 1 rootfs_b; sfdisk -q --part-label d.img 2 nvdata; sfdisk -q --part-label d.img 3 proinfo; dd if=${1:-$I4} of=d.img bs=1M seek=1 conv=notrunc status=none; }
boot(){ truncate -s 0 serial.log; qemu-system-aarch64 -machine virt,gic-version=3 -cpu cortex-a55 -smp 4 -m 1700 -nographic -kernel $KIMG -append "init=/etc/preinit root=/dev/vda1 rootwait console=ttyAMA0 loglevel=7" \
 -drive file=d.img,format=raw,if=none,id=d,cache=none -device virtio-blk-pci,drive=d -device i6300esb -action watchdog=reset \
 -netdev user,id=n0,restrict=on,net=192.168.1.0/24,host=192.168.1.2,dhcpstart=192.168.1.100,hostfwd=tcp:127.0.0.1:2401-192.168.1.1:22 -device virtio-net-pci,netdev=n0 -netdev user,id=n1,restrict=on -device virtio-net-pci,netdev=n1 >> serial.log 2>&1 </dev/null & Q=$!; }
off(){ kill -9 $Q 2>/dev/null; wait $Q 2>/dev/null; }
E(){ timeout ${ET:-30} ssh -q -F /dev/null -p 2401 -o PubkeyAuthentication=no -o PreferredAuthentications=none -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o ConnectTimeout=4 root@127.0.0.1 "$@" 2>/dev/null; }
up(){ for i in $(seq 1 ${1:-60}); do [ "$(E 'echo up' </dev/null)" = up ] && return 0; sleep 3; done; return 1; }
ver(){ E 'cat /etc/telstra-image 2>/dev/null || echo 4' </dev/null; }
sqsame(){ python3 -I - d.img $1 <<'PY'
import sys,struct
d=open(sys.argv[1],"rb"); d.seek(1<<20); a=d.read(96); u=struct.unpack_from("<Q",a,40)[0]; d.seek(1<<20); a=d.read(u)
b=open(sys.argv[2],"rb").read(u); print("same" if a==b else "different")
PY
}
bootstrap(){ # what will be done once on the router: the upgrade parts of image 5 into image 4's settings area
	for f in sbin/upgraded sbin/sysupgrade lib/upgrade/stage2 lib/upgrade/do_stage2 lib/upgrade/platform.sh; do E "cat > /$f.new && chmod $(stat -c %a $X5/r/$f) /$f.new && mv /$f.new /$f" < $X5/r/$f; done
	E 'rm -f /lib/upgrade/sysupgrade.backup-only; sync' </dev/null; }
send(){ timeout 120 ssh -q -F /dev/null -p 2401 -o PubkeyAuthentication=no -o PreferredAuthentications=none -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null root@127.0.0.1 "cat > /tmp/$2" < $1; }
waitlog(){ for i in $(seq 1 $((${2:-120}*10))); do grep -q "$1" serial.log && return 0; sleep 0.1; done; return 1; }

if [ $part = a ]; then
	echo "##### A1: image 4 -> image 5 with settings kept"; fresh; boot; up || { echo "image 4 did not start"; off; exit 1; }
	ck "image 4 is running" 4 "$(ver)"; bootstrap
	E "uci set system.@system[0].hostname=keeptest && uci commit system && uci set telstra_wifi.radio5.ssid=KEEP5 && uci commit telstra_wifi && echo keepme > /etc/keep-marker && echo /etc/keep-marker >> /etc/sysupgrade.conf && sync" </dev/null
	send up5.bin up5.bin; ck "test mode accepts the upgrade file" 0 "$(E 'sysupgrade --test /tmp/up5.bin >/tmp/t.log 2>&1; echo $?' </dev/null)"
	E 'grep -h "telstra-upgrade" /tmp/t.log' </dev/null | sed 's/^/   /'
	E 'setsid sysupgrade -v /tmp/up5.bin >/dev/null 2>&1 </dev/null &' </dev/null
	waitlog "WRITTEN AND VERIFIED" 300 && echo "   write finished" || echo "   no write result in the log"
	grep -aoE "telstra-upgrade: [^\r]*" serial.log | sed 's/^/   log: /'
	sleep 10; up 80 || { echo "nothing answers after the upgrade"; }
	ck "image 5 is running" 5 "$(ver)"
	ck "settings kept: hostname" keeptest "$(E 'uci get system.@system[0].hostname' </dev/null)"
	ck "settings kept: Wi-Fi name" KEEP5 "$(E 'uci get telstra_wifi.radio5.ssid' </dev/null)"
	ck "settings kept: listed file" keepme "$(E 'cat /etc/keep-marker' </dev/null)"
	sleep 20; ck "the settings backup was removed after the restore" absent "$(E '[ -e /sysupgrade.tgz ] && echo present || echo absent' </dev/null)"
	ck "runs from the partition with its settings area" "overlay ext4 rw" "$(E 'echo $(awk "\$2==\"/\"{t=\$3} END{print t}" /proc/mounts) $(awk "\$2==\"/overlay\"{print \$3, substr(\$4,1,2)}" /proc/mounts)' </dev/null)"
	ck "Cellular page backend is registered" telstra-cell "$(E 'ubus list telstra-cell' </dev/null)"
	ck "no restart loop: two starts in the log (before and after the upgrade)" 2 "$(grep -c 'Run /etc/preinit as init process' serial.log)"
	sleep 75; ck "start guard marked the start successful" 1 "$(E 'logread | grep -c "start marked as successful"' </dev/null)"
	echo "##### A2: image 5 -> image 5 (the new system upgrades itself)"
	send up5.bin up5.bin; E 'echo second > /etc/keep-marker; sync' </dev/null; truncate -s 0 serial.log; E 'setsid sysupgrade -v /tmp/up5.bin >/dev/null 2>&1 </dev/null &' </dev/null
	waitlog "WRITTEN AND VERIFIED" 300 && echo "   write finished"; sleep 10; up 80
	ck "still image 5 after upgrading itself" 5 "$(ver)"; ck "settings kept again" second "$(E 'cat /etc/keep-marker' </dev/null)"
	off; ck "the read-only system part is exactly image 5" same "$(sqsame $I5)"
elif [ $part = b ]; then
	echo "##### B: refusals on image 5"; fresh $I5; boot; up || { echo "image 5 did not start"; off; exit 1; }
	T=$(mktemp -d); echo junk > $T/manifest; tar -C $T -cf bad1.bin manifest
	tar -xf up5.bin -C $T manifest image.gz; sed -i 's/^sha256=./sha256=0/' $T/manifest; tar -C $T -cf bad2.bin manifest image.gz
	cp -a $X5/r $T/nk; rm $T/nk/bin/modem_status; bash /exp/make-full-image.sh $T/nk $T/nk.img >/dev/null; bash /exp/make-upgrade.sh $T/nk.img bad3.bin >/dev/null
	h0=$(E 'dd if=/dev/vda1 bs=1M count=8 2>/dev/null | sha256sum' </dev/null)
	for b in bad1 bad2 bad3; do send $b.bin $b.bin; r=$(E "sysupgrade --test /tmp/$b.bin >/tmp/$b.log 2>&1; echo \$?" </dev/null); ck "$b refused in test mode" 1 "$r"; E "grep -h telstra-upgrade /tmp/$b.log | tail -1" </dev/null | sed 's/^/   /'
		r=$(E "sysupgrade -v /tmp/$b.bin >/tmp/$b.2.log 2>&1; echo \$?" </dev/null); ck "$b refused by a real upgrade" 1 "$r"; done
	ck "nothing was written" "$h0" "$(E 'dd if=/dev/vda1 bs=1M count=8 2>/dev/null | sha256sum' </dev/null)"; ck "the system is still running normally" 5 "$(ver)"; off; rm -rf $T
elif [ $part = c ]; then
	echo "##### C1: power cut during the first (safe) phase"; fresh; boot; up || exit 1; bootstrap; send up5.bin up5.bin
	E 'setsid sysupgrade -v /tmp/up5.bin >/dev/null 2>&1 </dev/null &' </dev/null; waitlog "writing the part after" 300 && sleep 0.4; grep -q "CRITICAL PART STARTS" serial.log && echo "   NOTE: the cut came too late (critical part already started)"; off
	boot; up 80; ck "the old system starts after a cut in the safe phase" 4 "$(ver)"; ck "the old system's read-only part is intact" same "$(off; sqsame $I4)"
	echo "##### C2: power cut right after the critical part"; fresh; boot; up || exit 1; bootstrap; send up5.bin up5.bin
	E 'setsid sysupgrade -v /tmp/up5.bin >/dev/null 2>&1 </dev/null &' </dev/null; waitlog "CRITICAL PART ENDS" 300; off
	boot; up 80; ck "the new system starts after a cut right after the critical part" 5 "$(ver)"
	ck "it runs with its settings area" "overlay ext4 rw" "$(E 'echo $(awk "\$2==\"/\"{t=\$3} END{print t}" /proc/mounts) $(awk "\$2==\"/overlay\"{print \$3, substr(\$4,1,2)}" /proc/mounts)' </dev/null)"; off
fi
rm -rf $X5; echo "panics: $(grep -cE 'Kernel panic|Oops' serial.log)"; [ $fail = 0 ] && echo "UPGRADE TEST $part: ALL PASSED" || echo "UPGRADE TEST $part: SOME CHECKS FAILED"
[ $fail = 0 ]
