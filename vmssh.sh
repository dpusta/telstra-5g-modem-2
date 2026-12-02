#!/bin/bash
# VM-only: check SSH login methods and the startup warning, using the already-tested disk
set -u; cd /b/vm; pkill -x qemu-system-aar 2>/dev/null; sleep 1; cp disk.img ssh-disk.img
qemu-system-aarch64 -machine virt,gic-version=3 -cpu cortex-a55 -smp 4 -m 1024 -nographic -kernel /exp/test-kernel/Image-4.19.190-TEST-ONLY \
 -append "init=/etc/preinit root=/dev/vda1 rootwait console=ttyAMA0 loglevel=4" -drive file=ssh-disk.img,format=raw,if=none,id=d -device virtio-blk-pci,drive=d \
 -netdev user,id=n0,net=192.168.1.0/24,host=192.168.1.2,dhcpstart=192.168.1.100,hostfwd=tcp:127.0.0.1:2201-192.168.1.1:22 -device virtio-net-pci,netdev=n0 \
 -netdev user,id=n1,net=10.0.3.0/24,dhcpstart=10.0.3.15 -device virtio-net-pci,netdev=n1 -netdev user,id=n2,net=10.0.4.0/24 -device virtio-net-pci,netdev=n2 > ssh.log 2>&1 </dev/null & QP=$!
S(){ timeout 30 ssh -q -i key -p 2201 -o StrictHostKeyChecking=no -o UserKnownHostsFile=kh -o ConnectTimeout=5 -o BatchMode=yes root@127.0.0.1 "$1" 2>/dev/null; }
for i in $(seq 1 30); do [ -n "$(S 'echo up')" ] && break; sleep 3; done; sleep 10
echo "##### login methods offered (server's own answer)"
timeout 20 ssh -v -p 2201 -F /dev/null -o StrictHostKeyChecking=no -o UserKnownHostsFile=kh -o BatchMode=yes -o IdentitiesOnly=yes -o IdentityFile=/dev/null -o PreferredAuthentications=none,password,keyboard-interactive,publickey -o ConnectTimeout=8 root@127.0.0.1 true 2>&1 </dev/null | grep -E 'Authentications that can continue|Permission denied|No more authentication' 
echo "##### the failed test's exact output"
ssh -p 2201 -F /dev/null -o StrictHostKeyChecking=no -o UserKnownHostsFile=kh -o PubkeyAuthentication=no -o PreferredAuthentications=password,keyboard-interactive -o NumberOfPasswordPrompts=0 -o ConnectTimeout=5 root@127.0.0.1 true 2>&1 </dev/null | cat -A | tail -4 | cut -c1-160
echo "##### dropbear"; S 'ps w | grep "[d]ropbear" | cut -c1-150; echo "listening:"; netstat -lntp | grep ":22 "; echo "log:"; logread | grep dropbear | sed -E "s/^.{24} //" | head -14; echo "lan addresses:"; ip -o addr show br-lan | awk "{print \$3,\$4,\$5,\$6,\$7,\$8}"; echo "settings:"; uci show dropbear; echo "instance:"; ubus call service list "{\"name\":\"dropbear\"}" | jsonfilter -e "@.dropbear.instances.*.command" | head -3; echo "restarts: $(logread | grep -c "Not backgrounding")"'
echo "##### how the startup file picks addresses"; grep -nE 'Interface|DirectInterface|network_get|ipaddr|procd_add_(interface|reload)_trigger|-l |-p ' /b/fin/etc/init.d/dropbear | head -40 | cut -c1-140
kill $QP 2>/dev/null; wait $QP 2>/dev/null
