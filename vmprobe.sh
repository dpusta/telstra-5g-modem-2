#!/bin/bash
# VM-only probe of the ubus startup problem (never part of the router image)
set -u; cd /b/vm; pkill -x qemu-system-aar 2>/dev/null; sleep 1
command -v strings >/dev/null || DEBIAN_FRONTEND=noninteractive apt-get install -y -qq binutils >/dev/null 2>&1
rm -rf proot; cp -a root proot
cat > proot/lib/preinit/01_probe <<'E'
probe_bg() {
	( sleep 14; exec > /dev/console 2>&1; echo "PROBE-BEGIN"
	echo "mounts:"; mount | grep -E ' /(tmp|dev|sys/fs/cgroup|overlay)? ' ; mount | grep -E 'cgroup|tmpfs'
	ls -lad / /tmp /var /var/ /var/run /var/run/ /tmp/run /tmp/run/ubus /var/run/ubus/; ls -la /tmp/run/ubus/; ls -la /tmp | head -20
	ps w | grep -E 'ubusd|procd' | grep -v grep
	for p in $(pidof ubusd); do echo "ubusd pid $p"; grep -E '^(State|Uid|Gid|Groups|CapEff|Seccomp|NoNewPrivs)' /proc/$p/status; echo "wchan $(cat /proc/$p/wchan)"; echo "syscall $(cat /proc/$p/syscall)"; cat /proc/$p/stack; ls -l /proc/$p/fd; tr '\0' ' ' < /proc/$p/cmdline; echo; tr '\0' '\n' < /proc/$p/environ | head; done
	echo "unix sockets:"; cat /proc/net/unix | head -12
	echo "manual root ubusd:"; /sbin/ubusd -s /tmp/test.sock & sleep 2; ls -la /tmp/test.sock; ubus -t 3 -s /tmp/test.sock list; echo "manual client exit: $?"
	echo "client on real socket:"; ubus -t 3 list; echo "real client exit: $?"
	echo "PROBE-END" ) </dev/null &
}
boot_hook_add preinit_main probe_bg
E
bash /exp/make-image.sh /b/vm/proot /b/vm/probe.img >/dev/null || exit 1
truncate -s 260M probe-disk.img; echo "start=2048,size=524288,type=L" | sfdisk -q --label gpt probe-disk.img; dd if=probe.img of=probe-disk.img bs=1M seek=1 conv=notrunc,sparse status=none
timeout 45 qemu-system-aarch64 -machine virt,gic-version=3 -cpu cortex-a55 -smp 4 -m 1024 -nographic -kernel /exp/test-kernel/Image-4.19.190-TEST-ONLY \
 -append "init=/etc/preinit root=/dev/vda1 rootwait console=ttyAMA0 loglevel=4" -drive file=probe-disk.img,format=raw,if=none,id=d -device virtio-blk-pci,drive=d -nic none > probe.log 2>&1 </dev/null
tr -d '\r' < probe.log | sed -n '/PROBE-BEGIN/,/PROBE-END/p' | grep -v 'Connection to ubus failed' | head -110
tr -d '\r' < probe.log | grep -q PROBE-BEGIN || { echo "probe did not run; last lines:"; tr -d '\r' < probe.log | tail -15; }
echo "##### socket paths built into the programs"; for f in sbin/procd sbin/ubusd lib/libubus.so.20251202; do echo "$f: $(strings -a /b/fin/$f | grep -E 'ubus.*sock|/var/run|/tmp/run' | sort -u | tr '\n' ' ')"; done
