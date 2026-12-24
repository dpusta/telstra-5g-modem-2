#!/bin/bash
# VM only: start flash images with a kernel that has the router's start check (a missing /bin/modem_status = immediate restart)
set -u; mkdir -p /b/vmcheck; cd /b/vmcheck; K=/exp/test-kernel/Image-4.19.190-TEST-CHECK-ONLY; fail=0
ck(){ if [ "$2" = "$3" ]; then echo "PASS $1"; else echo "FAIL $1 (wanted '$2', got '$(echo "$3" | tr '\n' ' ' | head -c 200)')"; fail=1; fi; }
disk(){ rm -f d.img; truncate -s 300M d.img; printf 'start=2048,size=524288,name=rootfs_b\nsize=8192,name=other\n' | sfdisk -q --label gpt d.img; dd if=$1 of=d.img bs=1M seek=1 conv=notrunc,sparse status=none; dd if=/dev/urandom of=d.img bs=512 seek=526336 count=8192 conv=notrunc status=none; }
boot(){ : > m.log; qemu-system-aarch64 -machine virt,gic-version=3 -cpu cortex-a55 -smp 4 -m 1700 -nographic -kernel $K -append "init=/etc/preinit root=/dev/vda1 rootwait console=ttyAMA0 loglevel=7" -drive file=d.img,format=raw,if=none,id=d,cache=none -device virtio-blk-pci,drive=d -device i6300esb -action watchdog=reset \
 -netdev user,id=n0,restrict=on,net=192.168.1.0/24,host=192.168.1.2,dhcpstart=192.168.1.100,hostfwd=tcp:127.0.0.1:2701-192.168.1.1:22 -device virtio-net-pci,netdev=n0 -netdev user,id=n1,restrict=on -device virtio-net-pci,netdev=n1 >> m.log 2>&1 </dev/null & Q=$!; }
off(){ kill -9 $Q 2>/dev/null; wait $Q 2>/dev/null; }
E(){ timeout 20 ssh -q -F /dev/null -p 2701 -o PubkeyAuthentication=no -o PreferredAuthentications=none,password -o NumberOfPasswordPrompts=0 -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o ConnectTimeout=5 root@127.0.0.1 "$1" 2>/dev/null </dev/null; }
n(){ grep -ac "$1" m.log; }
echo "##### 1. image 3 (without the file)"; disk /exp/out/telstra-full3-hwnat-PRIVATE.img; boot; sleep 40; s=$(n 'Booting Linux'); v=$(n 'VMCHECK: /bin/modem_status is missing'); g=$(n 'bootguard:'); off
echo "   kernel starts in 40s: $s, missing-file restarts: $v, boot guard messages: $g"
ck "image 3 restarts in a loop because of the missing file" yes "$([ $s -ge 3 ] && [ $v -ge 3 ] && echo yes || echo no)"; ck "our boot guard and rescue NEVER run in that loop" 0 "$g"
echo "##### 2. image 4 (with the router's own file)"; disk /exp/out/telstra-full4-PRIVATE.img; o0=$(dd if=d.img bs=512 skip=526336 count=8192 status=none | sha256sum); boot; for i in $(seq 1 40); do [ "$(E 'awk "\$2==\"/\"{t=\$3} END{print t}" /proc/mounts')" = overlay ] && break; sleep 3; done
ck "image 4 starts from storage" "25.12.7 overlay ext4" "$(E 'echo $(sed -n "s/^DISTRIB_RELEASE=.\(.*\)./\1/p" /etc/openwrt_release) $(awk "\$2==\"/\"{t=\$3} END{print t}" /proc/mounts) $(awk "\$2==\"/overlay\"{print \$3}" /proc/mounts)')"
ck "the start check passed, once, without a restart" "1 1 0" "$(n 'Booting Linux') $(n 'VMCHECK: /bin/modem_status exists') $(n 'is missing')"; ck "the boot guard ran" yes "$([ $(n 'bootguard: starting the main system') = 1 ] && echo yes || echo no)"
ck "modem_status can't be run, and isn't running" "cannot-run none" "$(E 'echo $([ -x /bin/modem_status ] && echo can-run || echo cannot-run) $(pidof modem_status || echo none)')"
for i in $(seq 1 40); do [ "$(E '[ -e /tmp/bootguard.ok ] && echo ok')" = ok ] && break; sleep 5; done; ck "start marked as successful" ok "$(E '[ -e /tmp/bootguard.ok ] && echo ok')"
echo "##### 3. settings reset, then restart: does the file survive?"; E 'echo marker > /etc/vm-marker; sync; (sleep 1; firstboot -y >/dev/null 2>&1; sync; reboot -f) >/dev/null 2>&1 </dev/null &'; sleep 25; for i in $(seq 1 40); do [ "$(E 'awk "\$2==\"/\"{t=\$3} END{print t}" /proc/mounts')" = overlay ] && break; sleep 3; done
ck "after a settings reset: starts again, settings gone, file still there" "overlay no yes 0" "$(E 'echo $(awk "\$2==\"/\"{t=\$3} END{print t}" /proc/mounts) $([ -e /etc/vm-marker ] && echo yes || echo no) $([ -e /bin/modem_status ] && echo yes || echo no)') $(n 'is missing')"
echo "##### 4. the owner deletes the file by mistake, then restarts"; E 'rm -f /bin/modem_status; sync; ls /bin/modem_status 2>/dev/null || echo deleted'; E 'sync; (sleep 1; reboot -f) >/dev/null 2>&1 </dev/null &'; sleep 20; for i in $(seq 1 40); do [ "$(E 'echo up')" = up ] && break; sleep 3; done
ck "still starts (the check sees the read-only system, not the settings)" "up 0" "$(E 'echo up') $(n 'is missing')"; off
ck "the other partition was never changed" "$o0" "$(dd if=d.img bs=512 skip=526336 count=8192 status=none | sha256sum)"
echo "panics: $(grep -acE 'Kernel panic|Oops' m.log)"; [ $fail = 0 ] && echo "START CHECK TEST: ALL PASSED" || echo "START CHECK TEST: SOME CHECKS FAILED"
[ $fail = 0 ]
