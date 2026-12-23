#!/bin/bash
# VM-only: the modem-data copy step, with FAKE data on a second disk that has the router's partition names and raw sizes
set -u; cd /b/vmram || exit 1; mkdir -p md && cd md || exit 1
MODEM=1 bash /exp/ram/build-wired.sh | tail -1 >/dev/null; IMG=/exp/out/ram-modem.tgz; S=$(sha256sum $IMG | cut -d' ' -f1)
O="-q -F /dev/null -p 2201 -o IdentitiesOnly=yes -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o ConnectTimeout=5 -o BatchMode=yes -o HostKeyAlgorithms=+ssh-rsa -o PubkeyAcceptedAlgorithms=+ssh-rsa"
[ -f yk ] || ssh-keygen -q -t ed25519 -N "" -C ramtest -f yk
X(){ timeout 60 ssh $O -i ../key root@127.0.0.1 "$1" 2>/dev/null </dev/null; }; N(){ timeout 30 ssh $O -i yk root@127.0.0.1 "$@" 2>/dev/null </dev/null; }
fail=0; ck(){ if [ "$2" = "$3" ]; then echo "PASS $1"; else echo "FAIL $1 (wanted '$2', got '$(echo "$3" | tr '\n' ' ' | head -c 170)')"; fail=1; fi; }
mkdisk(){ # $1 = proinfo size in sectors, $2 = "nocal" to leave out calibration
 truncate -s 0 v.img; truncate -s 160M v.img
 printf 'start=2048,size=65536,name=nvram\nsize=1024,name=para\nsize=%s,name=proinfo\nstart=90112,size=65536,name=nvdata\nsize=16384,name=nvcfg\nsize=16384,name=protect1\nsize=16384,name=protect2\nsize=16384,name=mcf1_b\nsize=16384,name=mcf2_b\nsize=16384,name=fibonv\n' "$1" | sfdisk -q --label gpt v.img || return 1
 head -c 33554432 /dev/urandom | dd of=v.img bs=512 seek=2048 conv=notrunc status=none
 i=0; for n in nvdata nvcfg protect1 protect2 mcf1_b mcf2_b fibonv; do
  t=$(mktemp -d); mkdir -p "$t/md/NVRAM/NVD_IMEI" "$t/md/NVRAM/CALIBRAT" "$t/empty dir"; head -c $((2000+i*777)) /dev/urandom > "$t/file$i"; chmod 640 "$t/file$i"; chown 1000:1001 "$t/file$i"; ln -s file$i "$t/link"; : > "$t/zero"
  if [ "$2" != nocal ]; then for k in 1 2 3; do head -c 3000 /dev/urandom > "$t/md/NVRAM/CALIBRAT/C$k"; done; fi; head -c 500 /dev/urandom > "$t/md/NVRAM/NVD_IMEI/F1"
  sz=8; [ $n = nvdata ] && sz=32; truncate -s 0 p.ext4; truncate -s ${sz}M p.ext4; mkfs.ext4 -q -F -d "$t" -O ^metadata_csum,^metadata_csum_seed,^orphan_file,^64bit p.ext4
  st=$(sfdisk -d v.img | grep "name=\"$n\"" | sed -E 's/.*start= *([0-9]+).*/\1/'); dd if=p.ext4 of=v.img bs=512 seek=$st conv=notrunc status=none; i=$((i+1)); done; }
