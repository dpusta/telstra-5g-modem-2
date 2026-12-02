# shared by the boot guard VM tests (VM only, throwaway key)
set -u; W=/b/vmguard; mkdir -p $W; cd $W; pkill -x qemu-system-aar 2>/dev/null; sleep 1
[ -f key ] || ssh-keygen -q -t ed25519 -N "" -C vm-test-only -f key
mk(){ # name, command that changes the root (its path is in $R)
 R=$(mktemp -d $W/root.XXXXXX)/r; bash /exp/build-full-base.sh $R >/dev/null || exit 1
 install -m 600 key.pub $R/etc/dropbear/authorized_keys; chmod 700 $R/etc/dropbear; echo 10 > $R/etc/bootguard.wait; echo 60 > $R/etc/bootguard.deadline
 printf ". /lib/functions/uci-defaults.sh\nboard_config_update\nucidef_set_interface_lan 'eth0 eth1'\nboard_config_flush\nexit 0\n" > $R/etc/board.d/02_network
 eval "$2"; bash /exp/make-full-image.sh $R $W/$1.part || exit 1
 truncate -s 0 $W/$1.img; truncate -s 300M $W/$1.img; printf 'start=2048,size=524288\nsize=8192\n' | sfdisk -q --label gpt $W/$1.img; dd if=$W/$1.part of=$W/$1.img bs=1M seek=1 conv=notrunc,sparse status=none; truncate -s 0 $W/$1.part; }
boot(){ # image, extra drive option
 qemu-system-aarch64 -machine virt,gic-version=3 -cpu cortex-a55 -smp 4 -m 1600 -nographic -kernel /exp/test-kernel/Image-4.19.190-TEST-ONLY -append "init=/etc/preinit root=/dev/vda1 rootwait console=ttyAMA0 loglevel=7" \
 -drive file=$1,format=raw,if=none,id=d,cache=writethrough${2:-} -device virtio-blk-pci,drive=d -device i6300esb -action watchdog=reset \
 -netdev user,id=n0,restrict=on,net=192.168.1.0/24,host=192.168.1.2,dhcpstart=192.168.1.100,hostfwd=tcp:127.0.0.1:2301-192.168.1.1:22,hostfwd=tcp:127.0.0.1:2380-192.168.1.1:80 -device virtio-net-pci,netdev=n0 \
 -netdev user,id=n1,restrict=on -device virtio-net-pci,netdev=n1 ${3:-} >> $W/serial.log 2>&1 </dev/null & Q=$!; }
off(){ kill -9 $Q 2>/dev/null; wait $Q 2>/dev/null; }
S(){ timeout 25 ssh -q -i $W/key -p 2301 -F /dev/null -o IdentitiesOnly=yes -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o ConnectTimeout=4 -o BatchMode=yes root@127.0.0.1 "$1" 2>/dev/null </dev/null; }
mode(){ S 'if [ "$(cat /etc/telstra-mode 2>/dev/null)" = rescue ]; then echo rescue; else awk "\$2==\"/\"{t=\$3} END{print t==\"overlay\"?\"main\":t}" /proc/mounts; fi'; }
waitmode(){ for i in $(seq 1 ${2:-30}); do [ "$(mode)" = "$1" ] && return 0; sleep 2; done; return 1; }
rec(){ python3 -I - "$1" <<'PY'
import sys,struct
f=open(sys.argv[1],"rb"); b=1<<20; f.seek(b); u=struct.unpack_from("<Q",f.read(96),40)[0]; off=(u+65535)//65536*65536
r=[]
for o in (off-16384,off-8192):
    f.seek(b+o); x=f.read(11).decode("latin1"); r.append(x.split()[1] if x.startswith("TGUARD1 ") and len(x.split())==3 and x.split()[1].isdigit() and int(x.split()[1])+int(x.split()[2])==9 else "bad")
print(*r)
PY
}
setrec(){ python3 -I - "$1" "$2" "$3" <<'PY'
import sys,struct
f=open(sys.argv[1],"r+b"); b=1<<20; f.seek(b); u=struct.unpack_from("<Q",f.read(96),40)[0]; off=(u+65535)//65536*65536
for o,v in ((off-16384,sys.argv[2]),(off-8192,sys.argv[3])):
    f.seek(b+o); f.write((b"\xa5"*4096) if v=="bad" else f"TGUARD1 {v} {9-int(v)}".ljust(4096).encode())
PY
}
fail=0; ck(){ if [ "$2" = "$3" ]; then echo "PASS $1"; else echo "FAIL $1 (wanted '$2', got '$(echo "$3" | tr '\n' ' ' | head -c 150)')"; fail=1; fi; }
