#!/bin/bash
# VM only, MADE FROM vmcold.sh: the firewall is made of separate drivers (like on the router), not built into the kernel.
# VM only: the one-time cold-start test, installed with the real install script. usage: vmcold.sh build|a|b|c|d|e
# e: running modem programs, loaded driver, error flag, switch script refusal
# a: normal run  b: everything that must stop it  c: power cuts  d: crashes, hangs, timer, install and remove
set -u; mkdir -p /b/vmcoldm; cd /b/vmcoldm || exit 1; part=${1:-a}; K=/b/vmram/key
fail=0; ck(){ if [ "$2" = "$3" ]; then echo "PASS $1"; else echo "FAIL $1 (wanted '$2', got '$(echo "$3" | tr '\n' ' ' | head -c 220)')"; fail=1; fi; }
[ -f yk ] || ssh-keygen -q -t ed25519 -N "" -C ramtest -f yk
UU=11111111-2222-4333-8444-555555555555; FK=/b/vmguard/fk
if [ $part = build ] || [ ! -s base.img ]; then
 T=$(mktemp -d); cp -a /b/vmram/old $T/r; R=$T/r
 # the original drivers are there to be copied and checked, but nothing in the VM may load them
 mkdir -p $R/lib/modules/4.19.190; cp /b/root/lib/modules/4.19.190/*.ko $R/lib/modules/4.19.190/; while read -r m; do [ -f /exp/test-kernel/mods-TEST-ONLY/$m.ko ] && cp /exp/test-kernel/mods-TEST-ONLY/$m.ko $R/lib/modules/4.19.190/; done < /b/modules.order
 mv $R/etc/modules.d $T/md.off; mv $R/etc/modules-boot.d $T/mb.off; mkdir $R/etc/modules.d $R/etc/modules-boot.d
 for p in nvram_daemon ccci_fsd ccci_mdinit mtk_netagent mipc_wan_cli thermal_core; do install -m 755 $FK/$p $R/usr/bin/$p; done
 # same job as the original (names for the partitions), but with the VM's disks. S000mount_all and fstab are the original ones
 cat > $R/etc/setup_link.sh <<'E'
mkdir -p /dev/block
for u in /sys/class/block/*/uevent; do n=$(sed -n 's/^PARTNAME=//p' $u); d=$(sed -n 's/^DEVNAME=//p' $u); [ -n "$n" ] && ln -s /dev/$d /dev/block/$n; done
for n in mcf1 mcf2; do ln -s /dev/block/${n}_b /dev/block/$n; done
E
 chmod 755 $R/etc/setup_link.sh; cmp -s /b/root/etc/init.d/0mount_all $R/etc/init.d/0mount_all && cmp -s /b/root/etc/fstab $R/etc/fstab && echo "S000mount_all and fstab: the router's own"
 ln -s ../init.d/0mount_all $R/etc/rc.d/S000mount_all
 printf '#!/bin/sh\necho "VMMARK original modem start" > /dev/kmsg\n' > $R/etc/rc.d/S001nvram_daemon
 printf '#include <unistd.h>\nint main(void){for(;;)sleep(5);}\n' > $T/w.c; gcc -static -O1 -o $R/usr/bin/vm-standin $T/w.c || exit 1
 cat > $R/etc/rc.d/S000avm <<'E'
