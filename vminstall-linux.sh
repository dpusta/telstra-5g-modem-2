#!/bin/bash
# VM only: the Linux installer (flash/linux/run-install-linux.sh) against the VM router of vmcold.sh, stage by stage.
# usage: vminstall-linux.sh setup | dry | cold | check | flash | decline   (decline: STAGE=flash, but FLASH is not typed)
# Needs: vmcold.sh build (base disks, /exp/out/ram-cold-FAKE-VM-ONLY.tgz), /b/vmram/key, the test kernel, and a flash image
# that starts in the VM (VMIMG, default /exp/out/telstra-full3-hwnat-PRIVATE.img). The router's own /bin/modem_status is
# added to it, like a RESELLER_KERNEL=1 build. Disks checked: the original system's part of rootfs_b, the raw modem partitions.
set -u; mkdir -p /b/vmlinux; cd /b/vmlinux || exit 1; P=${REPO:-/exp}; VMIMG=${VMIMG:-/exp/out/telstra-full3-hwnat-PRIVATE.img}
if [ "${1:-}" = setup ]; then (
set -euo pipefail
rm -rf r; unsquashfs -q -d r $VMIMG
unsquashfs -cat /b/vmcold/old.img bin/modem_status > r/bin/modem_status; chmod 444 r/bin/modem_status
bash $P/make-full-image.sh r flash.img >/dev/null; rm -rf r
CUT=$(python3 -c "import struct;u=struct.unpack_from(\"<Q\",open(\"/b/vmcold/old.img\",\"rb\").read(96),40)[0];print((u+(1<<20)-1)>>20)")
F=""; for f in $(seq 8 64); do python3 $P/check-first.py flash.img $f $CUT >/dev/null 2>&1 && { F=$f; break; }; done; [ -n "$F" ] || { echo "no critical part"; exit 1; }
IS=$(sha256sum flash.img | cut -d" " -f1); echo "image $IS, critical part $F MiB (old system $CUT MiB)"
IMAGE_SHA=$IS IMAGE_FIRST=$F python3 -I $P/flash/linux/make.py
B=bundle; rm -rf $B; mkdir -m 700 $B
cp /exp/out/ram-cold-FAKE-VM-ONLY.tgz $B/system.tgz
cp $P/ram/ram-switch.sh $P/cold/S000zcoldtest $P/cold/cold-install.sh $P/cold/cold-remove.sh $P/flash/telstra-flash $P/flash/flash-run $P/flash/linux/run-install-linux.sh $P/check-first.py $B/
echo full > $B/mode; echo "SEC=1500; LATE=2100; GIVEUP=3000; WAITMIN=35; MAXDL=16; MIN5=6; MIN2=3; PINGS=30; MINPING=150" > $B/plan
gzip -9nc flash.img > $B/new.img.gz; echo $IS > $B/image.sum; echo $F > $B/image.first; : > $B/router_known_hosts
(cd $B && sha256sum system.tgz ram-switch.sh S000zcoldtest cold-install.sh cold-remove.sh router_known_hosts mode plan telstra-flash flash-run run-install-linux.sh new.img.gz image.sum image.first check-first.py > SHA256SUMS)
echo "bundle ready"
); exit $?; fi
st=${1:-}; case $st in dry|cold|check|flash|decline) ;; *) sed -n 3p "$0"; exit 2;; esac; [ -f bundle/SHA256SUMS ] || { echo "run setup first"; exit 1; }
pkill -x qemu-system-aar 2>/dev/null; sleep 1; K=/b/vmram/key; C=/b/vmcold
cp $C/base.img d.img; cp $C/vbase.img v.img; cp $C/ubase.img u.img; : > m.log
qemu-system-aarch64 -machine virt,gic-version=3 -cpu cortex-a55 -smp 4 -m 1700 -nographic -kernel /exp/test-kernel/Image-4.19.190-TEST-ONLY -append "init=/etc/preinit root=/dev/vda1 rootwait console=ttyAMA0 loglevel=7" \
 -drive file=d.img,format=raw,if=none,id=d,cache=none -device virtio-blk-pci,drive=d -drive file=v.img,format=raw,if=none,id=v,cache=none -device virtio-blk-pci,drive=v -drive file=u.img,format=raw,if=none,id=u,cache=none -device virtio-blk-pci,drive=u \
 -device i6300esb -action watchdog=reset -netdev user,id=n0,restrict=on,net=192.168.1.0/24,host=192.168.1.2,dns=192.168.1.3,dhcpstart=192.168.1.100,hostfwd=tcp:127.0.0.1:2201-192.168.1.1:22 -device virtio-net-pci,netdev=n0 \
 -netdev user,id=n1,restrict=on,net=192.168.1.0/24,host=192.168.1.4,dns=192.168.1.5,dhcpstart=192.168.1.120 -device virtio-net-pci,netdev=n1 >> m.log 2>&1 </dev/null & Q=$!