start(){ cp ../disk.img d.img; qemu-system-aarch64 -machine virt,gic-version=3 -cpu cortex-a55 -smp 4 -m 1600 -nographic -kernel /exp/test-kernel/Image-4.19.190-TEST-ONLY -append "init=/etc/preinit root=/dev/vda1 rootwait console=ttyAMA0 loglevel=7" \
 -drive file=d.img,format=raw,if=none,id=d,cache=writethrough -device virtio-blk-pci,drive=d -drive file=v.img,format=raw,if=none,id=v,cache=writethrough -device virtio-blk-pci,drive=v -device i6300esb -action watchdog=reset \
 -netdev user,id=n0,restrict=on,net=192.168.1.0/24,host=192.168.1.2,dns=192.168.1.3,dhcpstart=192.168.1.100,hostfwd=tcp:127.0.0.1:2201-192.168.1.1:22 -device virtio-net-pci,netdev=n0 > m.log 2>&1 </dev/null & Q=$!
 for i in $(seq 1 30); do [ "$(X 'echo up')" = up ] && break; sleep 3; done; sleep 6
 D=$(X 'for u in /sys/class/block/*/uevent; do grep -qx PARTNAME=nvdata $u && { n=${u%/uevent}; n=${n##*/}; echo ${n%[0-9]*}; }; done'); DD=$D
 X "for p in 4:nvdata 5:nvcfg 6:protect_f 7:protect_s 8:mdota 9:mdota2 10:fibonv; do mkdir -p /mnt/vendor/\${p#*:}; mount -t ext4 /dev/${D}\${p%%:*} /mnt/vendor/\${p#*:}; done"
 echo "fake modem disk: /dev/$D, folders attached: $(X 'grep -c " /mnt/vendor/" /proc/mounts')"
 for f in $IMG:/tmp/s.tgz /exp/ram/ram-switch.sh:/tmp/s.sh yk.pub:/tmp/ramtest.pub; do timeout 90 ssh $O -i ../key root@127.0.0.1 "cat > ${f#*:}" < ${f%%:*}; done; }
go(){ X "sh /tmp/s.sh /tmp/s.tgz $S 240 > /tmp/sw.log 2>&1 &"; sleep 14; for i in $(seq 1 25); do [ "$(N 'echo new')" = new ] && return 0; sleep 3; done; echo "switch script said: $(X "cat /tmp/sw.log; ls -la /tmp/ramsys /tmp/ramguard 2>&1 | head -8; grep -c ramsys /proc/mounts; grep /mnt/vendor/ /proc/mounts | cut -d\" \" -f1-3" | tr "\n" "|" | head -c 900)"; echo "new system did not answer; $(tr -d '\r' < m.log | grep -E 'ramsys:' | tail -4)"; return 1; }
stopvm(){ kill $Q; wait $Q 2>/dev/null; }
pkill -x qemu-system-aar 2>/dev/null; sleep 1
[ "${1:-all}" = A ] && ONLYA=1 || ONLYA=""
echo "##### A. normal"; mkdisk 6144 cal && start
W=$(X 'cd /mnt/vendor && find . -type f -exec sha256sum {} + | sort -k2 | sha256sum | cut -c1-64'); W2=$(X 'cd /mnt/vendor && find . -exec ls -ldn {} + | awk "{s=\$5; if (\$1 ~ /^d/) s=0; print \$1,\$3,\$4,s,\$9,\$10,\$11,\$12}" | sort | sha256sum | cut -c1-64')
for b in "folder not attached:umount /mnt/vendor/mdota:mount -t ext4 /dev/${DD}8 /mnt/vendor/mdota:modem folder mdota is not available" "changed modem program:cp /rom/usr/bin/ccci_mdinit /tmp/q; echo x >> /tmp/q; mount -o bind /tmp/q /rom/usr/bin/ccci_mdinit:umount /rom/usr/bin/ccci_mdinit:ccci_mdinit is missing or not the expected one"; do
 IFS=: read -r nm br fx ms <<< "$b"; X "$br"; r=$(X "sh /tmp/s.sh /tmp/s.tgz $S 120 check-only"); echo "$r" | grep -q "STOPPED: .*$ms" && echo "PASS refused before switching: $nm" || { echo "FAIL $nm -> [$r]"; fail=1; }; ck "nothing left attached after: $nm" 0 "$(X "grep -c \" /tmp/ramsys \" /proc/mounts")"; X "$fx; rmdir /tmp/ramsys /tmp/ramguard"; ck "folders gone after: $nm" 0 "$(X "ls -d /tmp/ramsys /tmp/ramguard 2>/dev/null | wc -l")"; done