#!/bin/sh
# VM only: stand-in network devices, and one chosen problem
for i in ccmni1 ra0 rai0; do ip link add $i type dummy; done
case "$(cat /coldfault 2>/dev/null)" in
ro) mount -o remount,ro /overlay;;
running:*) n=$(cut -d: -f2 /coldfault); cp /usr/bin/vm-standin "/tmp/$n"; "/tmp/$n" > /dev/null 2>&1 < /dev/null & sleep 1; echo "VMMARK stand-in $n: kernel name $(cat /proc/$!/comm), pidof $(pidof "$n" > /dev/null && echo found || echo NOT-found)" > /dev/kmsg;;
driver) echo "hw_nat 159744 0 - Live 0x0000000000000000" > /tmp/mods; mount -o bind /tmp/mods /proc/modules;;
taint) echo 32 > /proc/sys/kernel/tainted;;
guard) mkdir /tmp/ramguard;;
esac
exit 0
E
 chmod 755 $R/etc/rc.d/S001nvram_daemon $R/etc/rc.d/S000avm
 [ ! -e $R/etc/config/fstab ] || mv $R/etc/config/fstab $T/fstab.off
 sed -i "s/^\toption type 'bridge'/\toption type 'bridge'\n\toption macaddr '02:11:22:33:44:01'/" $R/etc/config/network
 bash /exp/make-image.sh $R old.img > /dev/null || exit 1
 truncate -s 0 base.img; truncate -s 300M base.img; printf 'start=2048,size=524288,name=rootfs_b\nsize=32768\nsize=8192\n' | sfdisk -q --label gpt base.img
 dd if=old.img of=base.img bs=1M seek=1 conv=notrunc status=none; dd if=/b/vmram/cal.ext4 of=base.img bs=512 seek=526336 conv=notrunc status=none; dd if=/b/vmram/boot.raw of=base.img bs=512 seek=559104 conv=notrunc status=none
 eval "$(sed -n '/^mkdisk(){/,/^ st=.*; done; }$/p' /exp/vmmodem-lib.sh)"; mkdisk 6144 cal && mv v.img vbase.img || exit 1
 truncate -s 0 ue.img; truncate -s 200M ue.img; mkfs.ext4 -q -F -U $UU -O ^metadata_csum,^metadata_csum_seed,^orphan_file,^64bit ue.img
 truncate -s 0 ubase.img; truncate -s 202M ubase.img; printf 'start=2048,size=409600,name=user_data\n' | sfdisk -q --label gpt ubase.img; dd if=ue.img of=ubase.img bs=1M seek=1 conv=notrunc status=none
 # our system: the real cold version, with the stand-in modem programs and without loading real drivers
 cp /b/vmram/md/hook.sh hook.sh; echo 'bash /exp/cold-mod-hook.sh "$1" "$2" || exit 1' >> hook.sh
 COLD=${COLDV:-plain} bash /exp/build-ram-full.sh /exp/out/ram-cold-MOD-FAKE-VM-ONLY.tgz /b/vmcoldm/hook.sh || exit 1
fi
mkdir -p B; cp /exp/out/ram-cold-MOD-FAKE-VM-ONLY.tgz B/system.tgz; cp /exp/ram/ram-switch.sh /exp/cold/S000zcoldtest /exp/cold/cold-install.sh /exp/cold/cold-remove.sh B/; cp yk.pub B/ramtest.pub; echo "SEC=${SECV:-300}" > B/params
(cd B && sha256sum system.tgz ram-switch.sh ramtest.pub params > SHA256SUMS && sha256sum S000zcoldtest | cut -d' ' -f1 > hook.sum)
O="-q -F /dev/null -p 2601 -o IdentitiesOnly=yes -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o ConnectTimeout=4 -o BatchMode=yes -o HostKeyAlgorithms=+ssh-rsa -o PubkeyAcceptedAlgorithms=+ssh-rsa"
X(){ timeout 60 ssh $O -i $K root@127.0.0.1 "$1" 2>/dev/null </dev/null; }; N(){ timeout 40 ssh $O -i yk root@127.0.0.1 "$@" 2>/dev/null </dev/null; }
fresh(){ cp base.img d.img; cp vbase.img v.img; cp ubase.img u.img; : > m.log; }
boot(){ qemu-system-aarch64 -machine virt,gic-version=3 -cpu cortex-a55 -smp 4 -m 1700 -nographic -kernel /exp/test-kernel/Image-4.19.190-TEST-MOD-ONLY -append "init=/etc/preinit root=/dev/vda1 rootwait console=ttyAMA0 loglevel=7" \
 -drive file=d.img,format=raw,if=none,id=d,cache=none -device virtio-blk-pci,drive=d -drive file=v.img,format=raw,if=none,id=v,cache=none -device virtio-blk-pci,drive=v -drive file=u.img,format=raw,if=none,id=u,cache=none -device virtio-blk-pci,drive=u \
 -device i6300esb -action watchdog=reset -netdev user,id=n0,restrict=on,net=192.168.1.0/24,host=192.168.1.2,dns=192.168.1.3,dhcpstart=192.168.1.100,hostfwd=tcp:127.0.0.1:2601-192.168.1.1:22 -device virtio-net-pci,netdev=n0 \
 -netdev user,id=n1,restrict=on,net=192.168.1.0/24,host=192.168.1.4,dns=192.168.1.5,dhcpstart=192.168.1.120 -device virtio-net-pci,netdev=n1 >> m.log 2>&1 </dev/null & Q=$!; }
