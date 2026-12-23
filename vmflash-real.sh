#!/bin/bash
# VM only: the flash tool writes the REAL image (not a VM version) over a copy of the original system; then the VM starts from it
set -u; IMG=${1:-/exp/out/telstra-full3-hwnat-PRIVATE.img}; KIMG=${KIMG:-/exp/test-kernel/Image-4.19.190-TEST-ONLY}; n=$(grep -n '^truncate -s 0 serial.log' /exp/vmflash.sh | head -1 | cut -d: -f1)
head -n $((n-1)) /exp/vmflash.sh | sed "s#/exp/test-kernel/Image-4.19.190-TEST-ONLY#\$KIMG#" > /tmp/vmflash-lib.sh; set -- a; . /tmp/vmflash-lib.sh; truncate -s 0 serial.log
NS=$(sha256sum "$IMG" | cut -d' ' -f1); gzip -9nc "$IMG" > real.img.gz; echo "image $NS, packed $(stat -c %s real.img.gz) bytes"
fresh; boot; toram real.img.gz || exit 1
# the "before" state is taken here: the original system has stopped and every disk is locked (it writes its own settings while it starts)
N sync; sleep 2; h0=$(p1 d.img); r0=$(others d.img)
ck "check mode accepts the real image" "RESULT: CHECK OK, nothing was written" "$(fl check $NS)"; ck "check mode wrote nothing" "$h0" "$(p1 d.img)"
ck "write" "RESULT: WRITTEN AND VERIFIED. The new system will start at the next restart" "$(fl write $NS)"
N 'cat /tmp/flash/log' | sed 's/^/   log: /' | cut -c1-150; sync; off
ck "every byte of the partition is the image" "$NS" "$(p1 d.img)"; ck "nothing else on the disk changed" "$r0" "$(others d.img)"
echo "##### start from the flashed image"; truncate -s 0 serial.log; boot
E(){ timeout 20 ssh -q -F /dev/null -p 2401 -o PubkeyAuthentication=no -o PreferredAuthentications=none,password -o NumberOfPasswordPrompts=0 -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o ConnectTimeout=5 root@127.0.0.1 "$1" 2>/dev/null </dev/null; }
for i in $(seq 1 40); do [ "$(E 'echo up')" = up ] && break; sleep 3; done; ck "the flashed system starts and answers" 25.12.7 "$(E 'sed -n "s/^DISTRIB_RELEASE=.\(.*\)./\1/p" /etc/openwrt_release')"
sleep 25; echo "   drivers: listed $(E 'wc -l < /etc/modules.d/10-telstra'), loaded from the list: $(E 'n=0; for m in $(cat /etc/modules.d/10-telstra); do grep -q "^$(echo $m | tr - _) " /proc/modules && n=$((n+1)); done; echo $n')"
echo "   NOT loaded: $(E 'for m in $(cat /etc/modules.d/10-telstra); do grep -q "^$(echo $m | tr - _) " /proc/modules || echo -n "$m "; done')"
echo "NOT TESTABLE IN THE VM: loading the router drivers (loaded here: $(E 'grep -c "^hw_nat " /proc/modules') hw_nat; the test kernel rejects their version label)"
E 'dmesg | grep -iE "hw_nat|hnat|ppe|Unknown symbol|disagrees|failed to (load|insert)|kmodloader" | head -12' | sed 's/^/   kernel: /' | cut -c1-150
ck "only our system partition can be written" vda1 "$(E 'for d in /sys/class/block/vd*; do [ "$(cat $d/ro)" = 0 ] && echo ${d##*/}; done')"
echo "   start record and mode: $(E 'cat /tmp/bootguard* 2>/dev/null | head -c 150' | tr '\n' ' ')"; sync; sleep 2; off
echo "after the first start: $(python3 -I - d.img $NS "$IMG" "$(python3 -I -c "import struct,sys;print(struct.unpack_from(\"<Q\",open(sys.argv[1],\"rb\").read(48),40)[0])" "$IMG")" <<'PY'
import sys
f=open(sys.argv[1],"rb"); f.seek(1<<20); a=f.read(int(sys.argv[4])); g=open(sys.argv[3],"rb").read(int(sys.argv[4])); print("read-only system part unchanged:",a==g)
PY
)"; ck "nothing else on the disk changed by the start" "$r0" "$(others d.img)"
echo "panics: $(grep -cE 'Kernel panic|Oops' serial.log)"; [ $fail = 0 ] && echo "REAL IMAGE FLASH TEST: ALL PASSED" || echo "REAL IMAGE FLASH TEST: SOME CHECKS FAILED"
[ $fail = 0 ]
