#!/bin/bash
# VM only: power cut right after the critical part (first 17 MiB), and halfway through the rest; then start on the kernel with the router's start check
set -u; IMG=/exp/out/telstra-full4-PRIVATE.img; FIRSTM=17; n=$(grep -n '^truncate -s 0 serial.log' /exp/vmflash.sh | head -1 | cut -d: -f1)
head -n $((n-1)) /exp/vmflash.sh > /tmp/vmcut-lib.sh; set -- a; . /tmp/vmcut-lib.sh; truncate -s 0 serial.log
KC=/exp/test-kernel/Image-4.19.190-TEST-CHECK-ONLY; NS=$(sha256sum "$IMG" | cut -d' ' -f1); [ -s real4.img.gz ] || gzip -9nc "$IMG" > real4.img.gz
E(){ timeout 20 ssh -q -F /dev/null -p 2401 -o PubkeyAuthentication=no -o PreferredAuthentications=none,password -o NumberOfPasswordPrompts=0 -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o ConnectTimeout=5 root@127.0.0.1 "$1" 2>/dev/null </dev/null; }
bootc(){ sed "s#/exp/test-kernel/Image-4.19.190-TEST-ONLY#$KC#" <<<"$(declare -f boot)" > /tmp/bootc.sh; . /tmp/bootc.sh; boot; }
cutat(){ # $1 = text in the flash log to wait for, $2 = extra seconds
	fresh; boot; toram real4.img.gz || exit 1; o0=$(others d.img)
	# VM-only copy of the flasher: it stops right after the chosen step, so the power cut lands exactly there
	python3 -I - "$1" <<'PY' > /tmp/fl-stop.sh
import sys; s=open("/exp/flash/telstra-flash").read(); k=sys.argv[1]
a='\tsay "CRITICAL PART ENDS"\n' if k=="CRITICAL PART ENDS" else None
if a: assert s.count(a)==1; s=s.replace(a,a+'\tsleep 600\n')
else:
    a='\tif [ "$f" -lt "$CUT" ]; then dd if="$1" bs=$B skip=$f count=$((CUT - f)) 2>/dev/null | put $f $((CUT - f))'
    assert s.count(a)==1; s=s.replace(a,'\tif [ "$f" -lt "$CUT" ]; then h=$(( (CUT - f) / 2 )); dd if="$1" bs=$B skip=$f count=$h 2>/dev/null | put $f $h; say "HALFWAY"; sleep 600; dd if="$1" bs=$B skip=$f count=$((CUT - f)) 2>/dev/null | put $f $((CUT - f))')
print(s,end="")
PY
	timeout 60 ssh $O -i key root@127.0.0.1 'cat > /usr/sbin/telstra-flash; chmod 755 /usr/sbin/telstra-flash' < /tmp/fl-stop.sh
	N "setsid telstra-flash write /tmp/new.gz $NS $FIRSTM >/dev/null 2>&1 </dev/null &"
	for i in $(seq 1 120); do N "grep -q '$1' /tmp/flash/log" && break; sleep 1; done; sleep ${2:-0}
	N 'cat /tmp/flash/log' | sed 's/^/   log: /' | cut -c1-140; sync; off; echo "   POWER CUT"
	python3 -I - d.img "$IMG" $FIRSTM <<'PY'
import sys
d=open(sys.argv[1],"rb"); d.seek(1<<20); a=d.read(256<<20); b=open(sys.argv[2],"rb").read(); F=int(sys.argv[3])<<20
print("   on disk: first",sys.argv[3],"MiB are the new image:",a[:F]==b[:F],"| MiB 103-256 are the new image:",a[103<<20:]==b[103<<20:],"| MiB 17-103 already new:",a[F:103<<20]==b[F:103<<20])
PY
	ck "nothing outside the target changed" "$o0" "$(others d.img)"
	truncate -s 0 serial.log; bootc
	for i in $(seq 1 45); do [ "$(E 'awk "\$2==\"/\"{t=\$3} END{print t}" /proc/mounts')" = overlay ] && break; sleep 3; done
	ck "our system starts from storage, settings area mounted read-write" "25.12.7 overlay ext4 rw" "$(E 'echo $(sed -n "s/^DISTRIB_RELEASE=.\(.*\)./\1/p" /etc/openwrt_release) $(awk "\$2==\"/\"{t=\$3} END{print t}" /proc/mounts) $(awk "\$2==\"/overlay\"{print \$3, substr(\$4,1,2)}" /proc/mounts)')"
	ck "the kernel's start check passed, no restart loop" "1 0 1" "$(grep -ac 'VMCHECK: /bin/modem_status exists' serial.log) $(grep -ac 'is missing' serial.log) $(grep -ac 'Booting Linux' serial.log)"
	ck "settings can be saved" ok "$(E 'echo t > /etc/cut-test && sync && cat /etc/cut-test >/dev/null && echo ok')"
	for i in $(seq 1 40); do [ "$(E '[ -e /tmp/bootguard.ok ] && echo ok')" = ok ] && break; sleep 5; done; ck "start marked as successful" ok "$(E '[ -e /tmp/bootguard.ok ] && echo ok')"
	E 'dmesg | grep -iE "EXT4-fs (error|warning)|corrupt|bad (block|inode)" | head -4' | sed 's/^/   kernel: /'
	E sync; sleep 2; off
	python3 -I - d.img "$IMG" <<'PY'
import sys,struct,subprocess
b=open(sys.argv[2],"rb").read(64); U=struct.unpack_from("<Q",b,40)[0]; OFF=(U+65535)//65536*65536
d=open(sys.argv[1],"rb"); d.seek((1<<20)+OFF); open("/tmp/cutfs.img","wb").write(d.read((256<<20)-OFF))
r=subprocess.run(["e2fsck","-fn","/tmp/cutfs.img"],capture_output=True,text=True); print("   settings area check after use: exit",r.returncode,"|",[l for l in r.stdout.splitlines() if l and not l.startswith(("Pass","e2fsck"))][:6])
PY
}
echo "##### A. power cut right after the critical part"; cutat "CRITICAL PART ENDS" 0
echo "##### B. power cut halfway through the rest"; cutat "HALFWAY" 0
echo "panics: $(grep -cE 'Kernel panic|Oops' serial.log)"; [ $fail = 0 ] && echo "POWER CUT TEST: ALL PASSED" || echo "POWER CUT TEST: SOME CHECKS FAILED"
[ $fail = 0 ]