off(){ kill -9 $Q 2>/dev/null; wait $Q 2>/dev/null; }
who(){ [ "$(N 'sed -n "s/^DISTRIB_RELEASE=.\(.*\)./\1/p" /etc/openwrt_release')" = 25.12.7 ] && { echo new; return; }; [ "$(X 'sed -n "s/^DISTRIB_RELEASE=.\(.*\)./\1/p" /etc/openwrt_release')" = 19.07.7 ] && echo old; }
waitfor(){ for i in $(seq 1 ${2:-40}); do w=$(who); [ "$w" = "$1" ] && return 0; sleep 2; done; return 1; }
anysys(){ w=""; for i in $(seq 1 45); do w=$(who); [ -n "$w" ] && break; sleep 2; done; echo "$w"; }
last(){ tac m.log | sed '/Booting Linux on physical/q' | tac; }   # the log of the newest start only
cnt(){ last | grep -ac "$1"; }
ext(){ dd if=u.img of=ue.now bs=1M skip=1 count=200 status=none; }   # the settings storage, as it is on the disk
put(){ dd if=ue.now of=u.img bs=1M seek=1 conv=notrunc status=none; }
left(){ ext; e2fsck -fy ue.now > /dev/null 2>&1; for f in /upper/coldtest /upper/etc/rc.d/S000zcoldtest /upper/etc/rc.d/.coldtest.tmp; do debugfs -R "stat $f" ue.now 2>/dev/null | grep -q '^Inode:' && echo -n "$f "; done; echo "."; }
files(){ for n in nvdata nvcfg protect1 protect2 mcf1_b mcf2_b fibonv; do l=$(sfdisk -d v.img | grep "name=\"$n\""); s=$(echo "$l" | sed -E 's/.*start= *([0-9]+).*/\1/'); z=$(echo "$l" | sed -E 's/.*size= *([0-9]+).*/\1/'); dd if=v.img of=vp.now bs=512 skip=$s count=$z status=none; e2fsck -fy vp.now > /dev/null 2>&1; t=$(mktemp -d); debugfs -R "rdump / $t" vp.now > /dev/null 2>&1; echo "$n $(cd $t && find . -type f -exec sha256sum {} + | sort -k2 | sha256sum | cut -c1-16) $(find $t -type f | wc -l)"; done | sha256sum | cut -c1-16; }
raw(){ for n in nvram para proinfo; do l=$(sfdisk -d v.img | grep "name=\"$n\""); dd if=v.img bs=512 skip=$(echo "$l" | sed -E 's/.*start= *([0-9]+).*/\1/') count=$(echo "$l" | sed -E 's/.*size= *([0-9]+).*/\1/') status=none; done | sha256sum | cut -c1-16; }
SQ=$(python3 -I -c 'import struct;f=open("/b/vmcoldm/old.img","rb");f.seek(40);print(struct.unpack("<Q",f.read(8))[0])')
sys(){ dd if=d.img bs=1M skip=1 count=256 status=none | head -c $SQ | sha256sum | cut -c1-16; }
send(){ tar -C B -cf - . | timeout 60 ssh $O -i $K root@127.0.0.1 'mkdir -p /tmp/cold && tar -C /tmp/cold -xf -' 2>/dev/null; }
inst(){ send; X 'sh /tmp/cold/cold-install.sh'; }
prep(){ fresh; boot; waitfor old || { echo "FAIL the original system did not start"; fail=1; off; return 1; }; sleep 8; r=$(inst); case "$r" in INSTALLED:*) return 0;; *) echo "FAIL install: $r"; fail=1; off; return 1;; esac; }
if [ $part = build ]; then
 echo "##### first starts: finish the built-in storage, save the storage settings there, then start from the separate disk"
 fresh; boot; waitfor old || exit 1; for i in $(seq 1 30); do [ "$(X 'readlink /overlay/.fs_state')" = 2 ] && break; sleep 2; done
 ck "built-in storage is ready, no storage settings in the read-only system" "2 no" "$(X 'echo $(readlink /overlay/.fs_state) $([ -e /rom/etc/config/fstab ] && echo yes || echo no)')"
 X "printf \"config global\\n\\toption delay_root '5'\\n\\toption check_fs '0'\\n\\nconfig mount\\n\\toption uuid '$UU'\\n\\toption target '/overlay'\\n\\toption enabled '1'\\n\" > /etc/config/fstab; sync; echo 3 > /proc/sys/vm/drop_caches; cat /etc/config/fstab" | sed 's/^/   /'
 sleep 2; off; boot; waitfor old || exit 1; for i in $(seq 1 30); do [ "$(X 'readlink /overlay/.fs_state')" = 2 ] && break; sleep 2; done; sleep 5
 ck "settings are now on the separate disk" "user_data" "$(X 'd=$(awk "\$2==\"/overlay\"{print \$1}" /proc/mounts); sed -n "s/^PARTNAME=//p" /sys/class/block/${d#/dev/}/uevent')"
 X 'sync; sleep 1; sync'; sleep 2; off; [ $fail = 0 ] || { echo "BUILD FAILED"; exit 1; }; mv d.img base.img; mv v.img vbase.img; mv u.img ubase.img
 echo "VM disks built"; ls -la base.img vbase.img ubase.img /exp/out/ram-cold-MOD-FAKE-VM-ONLY.tgz | awk '{print $5,$9}'; fi
if [ $part = a ]; then
 echo "##### A. first start of the original system, like on the router"; fresh; boot; waitfor old; sleep 10
 ck "settings are on their own ext4 storage, also attached as /data" "ext4 ext4" "$(X 'echo $(awk "\$2==\"/overlay\"{print \$3}" /proc/mounts) $(awk "\$2==\"/data\"{print \$3}" /proc/mounts)')"; ck "it is the separate settings disk" user_data "$(X 'd=$(awk "\$2==\"/overlay\"{print \$1}" /proc/mounts); sed -n "s/^PARTNAME=//p" /sys/class/block/${d#/dev/}/uevent')"
 ck "S000mount_all attached all 7 modem folders" 7 "$(X 'grep -c " /mnt/vendor/.* ext4 " /proc/mounts')"; ck "the original modem start ran" 1 "$(cnt 'VMMARK original modem start')"; off
 F0=$(files); R0=$(raw); S0=$(sys)
 echo "##### B. install (the real script)"; boot; waitfor old; sleep 8; r=$(inst); echo "   $r"; case "$r" in INSTALLED:*) ck "installed" ok ok;; *) ck "installed" ok "$r";; esac
 ck "a second install refuses and changes nothing" "STOPPED: /coldtest already exists; nothing was changed" "$(X 'sh /tmp/cold/cold-install.sh')"
 off; ck "control: the leftover check really sees the installed files" "/upper/coldtest /upper/etc/rc.d/S000zcoldtest ." "$(left)"
 echo "##### C. power cut, then start"; boot; waitfor new 45; ck "OUR system starts" new "$w"; sleep 20; last | grep -a 'coldtest:\|ramsys:' | sed -E 's/^\[ *([0-9.]+)\] /   \1 /' | cut -c1-120
 ck "removed itself first, then switched once" "1 1 1 1" "$(cnt 'coldtest: removed itself and checked') $(cnt 'nothing is left in storage') $(cnt 'coldtest: switching') $(cnt 'ramsys: starting')"
 ck "the original modem start never ran" 0 "$(cnt 'VMMARK original modem start')"; ck "runs from memory, nothing from storage is attached" "tmpfs 0" "$(N 'echo $(awk "\$2==\"/\"{t=\$3} END{print t}" /proc/mounts) $(grep -cE "^/dev/(root|vd|loop)" /proc/mounts)')"
 ck "storage locked (number NOT locked)" 0 "$(N 'n=0; for d in /sys/class/block/vd*; do [ "$(cat $d/ro)" = 1 ] || n=$((n+1)); done; echo $n')"
 ck "all ${NDRV:-46} original drivers were copied and match" "${NDRV:-46} 0" "$(N 'n=0; b=0; while read -r h p d; do case $d in *.ko) if [ "$(sha256sum /$d | cut -d" " -f1)" = "$h" ]; then n=$((n+1)); else b=$((b+1)); fi;; esac; done < /ram/full.list; echo $n $b')"
 for i in $(seq 1 30); do [ "$(N 'ubus call network.interface.wan status | jsonfilter -e @.up')" = true ] && break; sleep 3; done
 ck "our modem data step worked and the stand-in modem connects" "ok true" "$(N 'echo $([ -e /tmp/telstra/OK ] && echo ok || echo not-ok) $(ubus call network.interface.wan status | jsonfilter -e @.up)')"
 ck "control: the original system had no firewall drivers when our script ran" 0 "$(last | sed -n '1,/ramsys: disconnecting/p' | grep -ac 'ip_tables: (C)')"
 ck "our system loaded every firewall driver in its list" yes "$(N 'for m in $(cat /etc/modules.d/10-telstra); do grep -q "^$m " /proc/modules || echo -n "missing:$m "; done; echo yes')"
 ck "our firewall blocks by default (IPv4 in/forward, IPv6 in/forward)" "DROP DROP DROP DROP" "$(N 'echo $(for t in iptables ip6tables; do for c in INPUT FORWARD; do $t -S $c | sed -n "1s/.* //p"; done; done)')"
 ck "mobile side rejects, home network is shared (NAT)" "1 1" "$(N 'echo $(iptables -S zone_wan_input | grep -c "zone_wan_src_REJECT") $(iptables -t nat -S | grep -c "POSTROUTING -o ccmni1")')"
 h1=$(cat d.img v.img u.img | sha256sum | cut -c1-16); sleep 20; ck "no disk changes while our system runs" "$h1" "$(cat d.img v.img u.img | sha256sum | cut -c1-16)"
 off; ck "nothing from the test is left in storage" "." "$(left)"; ext; e2fsck -fn ue.now > fsck.txt 2>&1; ck "the settings storage has no damage" 0 "$?"
 ck "modem files, raw modem partitions and the original system are unchanged" "$F0 $R0 $S0" "$(files) $(raw) $(sys)"
 echo "##### D. next start"; boot; waitfor old; sleep 8; ck "the ORIGINAL system starts normally, with its modem start" "old 1 0" "$w $(cnt 'VMMARK original modem start') $(cnt 'coldtest:')"; off
 ck "modem files and raw partitions still unchanged" "$F0 $R0" "$(files) $(raw)"
