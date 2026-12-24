#!/bin/bash
# Boot the generic system on the TEST-ONLY 4.19.190 kernel and test it. Nothing here touches the router.
set -uo pipefail
W=/b/vm; rm -rf $W; mkdir -p $W; cd $W; pkill -x qemu-system-aar 2>/dev/null; sleep 1
cp -a /b/fin $W/root; ssh-keygen -q -t ed25519 -N "" -C vm-test-only -f $W/key
install -m 600 $W/key.pub $W/root/etc/dropbear/authorized_keys; chmod 700 $W/root/etc/dropbear
cat > $W/root/etc/board.d/02_network <<'E'
. /lib/functions/uci-defaults.sh
board_config_update
ucidef_set_interfaces_lan_wan 'eth0' 'eth1'
board_config_flush
exit 0
E
cat > $W/root/etc/uci-defaults/95_vm_extra <<'E'
uci -q batch <<X
set network.extra=interface
set network.extra.device='eth2'
set network.extra.proto='static'
set network.extra.ipaddr='10.0.4.15'
set network.extra.netmask='255.255.255.0'
commit network
X
exit 0
E
bash /exp/make-image.sh $W/root $W/rootfs.img || exit 1
truncate -s 260M disk.img; echo "start=2048,size=524288,type=L" | sfdisk -q --label gpt disk.img; dd if=rootfs.img of=disk.img bs=1M seek=1 conv=notrunc,sparse status=none
start(){ qemu-system-aarch64 -machine virt,gic-version=3 -cpu cortex-a55 -smp 4 -m 1024 -nographic -kernel /exp/test-kernel/Image-4.19.190-TEST-ONLY \
 -append "init=/etc/preinit root=/dev/vda1 rootwait console=ttyAMA0 loglevel=7 panic=10" -drive file=disk.img,format=raw,if=none,id=d -device virtio-blk-pci,drive=d \
 -netdev user,id=n0,net=192.168.1.0/24,host=192.168.1.2,dhcpstart=192.168.1.100,hostfwd=tcp:127.0.0.1:2201-192.168.1.1:22,hostfwd=tcp:127.0.0.1:8001-192.168.1.1:80 -device virtio-net-pci,netdev=n0 \
 -netdev user,id=n1,net=10.0.3.0/24,dhcpstart=10.0.3.15,hostfwd=tcp:127.0.0.1:2202-10.0.3.15:22,hostfwd=tcp:127.0.0.1:8002-10.0.3.15:80 -device virtio-net-pci,netdev=n1 \
 -netdev user,id=n2,net=10.0.4.0/24,hostfwd=tcp:127.0.0.1:2203-10.0.4.15:22,hostfwd=tcp:127.0.0.1:8003-10.0.4.15:80 -device virtio-net-pci,netdev=n2 > serial.log 2>&1 </dev/null & QP=$!; }
