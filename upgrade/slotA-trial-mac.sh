#!/bin/bash
# Trial start of slot A (A/B "try boot"), run from a Mac. Slot B stays the fallback.
#   usage: slotA-trial-mac.sh <raw image for rootfs_a> [prepare|trial|back]     DRYRUN=1: checks + upload only
#   prepare: write the image to rootfs_a (p28) and verify it (slot B and misc untouched)
#   trial:   set misc so slot A is tried (A: priority 15, 3 tries, not successful; B: priority 14, successful), restart,
#            and check that the router runs from p28 (bootslot=a)
#   back:    write the original misc bytes (A 0e 02 01 01, B 0f 02 01 01), restart, and check it runs from p41 again
# If slot A never answers: every normal start uses one of its 3 tries (our start guard restarts an unhealthy system after
# 10 minutes; power cycles count too); after the third the preloader returns to slot B by itself.
set -u; I=$1; STEP=${2:-prepare}; R=192.168.1.1; OUT=$(dirname "$I")/slotA-results-$(date +%Y%m%d-%H%M%S); mkdir -p "$OUT"
say(){ echo "[$(date +%H:%M:%S)] $*" | tee -a "$OUT/summary.txt"; }; stop(){ say "STOPPED: $*"; exit 1; }
S(){ timeout ${T:-120} ssh -q -F /dev/null -o PubkeyAuthentication=no -o PreferredAuthentications=none -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o ConnectTimeout=6 root@$R "$@" 2>/dev/null; }
MISC_ORIG=00414230000000000e0201010f020101; MISC_TRY=00414230000000000f0301000e020101
state(){ S 'echo "$(tr " " "\n" < /proc/cmdline | grep -E "^(root|bootslot)=" | sort | tr "\n" " ")$(cat /etc/telstra-image 2>/dev/null)"' </dev/null; }
misc(){ S 'dd if=/dev/mmcblk0p1 bs=1 skip=2048 count=16 2>/dev/null | hexdump -v -e "1/1 \"%02x\""' </dev/null; }
setmisc(){ # $1 = the 8 slot bytes in hex, $2 = expected 16-byte record after writing. The bytes are built in a file and
	# checked before anything is written (BusyBox printf stops at a zero byte, so zeros come from /dev/zero)
	S "rm -f /tmp/slot.bin; for b in \$(echo $1 | sed 's/../& /g'); do if [ \$b = 00 ]; then dd if=/dev/zero bs=1 count=1 2>/dev/null; else printf \"\\\\\$(printf %o 0x\$b)\"; fi; done > /tmp/slot.bin; [ \"\$(hexdump -v -e '1/1 \"%02x\"' /tmp/slot.bin)\" = $1 ] && [ \$(wc -c < /tmp/slot.bin) = 8 ] && blockdev --setrw /dev/mmcblk0p1 && dd if=/tmp/slot.bin of=/dev/mmcblk0p1 bs=1 seek=2056 count=8 conv=notrunc,fsync 2>/dev/null; sync; blockdev --setro /dev/mmcblk0p1; rm -f /tmp/slot.bin" </dev/null
	[ "$(misc)" = "$2" ]; }