fi
sums='cd /coldtest && sha256sum system.tgz ram-switch.sh ramtest.pub params > SHA256SUMS'
# one case that must NOT switch: name, expected reason, command in the original system, optional offline change, optional answer of the remove script
stopcase(){ echo "== $1"; prep || return; [ -n "$3" ] && X "$3; sync"; sleep 1; off; [ -n "${4:-}" ] && { ext; e2fsck -fy ue.now > /dev/null 2>&1; $4; put; }
 boot; waitfor old 45; sleep 10; ck "original system and its modem start, right reason, no switch" "old 1 1 ${6:-0} 0" "$w $(cnt 'VMMARK original modem start') $(cnt "NOT switching: $2") $(cnt 'coldtest: switching') $(cnt 'ramsys: starting')"
 last | grep -a 'NOT switching\|VMMARK stand-in' | sed -E 's/^\[ *([0-9.]+)\] /   /' | cut -c1-140
 X sync; sleep 1; off; boot; waitfor old 45; sleep 10; ck "the start after that is normal too" "old 1 0" "$w $(cnt 'VMMARK original modem start') $(cnt 'coldtest: switching')"
 r=$(X 'sh /tmp/r.sh 2>/dev/null' ); timeout 30 ssh $O -i $K root@127.0.0.1 'cat > /tmp/r.sh' < B/cold-remove.sh 2>/dev/null; r=$(X 'sh /tmp/r.sh' | tail -n 1 | cut -d: -f1); ck "remove script" "${5:-REMOVED}" "$r"; X sync; sleep 1; off; [ "${5:-REMOVED}" = REMOVED ] && ck "nothing is left" "." "$(left)"; }