X(){ timeout 30 ssh -q -F /dev/null -p 2201 -i $K -o IdentitiesOnly=yes -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o ConnectTimeout=4 -o BatchMode=yes -o HostKeyAlgorithms=+ssh-rsa -o PubkeyAcceptedAlgorithms=+ssh-rsa root@127.0.0.1 "$1" 2>/dev/null </dev/null; }
rel(){ X "sed -n \"s/^DISTRIB_RELEASE=.\\(.*\\)./\\1/p\" /etc/openwrt_release"; }
for i in $(seq 1 90); do [ "$(rel)" = 19.07.7 ] && break; sleep 2; done; [ "$(rel)" = 19.07.7 ] || { echo "VM: the original system did not start"; kill -9 $Q; exit 1; }
sleep 15; ssh-keyscan -p 2201 -t rsa 127.0.0.1 2>/dev/null > pin; [ -s pin ] || { echo "VM: no host key"; kill -9 $Q; exit 1; }
SQ=$(python3 -c "import struct;print(struct.unpack_from(\"<Q\",open(\"/b/vmcold/old.img\",\"rb\").read(96),40)[0])")
# what the original system never writes: its own system part of rootfs_b, and the raw modem partitions (same as vmcold.sh)
sysh(){ dd if=d.img bs=1M skip=1 count=256 status=none | head -c $SQ | sha256sum | cut -c1-16; }
others(){ for n in nvram para proinfo; do l=$(sfdisk -d v.img | grep "name=\"$n\""); dd if=v.img bs=512 skip=$(echo "$l" | sed -E "s/.*start= *([0-9]+).*/\1/") count=$(echo "$l" | sed -E "s/.*size= *([0-9]+).*/\1/") status=none; done | sha256sum | cut -c1-16; }
U=$(python3 -c "import struct;print(struct.unpack_from(\"<Q\",open(\"flash.img\",\"rb\").read(96),40)[0])"); NSQ=$(head -c $U flash.img | sha256sum | cut -c1-16)
H0=$(sysh); O0=$(others); NS=$(cut -c1-16 bundle/image.sum); echo "VM: original system up; rootfs_b $H0, raw modem partitions $O0"
case $st in decline) S=flash; A=NO;; *) S=$st; A=FLASH;; esac
rm -rf bundle/results-*; (cd bundle && RAMTEST_VM=1 RAMTEST_SEC=1500 RAMTEST_PIN=/b/vmlinux/pin RAMTEST_OLDKEY=$K RAMTEST_ANSWER=$A STAGE=$S timeout 3600 bash run-install-linux.sh); echo "VM: script exit $?"
H1=$(sysh); O1=$(others); echo "VM: raw modem partitions unchanged: $([ "$O1" = "$O0" ] && echo yes || echo NO)"
case $st in flash) echo "VM: rootfs_b holds the new system: $([ "$(dd if=d.img bs=1M skip=1 count=256 status=none | head -c $U | sha256sum | cut -c1-16)" = "$NSQ" ] && echo yes || echo NO)";;
*) echo "VM: original system in rootfs_b unchanged: $([ "$H1" = "$H0" ] && echo yes || echo NO)";; esac
X sync >/dev/null; sleep 1; kill -9 $Q 2>/dev/null; wait $Q 2>/dev/null
echo "VM: panics in the serial log: $(grep -acE "Kernel panic|Oops" m.log)"
