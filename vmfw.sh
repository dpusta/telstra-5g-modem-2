#!/bin/bash
# VM-only: do firewall rules from the old system survive the switch? usage: vmfw.sh <start.sh to test>
set -u; cd /b/vmram || exit 1; pkill -x qemu-system-aar 2>/dev/null; sleep 1; cp disk.img f.img; rm -rf fw; cp -a /b/fin fw
install -m 600 key.pub fw/etc/dropbear/authorized_keys; chmod 700 fw/etc/dropbear
printf ". /lib/functions/uci-defaults.sh\nboard_config_update\nucidef_set_interface_lan 'eth0 eth1'\nboard_config_flush\nexit 0\n" > fw/etc/board.d/02_network
START_SH=$1 bash /exp/ram/make-tgz.sh /b/vmram/fw fw.tgz >/dev/null; S=$(sha256sum fw.tgz | cut -d' ' -f1)
qemu-system-aarch64 -machine virt,gic-version=3 -cpu cortex-a55 -smp 4 -m 1600 -nographic -kernel /exp/test-kernel/Image-4.19.190-TEST-ONLY -append "init=/etc/preinit root=/dev/vda1 rootwait console=ttyAMA0 loglevel=7" \
 -drive file=f.img,format=raw,if=none,id=d -device virtio-blk-pci,drive=d -device i6300esb -action watchdog=reset \
 -netdev user,id=n0,restrict=on,net=192.168.1.0/24,host=192.168.1.2,dhcpstart=192.168.1.100,hostfwd=tcp:127.0.0.1:2201-192.168.1.1:22 -device virtio-net-pci,netdev=n0 > f.log 2>&1 </dev/null & Q=$!
O="-q -F /dev/null -i key -p 2201 -o IdentitiesOnly=yes -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o ConnectTimeout=5 -o BatchMode=yes -o HostKeyAlgorithms=+ssh-rsa -o PubkeyAcceptedAlgorithms=+ssh-rsa"
X(){ timeout 40 ssh $O root@127.0.0.1 "$1" 2>/dev/null </dev/null; }; w(){ for i in $(seq 1 30); do [ "$(X 'sed -n "s/^DISTRIB_RELEASE=.\(.*\)./\1/p" /etc/openwrt_release')" = $1 ] && return 0; sleep 3; done; return 1; }
w 19.07.7 || { echo "old system did not start"; kill -9 $Q; exit 1; }; sleep 6
X 'for t in iptables ip6tables; do $t -N oldmark; $t -A oldmark -p tcp --dport 8080 -j ACCEPT; $t -I INPUT -j oldmark; $t -t mangle -N oldmark; $t -t mangle -I PREROUTING -j oldmark; done; iptables -t nat -N oldmark; iptables -t nat -I PREROUTING -j oldmark'
echo "marker lines in the old system (IPv4/IPv6): $(X 'echo $(iptables-save | grep -c oldmark) $(ip6tables-save | grep -c oldmark)')"
timeout 60 ssh $O root@127.0.0.1 'cat > /tmp/s.tgz' < fw.tgz; timeout 60 ssh $O root@127.0.0.1 'cat > /tmp/s.sh' < /exp/ram/ram-switch.sh
X "sh /tmp/s.sh /tmp/s.tgz $S 300 >/dev/null 2>&1 &"; sleep 12
if w 25.12.6; then sleep 8
 m=$(X 'r=0; for t in filter nat mangle; do r=$((r+$(iptables -t $t -S | grep -c oldmark))); done; for t in filter mangle; do r=$((r+$(ip6tables -t $t -S | grep -c oldmark))); done; echo $r'); echo "marker lines left in the new system: ${m:-unknown}"
 echo "new firewall active: $(X 'iptables -S | grep -c zone_lan') rules mention the home zone; policy $(X "iptables -S INPUT | sed -n '1s/.* //p'")"
 echo "storage scripts: $(X 'ls /etc/hotplug.d/block 2>/dev/null | wc -l'), fstab startup links: $(X 'ls /etc/rc.d | grep -c fstab'), block programs running: $(X 'pgrep -f /sbin/[b]lock | wc -l')"
else echo "new system did not answer"; m=unknown; fi
echo "lock-file errors: $(grep -c 'xtables.lock' f.log)"; tr -d '\r' < f.log | grep -oE 'ramsys: (old firewall|.*(could not|still has)).*' | head -3
kill $Q; wait $Q 2>/dev/null; rm -f f.img; [ "$m" = 0 ] && echo "RESULT: no old rules left" || echo "RESULT: OLD RULES LEFT (or unknown)"