lockhook(){ debugfs -w -R "sif /upper/etc/rc.d/S000zcoldtest flags 0x80010" ue.now > /dev/null 2>&1; debugfs -R "stat /upper/etc/rc.d/S000zcoldtest" ue.now 2>/dev/null | grep -o 'Flags: 0x[0-9a-f]*' | sed 's/^/   start script locked: /'; }
lockarmed(){ debugfs -w -R "sif /upper/coldtest/armed flags 0x80010" ue.now > /dev/null 2>&1; debugfs -R "stat /upper/coldtest/armed" ue.now 2>/dev/null | grep -o 'Flags: 0x[0-9a-f]*' | sed 's/^/   armed file locked: /'; }
if [ $part = b ]; then
 stopcase "not armed" "it was not armed" 'rm -f /coldtest/armed'
 stopcase "damaged system file" "the test files are damaged" 'printf X | dd of=/coldtest/system.tgz bs=1 seek=100000 conv=notrunc 2>/dev/null'
 stopcase "a file is missing" "params is missing" 'rm -f /coldtest/params'
 stopcase "bad time limit" "bad time limit" "echo SEC=5 > /coldtest/params; $sums"
 stopcase "an unknown file in its folder" "the test files could not be deleted" 'echo x > /coldtest/extra' "" PROBLEM
 stopcase "settings storage is read-only" "could not remove" 'echo ro > /coldfault' "" PROBLEM
 stopcase "the start script cannot be deleted" "could not remove /etc/rc.d/S000zcoldtest" "" lockhook PROBLEM
 stopcase "the armed file cannot be deleted" "could not remove /coldtest/armed" "" lockarmed PROBLEM
