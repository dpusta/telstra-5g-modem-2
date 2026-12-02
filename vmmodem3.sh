#!/bin/bash
# VM-only: the exact Linux script in 5G mode, with the stand-in modem programs built by vmmodem2.sh. usage: vmmodem3.sh <case>
set -u; cd /b/vmram/md || exit 1; CASE=${1:-good}; IMG=/exp/out/ram-modem-FAKE-VM-ONLY.tgz
for p in nvram_daemon ccci_fsd ccci_mdinit mtk_netagent mipc_wan_cli; do echo "$(sha256sum fake/$p | cut -d' ' -f1) usr/bin/$p"; done > f.l; grep -v ' usr/bin/' /exp/ram/modem.list >> f.l
MODEM=1 MODEM_LIST=/b/vmram/md/f.l MODEM_OUT=ram-modem-FAKE-VM-ONLY.tgz bash /exp/ram/build-wired.sh >/dev/null || exit 1
S=$(sha256sum $IMG | cut -d' ' -f1); . /exp/vmmodem-lib.sh; pkill -x qemu-system-aar 2>/dev/null; sleep 1
# the wired check expects two ports: add the second one
eval "$(declare -f start | sed 's/-device virtio-net-pci,netdev=n0/-device virtio-net-pci,netdev=n0 -netdev user,id=n1,restrict=on,net=192.168.1.0\/24,host=192.168.1.4,dns=192.168.1.5,dhcpstart=192.168.1.120 -device virtio-net-pci,netdev=n1/')"
mkdisk 6144 cal && start; X 'ip link add ccmni1 type dummy; mkdir -p /tmp/fk; unlink /tmp/ramtest.pub; unlink /tmp/s.tgz; unlink /tmp/s.sh'
tar -C fake -cf - . | timeout 30 ssh $O -i ../key root@127.0.0.1 'tar -C /tmp/fk -xf -'
X 'for p in nvram_daemon ccci_fsd ccci_mdinit mtk_netagent mipc_wan_cli; do mount -o bind /tmp/fk/$p /rom/usr/bin/$p; done'
ssh-keyscan -p 2201 127.0.0.1 2>/dev/null > pin3; BUNDLE_NAME=vm-only-5g-$CASE BUNDLE_IMG=$IMG bash /exp/ram/make-bundle.sh /b/vmram/md/pin3 modem >/dev/null || echo "BUNDLE FAILED"
h0=$(sha256sum v.img | cut -d' ' -f1); W=$(mktemp -d); cp -a /exp/out/vm-only-5g-$CASE/. $W/
CUT=""; if [ "${2:-}" = powercut ]; then
 export RAMTEST_NOREQ=1
 ( for i in $(seq 1 200); do grep -qs "backup timer" $W/results-*/summary.txt && break; sleep 1; done; sleep 12; kill -9 $Q; sleep ${3:-2}
   qemu-system-aarch64 -machine virt,gic-version=3 -cpu cortex-a55 -smp 4 -m 1600 -nographic -kernel /exp/test-kernel/Image-4.19.190-TEST-ONLY -append "init=/etc/preinit root=/dev/vda1 rootwait console=ttyAMA0 loglevel=7" \
   -drive file=d.img,format=raw,if=none,id=d,cache=writethrough -device virtio-blk-pci,drive=d -netdev user,id=n0,restrict=on,net=192.168.1.0/24,host=192.168.1.2,dhcpstart=192.168.1.100,hostfwd=tcp:127.0.0.1:2201-192.168.1.1:22 -device virtio-net-pci,netdev=n0 > m2.log 2>&1 </dev/null ) &
fi
RAMTEST_VM=1 RAMTEST_CASE=$CASE RAMTEST_SEC=230 RAMTEST_PIN=/b/vmram/md/pin3 RAMTEST_OLDKEY=/b/vmram/key timeout 420 bash $W/run-test.sh; echo "script exit: $?"
echo "fake modem disk: $([ "$h0" = "$(sha256sum v.img | cut -d' ' -f1)" ] && echo "unchanged after the restart" || echo "changed (the old system can attach it again after the restart)")"; echo "panics: $(grep -cE 'Kernel panic|Oops|BUG:' m.log)"; stopvm; pkill -x qemu-system-aar 2>/dev/null; true
