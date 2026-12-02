#!/bin/bash
# VM-only: can the router's modem programs load on our new system, and can old ubus clients talk to the new ubusd?
set -u; cd /b/vm; pkill -x qemu-system-aar 2>/dev/null; sleep 1
command -v patchelf >/dev/null || DEBIAN_FRONTEND=noninteractive apt-get install -y -qq patchelf >/dev/null 2>&1
rm -rf vroot; cp -a root vroot; python3 -I /exp/vendor-load.py /b/vm/vroot || exit 1
cat > vroot/etc/init.d/old-ubus-path <<'E'
#!/bin/sh /etc/rc.common
START=00
boot() { [ -e /var/run/ubus.sock ] || ln -s ubus/ubus.sock /var/run/ubus.sock; }
start() { boot; }
E
chmod 755 vroot/etc/init.d/old-ubus-path; ln -sf ../init.d/old-ubus-path vroot/etc/rc.d/S00old-ubus-path
bash /exp/make-image.sh /b/vm/vroot /b/vm/v.img || exit 1
rm -f v-disk.img; truncate -s 260M v-disk.img; echo "start=2048,size=524288,type=L" | sfdisk -q --label gpt v-disk.img; dd if=v.img of=v-disk.img bs=1M seek=1 conv=notrunc,sparse status=none
qemu-system-aarch64 -machine virt,gic-version=3 -cpu cortex-a55 -smp 4 -m 1024 -nographic -kernel /exp/test-kernel/Image-4.19.190-TEST-ONLY \
 -append "init=/etc/preinit root=/dev/vda1 rootwait console=ttyAMA0 loglevel=4" -drive file=v-disk.img,format=raw,if=none,id=d -device virtio-blk-pci,drive=d \
 -netdev user,id=n0,net=192.168.1.0/24,host=192.168.1.2,dhcpstart=192.168.1.100,hostfwd=tcp:127.0.0.1:2201-192.168.1.1:22 -device virtio-net-pci,netdev=n0 -netdev user,id=n1 -device virtio-net-pci,netdev=n1 -netdev user,id=n2 -device virtio-net-pci,netdev=n2 > v.log 2>&1 </dev/null & QP=$!
S(){ timeout 60 ssh -q -i key -p 2201 -F /dev/null -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o ConnectTimeout=5 -o BatchMode=yes root@127.0.0.1 "$1" 2>/dev/null; }
for i in $(seq 1 30); do [ -n "$(S 'echo up')" ] && break; sleep 3; done; sleep 10
echo "##### loading each program (libraries and functions)"
S 'for f in /opt/telstra/bin/*; do o=$(/lib/ld-musl-aarch64.so.1 --list $f 2>&1); r=$?; e=$(echo "$o" | grep -E "Error|not found|relocating" | head -3 | tr "\n" ";"); echo "$([ $r = 0 ] && [ -z "$e" ] && echo PASS || echo FAIL) $(basename $f): $(echo "$o" | grep -c "/opt/telstra/lib") private libraries ${e}"; done'
echo "##### old ubus tool talking to the new ubusd"
S 'echo "link: $(ls -l /var/run/ubus.sock | sed "s/.* \/var/\/var/")"; echo "objects seen: new tool $(ubus list | wc -l), old tool $(/opt/telstra/bin/old-ubus-test list 2>&1 | wc -l)"; echo "old tool first lines: $(/opt/telstra/bin/old-ubus-test list 2>&1 | head -3 | tr "\n" " ")"; echo "old tool call: $(/opt/telstra/bin/old-ubus-test call system board 2>&1 | grep -E "\"(kernel|version)\"" | tr -d "\t\n")"; echo "new ubusd still healthy: $(ubus call system info >/dev/null 2>&1 && echo yes || echo NO)"'
echo "##### starting mtk_netagent for 6 seconds (no modem here, so errors about the modem are expected)"
S '/opt/telstra/bin/mtk_netagent > /tmp/na.txt 2>&1 & P=$!; sleep 6; echo "running: $(kill -0 $P 2>/dev/null && echo yes || echo no); registered on ubus: $(ubus list | grep -iE "netagent" | tr "\n" " ")[end]"; kill $P 2>/dev/null; head -8 /tmp/na.txt | cut -c1-140; logread | grep -iE "netagent" | tail -4 | cut -c26-170; dmesg | grep -iE "segfault|mtk_netagent.*unhandled" | tail -2'
echo "##### do new programs avoid the old libraries?"
S 'echo "new programs using private libraries: $(for p in /proc/[0-9]*; do case "$(readlink $p/exe)" in /opt/telstra/*) ;; *) grep -l "/opt/telstra" $p/maps 2>/dev/null;; esac; done | wc -l)"'
kill $QP 2>/dev/null; wait $QP 2>/dev/null