fi
if [ $part = e ]; then
 for p in nvram_daemon ccci_fsd ccci_mdinit mtk_netagent thermal_core; do
  stopcase "compiled program $p is already running" "$p is already running" "echo running:$p > /coldfault"; done
 stopcase "a late driver is already loaded" "the driver hw_nat is already loaded" 'echo driver > /coldfault'
 stopcase "memory-error flag" "the kernel has a memory-error or crash flag" 'echo taint > /coldfault'
 # the script logs "switching" just before the switch script makes its last checks, so one such line is expected here; our system must not start
 stopcase "the switch script refuses" "the switch refused" 'echo guard > /coldfault' "" REMOVED 1
fi
if [ $part = c ]; then
 prep || exit 1; X sync; sleep 1; off; cp d.img d.in; cp v.img v.in; cp u.img u.in; F0=$(files); R0=$(raw); S0=$(sys); ck "control: the test is installed" "/upper/coldtest /upper/etc/rc.d/S000zcoldtest ." "$(left)"; n=0; sw=0
 while IFS='|' read -r mark wait; do
  n=$((n+1)); cp d.in d.img; cp v.in v.img; cp u.in u.img; : > m.log; boot; for i in $(seq 1 900); do grep -aq "$mark" m.log && break; sleep 0.05; done; grep -aq "$mark" m.log || { echo "FAIL cut $n: '$mark' never appeared"; fail=1; off; continue; }
  sleep $wait; off; done1=$(cnt 'coldtest: removed itself and checked'); stage=$(last | grep -a 'coldtest:\|ramsys:' | tail -n 1 | sed -E 's/^\[ *[0-9.]+\] //' | cut -c1-60)
  boot; w1=$(anysys); sleep 8; s1=$(cnt 'coldtest: switching'); v1=$(cnt 'VMMARK original modem start'); off
  # once it has said that it is gone, it must never run again
  if [ "$done1" -ge 1 ]; then want="old 0 1"; else want="$w1 $([ "$w1" = new ] && echo 1 0 || echo 0 1)"; fi
  [ -n "$w1" ] || want="some system"; ck "cut $n ('$mark' +${wait}s; last step: ${stage:-none}): next start $w1" "$want" "$w1 $s1 $v1"
  [ "$w1" = new ] && sw=$((sw+1)); boot; w2=$(anysys); sleep 8; ck "cut $n: the start after that is the original" "old 1 0" "$w2 $(cnt 'VMMARK original modem start') $(cnt 'coldtest: switching')"; X sync; sleep 1; off
  ext; e2fsck -fy ue.now > fsck.txt 2>&1; e=$?; e2fsck -fn ue.now > /dev/null 2>&1; ck "cut $n: storage is fine after its normal repair; modem files, raw partitions and system unchanged" "0 $F0 $R0 $S0" "$? $(files) $(raw) $(sys)"
 done <<'CUTS'