S(){ timeout 40 ssh -q -i $W/key -p 2201 -o StrictHostKeyChecking=no -o UserKnownHostsFile=$W/kh -o ConnectTimeout=5 -o BatchMode=yes root@127.0.0.1 "$1" 2>/dev/null; }
waitup(){ for i in $(seq 1 50); do kill -0 $QP 2>/dev/null || { echo "VM STOPPED"; return 1; }; [ -n "$(S 'echo up')" ] && return 0; grep -qE 'Kernel panic' serial.log && { echo "KERNEL PANIC"; return 1; }; sleep 4; done; return 1; }
fail=0; ck(){ if [ "$2" = "$3" ]; then echo "PASS $1"; else echo "FAIL $1 (wanted '$2', got '$(echo "$3" | head -c 120)')"; fail=1; fi; }
t0=$(date +%s); start
if ! waitup; then echo "DID NOT REACH SSH"; echo "##### serial log"; tr -d '\r' < serial.log | grep -vE '^\[ +[0-9.]+\] (pci|PCI|clocksource|NR_IRQS|rcu)' | tail -70 | cut -c1-160; kill $QP 2>/dev/null; exit 1; fi
echo "SSH reachable after $(( $(date +%s)-t0 ))s"; sleep 20
echo "##### first start"
ck "Linux version" "4.19.190" "$(S 'uname -r')"
ck "our build" "telstra-own-build base 25.12.7" "$(S 'cut -d" " -f1-3 /etc/telstra-build')"
ck "settings saved to ext4, not memory" "ext4" "$(S "mount | awk '\$3==\"/overlay\"{print \$5}'")"
ck "system is the read-only squashfs" "squashfs" "$(S "mount | awk '\$3==\"/rom\"{print \$5}'")"
ck "device files created without devtmpfs" "yes" "$(S '[ -c /dev/null ] && [ -c /dev/urandom ] && [ -b /dev/vda1 ] && echo yes')"
ck "core services running" "procd ubusd netifd rpcd uhttpd dnsmasq dropbear logd odhcpd" "$(S 'r=""; for p in procd ubusd netifd rpcd uhttpd dnsmasq dropbear logd odhcpd; do pidof $p >/dev/null && r="$r $p"; done; echo $r')"
ck "main settings system (ubus) answers" "25.12.7" "$(S "ubus call system board | jsonfilter -e '@.release.version'")"
ck "simulated internet connection up" "true" "$(S "ubus call network.interface.wan status | jsonfilter -e '@.up'")"
ck "IPv4 firewall: default input blocked" "-P INPUT DROP" "$(S 'iptables -S INPUT | head -1')"
ck "IPv6 firewall: default input blocked" "-P INPUT DROP" "$(S 'ip6tables -S INPUT | head -1')"
ck "NAT rule present" "yes" "$(S 'iptables -t nat -S | grep -q MASQUERADE && echo yes')"
ck "DNS works" "yes" "$(S 'nslookup openwrt.org 127.0.0.1 >/dev/null 2>&1 && echo yes')"
ck "secure download (HTTPS) works" "yes" "$(S 'uclient-fetch -q -O /dev/null https://downloads.openwrt.org/ && echo yes')"
PWOUT=$(ssh -p 2201 -F /dev/null -o StrictHostKeyChecking=no -o UserKnownHostsFile=$W/kh -o PubkeyAuthentication=no -o PreferredAuthentications=password,keyboard-interactive -o NumberOfPasswordPrompts=0 -o ConnectTimeout=8 root@127.0.0.1 true 2>&1 </dev/null || true)
case "$PWOUT" in *"Permission denied (publickey)"*) PW=yes;; *) PW="$PWOUT";; esac
ck "SSH rejects passwords (keys only)" "yes" "$PW"
ck "no SSH address errors at startup" "0" "$(S "logread | grep -c 'Failed listening'")"
ck "SSH listens through the home network connection" "yes" "$(S "ps w | grep '[d]ropbear' | grep -q 'br-lan' && echo yes")"
ck "control page answers on home network" "yes" "$(curl -s -o /dev/null --max-time 15 -w '%{http_code}' http://127.0.0.1:8001/cgi-bin/luci/ | grep -qE '^(200|403)$' && echo yes)"
ck "control page really is listening on all connections" "yes" "$(S "netstat -lnt | grep -qE '0.0.0.0:80 ' && echo yes")"
ck "control page blocked from internet side" "000" "$(curl -s -o /dev/null --max-time 6 -w '%{http_code}' http://127.0.0.1:8002/)"
ck "control page blocked on unassigned connection" "000" "$(curl -s -o /dev/null --max-time 6 -w '%{http_code}' http://127.0.0.1:8003/)"
ck "SSH blocked from internet side" "" "$(timeout 6 nc -w 5 127.0.0.1 2202 </dev/null 2>/dev/null | head -c 20)"
ck "SSH blocked on unassigned connection" "" "$(timeout 6 nc -w 5 127.0.0.1 2203 </dev/null 2>/dev/null | head -c 20)"
echo "     unassigned connection is up: $(S "ip -4 -o addr show eth2 | awk '{print \$4}'"); firewall zone rules naming it: $(S "iptables -S | grep -c eth2")"
S '/etc/init.d/firewall stop >/dev/null 2>&1'; sleep 2
ck "(firewall off) test is meaningful: control page reachable from internet side" "yes" "$(curl -s -o /dev/null --max-time 8 -w '%{http_code}' http://127.0.0.1:8002/ | grep -qE '^[2345]' && echo yes || true)"
ck "(firewall off) SSH still closed on internet side" "" "$(timeout 6 nc -w 5 127.0.0.1 2202 </dev/null 2>/dev/null | head -c 20)"
ck "(firewall off) SSH still closed on unassigned connection" "" "$(timeout 6 nc -w 5 127.0.0.1 2203 </dev/null 2>/dev/null | head -c 20)"
S '/etc/init.d/firewall start >/dev/null 2>&1'; sleep 3
ck "(firewall back on) control page blocked again" "000" "$(curl -s -o /dev/null --max-time 6 -w '%{http_code}' http://127.0.0.1:8002/)"
ck "forced firmware upgrade refused" "yes" "$(S 'echo x > /tmp/x.bin; sysupgrade -F /tmp/x.bin 2>&1 | grep -q disabled && echo yes')"
ck "settings backup still works" "yes" "$(S 'sysupgrade -b /tmp/b.tgz >/dev/null 2>&1; gzip -t /tmp/b.tgz 2>/dev/null && echo yes')"
S 'uci set system.@system[0].hostname=persist-test; uci commit system; echo saved > /etc/persist-test; sync' ; B1=$(S 'cat /proc/sys/kernel/random/boot_id')
echo "##### problems reported by the system"; S 'logread; dmesg' | tr -d '\r' | grep -iE 'not implemented|segfault|unaligned|respawn|crash loop|failed|cannot|error' | grep -viE 'error-free|errors=|no error|ext4.*errors|cfg80211|regulatory|PCI|pci|genirq|hw perfevents|rtc|psci' | sed -E 's/^.{24} //; s/\[ *[0-9.]+\] //; s/\[[0-9]+\]//' | sort | uniq -c | sort -rn | head -25 | cut -c1-170
echo "memory used: $(S "free | awk '/Mem:/{printf \"%d MB\", \$3/1024}'")"
echo "##### restart"; S '(sleep 1; reboot) >/dev/null 2>&1 &' ; sleep 12
for i in $(seq 1 45); do B2=$(S 'cat /proc/sys/kernel/random/boot_id'); [ -n "$B2" ] && [ "$B2" != "$B1" ] && break; sleep 4; done
ck "restarted and came back" "yes" "$([ -n "$B2" ] && [ "$B2" != "$B1" ] && echo yes)"; sleep 12
ck "saved file survived" "saved" "$(S 'cat /etc/persist-test')"; ck "saved setting survived" "persist-test" "$(S 'uci get system.@system[0].hostname')"
ck "still saving to ext4" "ext4" "$(S "mount | awk '\$3==\"/overlay\"{print \$5}'")"
ck "internet side still blocked" "000" "$(curl -s -o /dev/null --max-time 6 -w '%{http_code}' http://127.0.0.1:8002/)"
ck "unassigned connection still blocked" "000" "$(curl -s -o /dev/null --max-time 6 -w '%{http_code}' http://127.0.0.1:8003/)"
echo "kernel panics: $(grep -c 'Kernel panic' serial.log)"; cp serial.log /exp/out/vm-serial.log; kill $QP 2>/dev/null; wait $QP 2>/dev/null
[ $fail = 0 ] && echo "VM TEST: ALL PASSED" || echo "VM TEST: SOME CHECKS FAILED"
[ $fail = 0 ]