if go; then
 ck "copies marked complete" yes "$(N '[ -e /ram/modem/OK ] && echo yes')"
 ck "every file's contents match" "$W" "$(N 'cd /mnt/vendor && find . -type f -exec sha256sum {} + | sort -k2 | sha256sum | cut -c1-64')"
 ck "names, rights, owners, links and sizes match" "$W2" "$(N 'cd /mnt/vendor && find . -exec ls -ldn {} + | awk "{s=\$5; if (\$1 ~ /^d/) s=0; print \$1,\$3,\$4,s,\$9,\$10,\$11,\$12}" | sort | sha256sum | cut -c1-64')"
 for p in nvram:1 para:2 proinfo:3; do st=$(sfdisk -d v.img | grep "name=\"${p%%:*}\"" | sed -E 's/.*start= *([0-9]+), size= *([0-9]+).*/\1 \2/'); set -- $st; ck "raw copy of ${p%%:*} matches" "$(dd if=v.img bs=512 skip=$1 count=$2 status=none | sha256sum | cut -d' ' -f1)" "$(N "sha256sum /ram/modem/block/${p%%:*} | cut -d' ' -f1")"; done
 ck "copies are ordinary files in memory" "tmpfs 3" "$(N 'echo $(awk "\$2==\"/\"{t=\$3} END{print t}" /proc/mounts) $(find /ram/modem/block -type f | wc -l)')"
 ck "nothing from storage is attached" 0 "$(N 'grep -cE "^/dev/(vd|loop)| (ext4|squashfs|overlay) " /proc/mounts')"
 ck "no ext4 filesystem is active" features "$(N 'ls /sys/fs/ext4')"; ck "every disk is locked (number NOT locked)" 0 "$(N 'n=0; for d in /sys/class/block/vd*; do [ "$(cat $d/ro)" = 1 ] || n=$((n+1)); done; echo $n')"
 ck "15 checked modem files, private to the modem programs" "15 0" "$(N 'echo $(ls /opt/telstra/bin /opt/telstra/lib | grep -cE "^(cc|mi|mt|nv|lib)") $(grep -lE "/opt/telstra" /proc/[0-9]*/maps 2>/dev/null | wc -l)')"
 ck "our own programs still work" ok "$(N 'ubus list >/dev/null && uci show network >/dev/null && echo ok')"
 h1=$(sha256sum v.img | cut -d' ' -f1); N 'echo changed >> /mnt/vendor/nvdata/md/NVRAM/CALIBRAT/C1; dd if=/dev/zero of=/ram/modem/block/proinfo bs=512 count=4 conv=notrunc 2>/dev/null; sync'; sleep 3
 ck "changing the copies never reaches the originals" "$h1" "$(sha256sum v.img | cut -d' ' -f1)"
 echo "time used by the copy step: $(tr -d '\r' < m.log | grep -E 'ramsys: (disconnecting|storage locked)' | sed -E 's/^\[ *([0-9.]+)\].*/\1/' | tr '\n' ' ')"
else fail=1; fi; stopvm
[ -n "$ONLYA" ] && { [ $fail = 0 ] && echo "PART A: ALL PASSED" || echo "PART A: SOME CHECKS FAILED"; exit $fail; }
for c in "B. wrong proinfo size:4096:cal:partition proinfo not found or has the wrong size" "C. no calibration files:6144:nocal:CALIBRAT is empty"; do
 IFS=: read -r nm sz cal ms <<< "$c"; echo "##### $nm"; mkdisk $sz $cal && start
 if go; then ck "system still starts, but the modem stays off" "no" "$(N '[ -e /ram/modem/OK ] && echo yes || echo no')"; ck "the reason is recorded" 1 "$(N dmesg | grep -c "modem copy problem: .*$ms")"; else fail=1; fi; stopvm; done
echo "panics: $(grep -cE 'Kernel panic|Oops|BUG:' m.log)"; [ $fail = 0 ] && echo "MODEM COPY TEST: ALL PASSED" || echo "MODEM COPY TEST: SOME CHECKS FAILED"
[ $fail = 0 ]