EXT4-fs (vdb10): mounted|0
EXT4-fs (vdb10): mounted|0.03
EXT4-fs (vdb10): mounted|0.06
EXT4-fs (vdb10): mounted|0.1
EXT4-fs (vdb10): mounted|0.15
EXT4-fs (vdb10): mounted|0.25
coldtest: removed itself|0
coldtest: removed itself|0.1
coldtest: removed itself|0.2
nothing is left in storage|0
coldtest: switching|0
coldtest: switching|1.5
ramsys: stopping|0
ramsys: stopping|2
ramsys: disconnecting|1
ramsys: starting|0
ramsys: starting|6
CUTS
 echo "cuts tested: $n; the test still ran at the next start in $sw of them (only allowed before it had removed itself)"
fi
if [ $part = d ]; then
 echo "== our system crashes"; prep && { X sync; sleep 1; off; boot; waitfor new 45; ck "our system runs" new "$w"; N 'echo c > /proc/sysrq-trigger'; sleep 15; waitfor old 45; sleep 8; ck "the router restarts by itself into the original system" "old 1 0" "$w $(cnt 'VMMARK original modem start') $(cnt 'coldtest:')"; off; ck "nothing is left" "." "$(left)"; }
 echo "== our system stops feeding the watchdog"; prep && { X sync; sleep 1; off; boot; waitfor new 45; N 'ubus call system watchdog "{\"stop\":true}"' > /dev/null; sleep 40; waitfor old 45; sleep 8; ck "the watchdog brings back the original system" "old 1 0" "$w $(cnt 'VMMARK original modem start') $(cnt 'coldtest:')"; off; }
 echo "== timer (120 s)"; echo SEC=120 > B/params; (cd B && sha256sum system.tgz ram-switch.sh ramtest.pub params > SHA256SUMS); prep && { X sync; sleep 1; off; boot; waitfor new 45; ck "our system runs" new "$w"; sleep 110; waitfor old 45; sleep 8; ck "the timer brings back the original system" "old 1 1" "$w $(cnt 'VMMARK original modem start') $(grep -ac 'time limit reached, restarting' m.log)"; off; }
 echo "SEC=300" > B/params; (cd B && sha256sum system.tgz ram-switch.sh ramtest.pub params > SHA256SUMS)
 echo "== the switch never happens"; prep && { X "echo 'exit 0' > /coldtest/ram-switch.sh; $sums; sync"; sleep 1; off; boot; for i in $(seq 1 60); do grep -aq 'waiting for the handover' m.log && break; sleep 1; done; sleep 20; ck "it waits and never starts the original modem programs" "1 0" "$(cnt 'waiting for the handover') $(cnt 'VMMARK original modem start')"; sleep 225; waitfor old 45; sleep 8; ck "it restarts by itself into the original system" "old 1 1" "$w $(cnt 'VMMARK original modem start') $(grep -ac 'the switch did not finish, restarting' m.log)"; off; ck "nothing is left" "." "$(left)"; }
 echo "== install: refusals"; fresh; boot; waitfor old; sleep 8; send; X 'printf X | dd of=/tmp/cold/system.tgz bs=1 seek=5000 conv=notrunc 2>/dev/null'; ck "damaged file in memory" "STOPPED: the files in memory are damaged nothing is left" "$(X 'sh /tmp/cold/cold-install.sh' | tr '\n' ' ' | sed 's/ $//')"
 send; X 'dd if=/dev/zero of=/overlay/fill bs=1M count=140 2>/dev/null; sync'; ck "not enough space" "STOPPED: not enough free space nothing is left" "$(X 'sh /tmp/cold/cold-install.sh' | tr '\n' ' ' | sed 's/ $//')"; X 'rm -f /overlay/fill; sync'
 echo "== install, then remove without testing"; r=$(inst); ck "installed" INSTALLED "${r%%:*}"; ck "removed" "REMOVED: nothing from the cold-start test is left in storage" "$(X 'sh /tmp/cold/cold-remove.sh')"; X sync; off; ck "nothing is left" "." "$(left)"; boot; waitfor old; sleep 8; ck "normal start" "old 1 0" "$w $(cnt 'VMMARK original modem start') $(cnt 'coldtest:')"; off
 echo "== power cuts during install"; for t in 0.2 0.35 0.5 0.7 0.9 1.2 1.6; do fresh; boot; waitfor old; sleep 8; send; X 'sh /tmp/cold/cold-install.sh' > inst.out & I=$!; sleep $t; off; wait $I 2>/dev/null; st=$(left); boot; w1=$(anysys); sleep 8; a1=$(cnt 'coldtest: switching'); X sync; sleep 1; off
  boot; w2=$(anysys); sleep 8; ck "cut after ${t}s (stored: $st next start: $w1): then the original system" "old 1 0" "$w2 $(cnt 'VMMARK original modem start') $(cnt 'coldtest: switching')"
  [ "$w1" = new ] && [ "$a1" != 1 ] && { echo "FAIL switched without a full install"; fail=1; }; timeout 30 ssh $O -i $K root@127.0.0.1 'cat > /tmp/r.sh' < B/cold-remove.sh 2>/dev/null; ck "remove script cleans up" REMOVED "$(X 'sh /tmp/r.sh' | tail -n 1 | cut -d: -f1)"; X sync; sleep 1; off; ck "nothing is left" "." "$(left)"; done
fi
echo "panics: $(grep -acE 'Kernel panic|Oops' m.log); formatting messages: $(grep -ac 'mke2fs\|Creating filesystem' m.log)"; [ $fail = 0 ] && echo "COLD TEST $part: ALL PASSED" || echo "COLD TEST $part: SOME CHECKS FAILED"
[ $fail = 0 ]
