#!/bin/bash
# VM only: the exact Linux script in full mode, with the stand-in modem programs from vmfull.sh
set -u; cd /b/vmram/md || exit 1; FK=/b/vmguard/fk; [ -x $FK/mipc_wan_cli ] || { echo "run vmfull.sh first"; exit 1; }
cat > hook.sh <<'E'
#!/bin/bash
# VM only: put the stand-ins' checksums into the list
for p in nvram_daemon ccci_fsd ccci_mdinit mtk_netagent mipc_wan_cli thermal_core; do h=$(sha256sum /b/vmguard/fk/$p | cut -d' ' -f1); sed -i -E "s#^[0-9a-f]{64} usr/bin/$p #$h usr/bin/$p #" "$1"; done
: > "$2/etc/telstra-vm-state"; echo ok > "$2/etc/fakecase"
E
IMG=/exp/out/ram-full-FAKE-VM-ONLY.tgz; bash /exp/build-ram-full.sh $IMG /b/vmram/md/hook.sh >/dev/null || exit 1
S=$(sha256sum $IMG | cut -d' ' -f1); . /exp/vmmodem-lib.sh; pkill -x qemu-system-aar 2>/dev/null; sleep 1
eval "$(declare -f start | sed 's/cp ..\/disk.img d.img;/cp ..\/disk.img d.img; sfdisk -q --part-label d.img 1 rootfs_b;/; s/-device virtio-net-pci,netdev=n0/-device virtio-net-pci,netdev=n0 -netdev user,id=n1,restrict=on,net=192.168.1.0\/24,host=192.168.1.4,dns=192.168.1.5,dhcpstart=192.168.1.120 -device virtio-net-pci,netdev=n1/')"
mkdisk 6144 cal && start
# like the real router: the original system uses the same LAN MAC address (lan_mac) as ours
X 'uci set network.lan.macaddr=02:11:22:33:44:01; uci commit network; sync; (sleep 1; /etc/init.d/network restart) >/dev/null 2>&1 &'; sleep 8
for i in $(seq 1 20); do [ "$(X 'cat /sys/class/net/br-lan/address')" = 02:11:22:33:44:01 ] && break; sleep 3; done; echo "original system's LAN MAC address: $(X 'cat /sys/class/net/br-lan/address')"
X 'for i in ccmni1 ra0 rai0; do ip link add $i type dummy; done; ip link set ra0 up; ip link set rai0 up; mkdir -p /tmp/fk; for f in ramtest.pub s.tgz s.sh; do mv /tmp/$f /tmp/old.$f; done'
tar -C $FK -cf - . | timeout 30 ssh $O -i ../key root@127.0.0.1 'tar -C /tmp/fk -xf -'
X 'for p in nvram_daemon ccci_fsd ccci_mdinit mtk_netagent mipc_wan_cli thermal_core; do mount -o bind /tmp/fk/$p /rom/usr/bin/$p; done'
ssh-keyscan -p 2201 127.0.0.1 2>/dev/null > pin4; BUNDLE_NAME=vm-only-full BUNDLE_IMG=$IMG bash /exp/ram/make-bundle.sh /b/vmram/md/pin4 full >/dev/null || echo "BUNDLE FAILED"
W=$(mktemp -d); cp -a /exp/out/vm-only-full/. $W/
RAMTEST_VM=1 RAMTEST_SEC=420 RAMTEST_PIN=/b/vmram/md/pin4 RAMTEST_OLDKEY=/b/vmram/key timeout 540 bash $W/run-test.sh; echo "script exit: $?"
echo "panics: $(grep -cE 'Kernel panic|Oops|BUG:' m.log)"; stopvm
