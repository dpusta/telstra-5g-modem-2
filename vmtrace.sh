#!/bin/bash
# VM-only system-call trace of ubusd and a ubus client (never part of the router image)
set -u; cd /b/vm; pkill -x qemu-system-aar 2>/dev/null; sleep 1
command -v strace >/dev/null || DEBIAN_FRONTEND=noninteractive apt-get install -y -qq strace >/dev/null 2>&1
rm -rf proot; cp -a root proot; mkdir -p proot/dbg
cp "$(command -v strace)" proot/dbg/strace; for l in $(ldd "$(command -v strace)" | grep -oE '/[^ ]+\.so[^ ]*'); do cp -L "$l" proot/dbg/; done
LD=$(ls proot/dbg | grep '^ld-linux'); echo "tracing tool copied: $(ls proot/dbg | tr '\n' ' ')"
cat > proot/lib/preinit/01_probe <<E
probe_bg() {
	( sleep 12; exec > /dev/console 2>&1
	ST="/dbg/$LD --library-path /dbg /dbg/strace -f -s 96"
	\$ST -o /tmp/srv.txt /sbin/ubusd -s /tmp/test.sock & sleep 4
	\$ST -o /tmp/cli.txt /bin/ubus -t 3 -s /tmp/test.sock list; echo "client exit \$?"; sleep 1
	echo "PROBE-BEGIN"; echo "=== SERVER"; tail -n 45 /tmp/srv.txt; echo "=== CLIENT"; tail -n 45 /tmp/cli.txt; echo "PROBE-END" ) </dev/null &
}
boot_hook_add preinit_main probe_bg
E
bash /exp/make-image.sh /b/vm/proot /b/vm/probe.img >/dev/null || exit 1
rm -f probe-disk.img; truncate -s 260M probe-disk.img; echo "start=2048,size=524288,type=L" | sfdisk -q --label gpt probe-disk.img; dd if=probe.img of=probe-disk.img bs=1M seek=1 conv=notrunc,sparse status=none
timeout 60 qemu-system-aarch64 -machine virt,gic-version=3 -cpu cortex-a55 -smp 4 -m 1024 -nographic -kernel /exp/test-kernel/Image-4.19.190-TEST-ONLY \
 -append "init=/etc/preinit root=/dev/vda1 rootwait console=ttyAMA0 loglevel=4" -drive file=probe-disk.img,format=raw,if=none,id=d -device virtio-blk-pci,drive=d -nic none > probe.log 2>&1 </dev/null
tr -d '\r' < probe.log | sed -n '/PROBE-BEGIN/,/PROBE-END/p' | grep -v 'Connection to ubus failed'
tr -d '\r' < probe.log | grep -q PROBE-BEGIN || { echo "trace did not run; last lines:"; tr -d '\r' < probe.log | grep -v 'Connection to ubus' | tail -15; }