waitdown(){ for i in $(seq 1 90); do ping -c 1 -W 1000 $R >/dev/null 2>&1 || return 0; sleep 2; done; return 1; }
waitup(){ for i in $(seq 1 ${1:-120}); do [ "$(S 'echo up' </dev/null)" = up ] && return 0; sleep 5; done; return 1; }
H=$(cat "$I.sha256" 2>/dev/null); [ ${#H} = 64 ] && [ "$(shasum -a 256 "$I" | cut -d' ' -f1)" = "$H" ] || stop "image or its .sha256 missing or wrong"
st=$(state); say "router now: $st"
case $STEP in
prepare)
	pre=$(S 'echo "$(sed -n s/^PARTNAME=//p /sys/class/block/mmcblk0p28/uevent) $(blockdev --getsize64 /dev/mmcblk0p28) $(sed -n s/^PARTNAME=//p /sys/class/block/mmcblk0p1/uevent)"' </dev/null)
	[ "$pre" = "rootfs_a 268435456 misc" ] || stop "unexpected partitions: $pre"
	echo "$st" | grep -q "bootslot=b root=/dev/mmcblk0p41" || stop "not running from slot B"
	[ "$(misc)" = $MISC_ORIG ] || stop "misc is not the expected original record: $(misc)"
	gzip -9nc "$I" | S 'cat > /tmp/slotA.img.gz' ; [ "$(S 'zcat /tmp/slotA.img.gz | sha256sum | cut -d" " -f1' </dev/null)" = "$H" ] || stop "upload did not verify"
	say "checks passed: running from B, p28 is rootfs_a (256 MiB), misc is the original record; image uploaded and verified"
	[ -n "${DRYRUN:-}" ] && { S 'rm -f /tmp/slotA.img.gz' </dev/null; say "DRY RUN: nothing written"; exit 0; }
	T=600 S "blockdev --setrw /dev/mmcblk0p28 && zcat /tmp/slotA.img.gz | dd of=/dev/mmcblk0p28 bs=1M oflag=direct conv=fsync 2>/dev/null; sync; r=\$(dd if=/dev/mmcblk0p28 bs=1M count=256 iflag=direct 2>/dev/null | sha256sum | cut -d' ' -f1); blockdev --setro /dev/mmcblk0p28; rm -f /tmp/slotA.img.gz; [ \"\$r\" = $H ] && echo VERIFIED" </dev/null | grep -q VERIFIED && say "PASS rootfs_a written and verified (slot B and misc untouched)" || stop "rootfs_a did not verify";;
trial)
	echo "$st" | grep -q "bootslot=b root=/dev/mmcblk0p41" || stop "not running from slot B"
	[ "$(misc)" = $MISC_ORIG ] || stop "misc is not the expected original record: $(misc)"
	[ "$(S 'dd if=/dev/mmcblk0p28 bs=1M count=256 2>/dev/null | sha256sum | cut -d" " -f1' </dev/null)" = "$H" ] || stop "rootfs_a does not hold the prepared image; run prepare first"
	setmisc 0f0301000e020101 $MISC_TRY || { setmisc 0e0201010f020101 $MISC_ORIG && stop "misc did not verify; the original was written back" || stop "MISC IS WRONG: $(misc). DO NOT RESTART; ask for help"; }
	say "misc set for one trial of slot A: $(misc)"
	say "RESTARTING into slot A. Wi-Fi and internet drop for a few minutes. Do not unplug unless told."
	S 'sync; (sleep 1; reboot) >/dev/null 2>&1 </dev/null &' </dev/null
	waitdown && say "router went down" || say "NOTE: router never went down"
	if waitup 120; then st=$(state); say "router answers: $st; misc now: $(misc)"
		echo "$st" | grep -q "bootslot=a root=/dev/mmcblk0p28" && say "PASS RUNNING FROM SLOT A" || say "NOTE: not running from slot A (the preloader may have chosen B)"
	else say "NO ANSWER for 10 minutes. Wait 10 more minutes (the start guard restarts an unhealthy system), then power-cycle the router up to 3 times, waiting 3 minutes each time: after 3 counted starts it returns to slot B by itself."; exit 1; fi;;
back)
	echo "$st" | grep -q "bootslot=a" || say "NOTE: not on slot A right now"
	setmisc 0e0201010f020101 $MISC_ORIG || stop "misc did not verify: $(misc)"
	say "original misc written back: $(misc); restarting into slot B"
	S 'sync; (sleep 1; reboot) >/dev/null 2>&1 </dev/null &' </dev/null; waitdown; waitup 120 || stop "no answer after the restart"
	st=$(state); say "router answers: $st; misc now: $(misc)"
	echo "$st" | grep -q "bootslot=b root=/dev/mmcblk0p41" && say "PASS BACK ON SLOT B" || say "FAIL not on slot B";;
esac
