#!/bin/bash
# VM only: flash-run (the launcher) and the same-contents test write
set -u; IMG=/exp/out/telstra-full3-hwnat-PRIVATE.img; n=$(grep -n '^truncate -s 0 serial.log' /exp/vmflash.sh | head -1 | cut -d: -f1)
head -n $((n-1)) /exp/vmflash.sh > /tmp/vmflash-lib2.sh; set -- a; . /tmp/vmflash-lib2.sh; truncate -s 0 serial.log
NS=$(sha256sum "$IMG" | cut -d' ' -f1); gzip -9nc "$IMG" > real.img.gz
E(){ timeout 20 ssh -q -F /dev/null -p 2401 -o PubkeyAuthentication=no -o PreferredAuthentications=none,password -o NumberOfPasswordPrompts=0 -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o ConnectTimeout=5 root@127.0.0.1 "$1" 2>/dev/null </dev/null; }
launch(){ timeout 60 ssh $O -i key root@127.0.0.1 'cat > /usr/sbin/flash-run && chmod 755 /usr/sbin/flash-run' < /exp/flash/flash-run; N "setsid /usr/sbin/flash-run $NS >/dev/null 2>&1 </dev/null &"; for i in $(seq 1 100); do [ -n "$(N 'cat /tmp/flash-rc')" ] && break; sleep 1; done; }
bad(){ printf '[inject-error]\nevent = "none"\niotype = "write"\nerrno = "5"\nsector = "%s"\nonce = "off"\n' $1 > bd.conf; }
starts(){ grep -ac 'Booting Linux' serial.log; }
echo "##### 1. the storage refuses the test write (last MiB)"; fresh; bad $((2048+255*2048+100)); boot blkdebug:bd.conf:d.img; toram real.img.gz || exit 1; h0=$(p1 d.img); launch
ck "flasher result code" 2 "$(N 'cat /tmp/flash-rc')"; N 'tail -n 3 /tmp/flash/log' | sed 's/^/   /' | cut -c1-170
ck "refused, and says that nothing was changed" 1 "$(N 'grep -c "RESULT: REFUSED, nothing was changed: the test write did not work" /tmp/flash/log')"; ck "the partition is unchanged" "$h0" "$(p1 d.img)"; ck "the marker is gone, the target is locked" "no 1" "$(N 'echo $([ -e /tmp/flash/writing ] && echo yes || echo no) $(cat /sys/class/block/vda1/ro)')"
sleep 62; for i in $(seq 1 40); do [ "$(rel)" = 19.07.7 ] && break; sleep 2; done; ck "it restarted by itself into the original system" "19.07.7 2" "$(rel) $(starts)"; off
echo "##### 2. the real image: flash-run writes it and restarts"; truncate -s 0 serial.log; fresh; boot; toram real.img.gz || exit 1; r0=$(others d.img); launch
ck "flasher result code" 0 "$(N 'cat /tmp/flash-rc')"; ck "the test write was done first" 1 "$(N 'grep -c "the test write (same contents) worked" /tmp/flash/log')"; ck "the partition is exactly the new image" "$NS" "$(p1 d.img)"; ck "nothing else changed" "$r0" "$(others d.img)"
sleep 62; for i in $(seq 1 40); do [ "$(E 'awk "\$2==\"/\"{t=\$3} END{print t}" /proc/mounts')" = overlay ] && break; sleep 2; done
ck "it restarted by itself into the flashed system, from storage" "25.12.7 overlay ext4 2" "$(E 'echo $(sed -n "s/^DISTRIB_RELEASE=.\(.*\)./\1/p" /etc/openwrt_release) $(awk "\$2==\"/\"{t=\$3} END{print t}" /proc/mounts) $(awk "\$2==\"/overlay\"{print \$3}" /proc/mounts)') $(starts)"; off
echo "##### 3. worst case: nothing can be written back. It must never restart"; truncate -s 0 serial.log; fresh; bad $((2048+190000)); TS=150; boot blkdebug:bd.conf:d.img; toram real.img.gz || exit 1; h0=$(p1 d.img); id=$(N 'cat /proc/sys/kernel/random/boot_id'); launch
ck "flasher result code" 3 "$(N 'cat /tmp/flash-rc')"; sleep 130; ck "no restart more than 2 minutes later (also past the 150s timer); the copy and the marker are still there" "$id 1 $h0 yes" "$(N 'cat /proc/sys/kernel/random/boot_id') $(starts) $(N 'sha256sum < /tmp/flash/keep/old' | cut -d' ' -f1) $(N '[ -e /tmp/flash/writing ] && echo yes')"
N 'rm -f /tmp/flash-rc'; launch; ck "a second launch refuses (2) and does not restart either" "2" "$(N 'cat /tmp/flash-rc')"; sleep 75; ck "still the same session, still the copy" "$id 1 $h0" "$(N 'cat /proc/sys/kernel/random/boot_id') $(starts) $(N 'sha256sum < /tmp/flash/keep/old' | cut -d' ' -f1)"; off
[ $fail = 0 ] && echo "LAUNCHER TEST: ALL PASSED" || echo "LAUNCHER TEST: SOME CHECKS FAILED"
[ $fail = 0 ]
