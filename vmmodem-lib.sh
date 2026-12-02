# shared by the modem VM tests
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
  if [ $n = nvcfg ]; then for q in 2g 5g; do { printf "\025\171"; head -c 131070 /dev/urandom; } > "$t/e2p-$q"; done; echo 02:11:22:33:44:24 > "$t/wifi_24g_mac"; echo 02:11:22:33:44:55 > "$t/wifi_5g_mac"; echo 02:11:22:33:44:01 > "$t/lan_mac"; fi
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
