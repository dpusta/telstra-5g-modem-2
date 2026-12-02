#!/bin/bash
# Trial start of slot A (A/B "try boot"), run from a Mac. Slot B stays the fallback.
#   usage: slotA-trial-mac.sh <raw image for rootfs_a> [prepare|trial|observe|back]   TRIES=1..3 for trial     DRYRUN=1: checks + upload only
#   prepare: write the image to rootfs_a (p28) and verify it (slot B and misc untouched)
#   trial:   set misc like the SDK's own "set_bootctrl a" (A: priority 15, TRIES tries (default 3), success 0, byte 11 = 0;
#            B unchanged but priority 14), restart, and check that the router runs from p28 (bootslot=a)
#   observe: restart WITHOUT touching misc and report which slot started and the record (shows the try counting/fallback)
#   kernel:  BOOT=<signed boot image + .sha256> : write it to boot_a (p26) only, if boot_a still holds the original (= boot_b)
#            or already this image; verify by reading back. kernel-restore: copy boot_b (p39) into boot_a again
#   kernel-b: BOOT=<image proven on slot A> ORIG=<original boot_b + .sha256>: put that kernel into boot_b with slot A
#            (same kernel, proven) as the fallback: misc first set to B on trial (B 15/3/0, A 14/2/1), then boot_b written and
#            verified (original written back on failure), restart; if B runs the new kernel and is healthy, the original
#            record (B successful) is written back
#   back:    write the original misc bytes (A 0e 02 01 01, B 0f 02 01 01), restart, and check it runs from p41 again
# Record at misc 0x800 (preloader code, both preloaders): magic "\0AB0", 4 bytes, then per slot (A at +8, B at +12):
# priority, tries, success, (byte read by no slot function). success=1: no counting. Normal start with success=0: tries>0 ->
# tries-1; tries=0 -> that slot gets priority 0, the other 15, and the preloader switches. Crash restarts count as abnormal
# (no counting); a power cycle is always a normal start.
set -u; I=$1; STEP=${2:-prepare}; R=192.168.1.1; OUT=$(dirname "$I")/slotA-results-$(date +%Y%m%d-%H%M%S); mkdir -p "$OUT"
say(){ echo "[$(date +%H:%M:%S)] $*" | tee -a "$OUT/summary.txt"; }; stop(){ say "STOPPED: $*"; exit 1; }
S(){ timeout ${T:-120} ssh -q -F /dev/null -o PubkeyAuthentication=no -o PreferredAuthentications=none -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o ConnectTimeout=6 root@$R "$@" 2>/dev/null; }
TRIES=${TRIES:-3}; case $TRIES in 1|2|3) ;; *) echo "TRIES must be 1-3"; exit 1;; esac
slot(){ printf '%02x%02x%02x%02x' "$1" "$2" "$3" "$4"; }   # priority tries success byte11
SLOTS_ORIG=$(slot 14 2 1 1)$(slot 15 2 1 1); SLOTS_TRY=$(slot 15 $TRIES 0 0)$(slot 14 2 1 1)
MISC_ORIG=0041423000000000$SLOTS_ORIG; MISC_TRY=0041423000000000$SLOTS_TRY
[ "$(echo $SLOTS_TRY | cut -c5-6)" = 00 ] && [ "$(echo $SLOTS_TRY | cut -c1-2)" = 0f ] || { echo "internal: trial record wrong: $SLOTS_TRY"; exit 1; }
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
	setmisc $SLOTS_TRY $MISC_TRY || { setmisc $SLOTS_ORIG $MISC_ORIG && stop "misc did not verify; the original was written back" || stop "MISC IS WRONG: $(misc). DO NOT RESTART; ask for help"; }
	say "misc set for a trial of slot A ($TRIES tries, success 0): $(misc)"
	say "RESTARTING into slot A. Wi-Fi and internet drop for a few minutes. Do not unplug unless told."
	S 'sync; (sleep 1; reboot) >/dev/null 2>&1 </dev/null &' </dev/null
	waitdown && say "router went down" || say "NOTE: router never went down"
	if waitup 120; then st=$(state); say "router answers: $st; misc now: $(misc)"
		echo "$st" | grep -q "bootslot=a root=/dev/mmcblk0p28" && say "PASS RUNNING FROM SLOT A" || say "NOTE: not running from slot A (the preloader may have chosen B)"
	else say "NO ANSWER for 10 minutes. Wait 10 more minutes (the start guard restarts an unhealthy system), then power-cycle the router up to 3 times, waiting 3 minutes each time: after 3 counted starts it returns to slot B by itself."; exit 1; fi;;
observe)
	say "misc before: $(misc); restarting WITHOUT changing misc"
	S 'sync; (sleep 1; reboot) >/dev/null 2>&1 </dev/null &' </dev/null; waitdown; waitup 120 || stop "no answer after the restart"
	st=$(state); say "router answers: $st; misc now: $(misc)"
	say "preloader: $(S 'grep -E "\[AB\]" /proc/pl_lk | tr "\n" " "' </dev/null)";;
kernel)
	B=${BOOT:-}; BH=$(cat "$B.sha256" 2>/dev/null); [ ${#BH} = 64 ] && [ "$(shasum -a 256 "$B" | cut -d' ' -f1)" = "$BH" ] || stop "BOOT image or its .sha256 missing or wrong"
	echo "$st" | grep -q "bootslot=b root=/dev/mmcblk0p41" || stop "not running from slot B"
	pre=$(S 'echo "$(sed -n s/^PARTNAME=//p /sys/class/block/mmcblk0p26/uevent) $(blockdev --getsize64 /dev/mmcblk0p26) $(sed -n s/^PARTNAME=//p /sys/class/block/mmcblk0p39/uevent)"' </dev/null)
	[ "$pre" = "boot_a 33554432 boot_b" ] || stop "unexpected partitions: $pre"
	cur=$(S 'echo "$(dd if=/dev/mmcblk0p26 bs=1M 2>/dev/null | sha256sum | cut -c1-64) $(dd if=/dev/mmcblk0p39 bs=1M 2>/dev/null | sha256sum | cut -c1-64)"' </dev/null)
	set -- $cur; [ "$1" = "$2" ] || [ "$1" = "$BH" ] || stop "boot_a holds something unexpected ($1)"
	gzip -9nc "$B" | S 'cat > /tmp/boot_a.img.gz'; [ "$(S 'zcat /tmp/boot_a.img.gz | sha256sum | cut -d" " -f1' </dev/null)" = "$BH" ] || stop "upload did not verify"
	say "checks passed: on slot B, p26 is boot_a (32 MiB), boot_a = boot_b (original) or this image; new image uploaded and verified"
	[ -n "${DRYRUN:-}" ] && { S 'rm -f /tmp/boot_a.img.gz' </dev/null; say "DRY RUN: nothing written"; exit 0; }
	T=300 S "blockdev --setrw /dev/mmcblk0p26 && zcat /tmp/boot_a.img.gz | dd of=/dev/mmcblk0p26 bs=1M oflag=direct conv=fsync 2>/dev/null; sync; r=\$(dd if=/dev/mmcblk0p26 bs=1M iflag=direct 2>/dev/null | sha256sum | cut -d' ' -f1); blockdev --setro /dev/mmcblk0p26; rm -f /tmp/boot_a.img.gz; [ \"\$r\" = $BH ] && echo VERIFIED" </dev/null | grep -q VERIFIED && say "PASS boot_a written and verified (boot_b, misc and slot B untouched)" || stop "boot_a did not verify: run kernel-restore";;
kernel-b)
	B=${BOOT:-}; BH=$(cat "$B.sha256" 2>/dev/null); [ ${#BH} = 64 ] && [ "$(shasum -a 256 "$B" | cut -d' ' -f1)" = "$BH" ] || stop "BOOT image or its .sha256 missing or wrong"
	O=${ORIG:-}; OH=$(cat "$O.sha256" 2>/dev/null); [ ${#OH} = 64 ] && [ "$(shasum -a 256 "$O" | cut -d' ' -f1)" = "$OH" ] || stop "ORIG image or its .sha256 missing or wrong"
	echo "$st" | grep -q "bootslot=b root=/dev/mmcblk0p41" || stop "not running from slot B"
	[ "$(misc)" = $MISC_ORIG ] || stop "misc is not the expected original record: $(misc)"
	pre=$(S 'echo "$(sed -n s/^PARTNAME=//p /sys/class/block/mmcblk0p26/uevent) $(sed -n s/^PARTNAME=//p /sys/class/block/mmcblk0p39/uevent) $(blockdev --getsize64 /dev/mmcblk0p39)"' </dev/null)
	[ "$pre" = "boot_a boot_b 33554432" ] || stop "unexpected partitions: $pre"
	cur=$(S 'echo "$(dd if=/dev/mmcblk0p26 bs=1M 2>/dev/null | sha256sum | cut -c1-64) $(dd if=/dev/mmcblk0p39 bs=1M 2>/dev/null | sha256sum | cut -c1-64)"' </dev/null)
	set -- $cur; [ "$1" = "$BH" ] || stop "boot_a does not hold the proven kernel image ($1)"; [ "$2" = "$OH" ] || [ "$2" = "$BH" ] || stop "boot_b holds something unexpected ($2)"
	gzip -9nc "$B" | S 'cat > /tmp/boot_new.img.gz'; gzip -9nc "$O" | S 'cat > /tmp/boot_orig.img.gz'
	[ "$(S 'echo $(zcat /tmp/boot_new.img.gz | sha256sum | cut -c1-64) $(zcat /tmp/boot_orig.img.gz | sha256sum | cut -c1-64)' </dev/null)" = "$BH $OH" ] || stop "upload did not verify"
	say "checks passed: on slot B, original misc, boot_a = the proven kernel image, boot_b = original; both images uploaded and verified"
	[ -n "${DRYRUN:-}" ] && { S 'rm -f /tmp/boot_new.img.gz /tmp/boot_orig.img.gz' </dev/null; say "DRY RUN: nothing written"; exit 0; }
	SLOTS_BT=$(slot 14 2 1 1)$(slot 15 3 0 0)
	setmisc $SLOTS_BT 0041423000000000$SLOTS_BT || { setmisc $SLOTS_ORIG $MISC_ORIG && stop "misc did not verify; the original was written back" || stop "MISC IS WRONG: $(misc). DO NOT RESTART; ask for help"; }
	say "misc set: B on trial (3 tries), A (proven) as fallback: $(misc)"
	wr(){ T=300 S "blockdev --setrw /dev/mmcblk0p39 && zcat /tmp/$1 | dd of=/dev/mmcblk0p39 bs=1M oflag=direct conv=fsync 2>/dev/null; sync; r=\$(dd if=/dev/mmcblk0p39 bs=1M iflag=direct 2>/dev/null | sha256sum | cut -d' ' -f1); blockdev --setro /dev/mmcblk0p39; [ \"\$r\" = $2 ] && echo VERIFIED" </dev/null | grep -q VERIFIED; }
	if ! wr boot_new.img.gz $BH; then
		wr boot_orig.img.gz $OH && setmisc $SLOTS_ORIG $MISC_ORIG && stop "boot_b did not verify; original boot_b and misc written back" || stop "boot_b AND its restore did not verify. DO NOT RESTART; ask for help"
	fi
	S 'rm -f /tmp/boot_new.img.gz /tmp/boot_orig.img.gz' </dev/null
	say "PASS boot_b written and verified; RESTARTING onto slot B with the new kernel. Do not unplug unless told."
	S 'sync; (sleep 1; reboot) >/dev/null 2>&1 </dev/null &' </dev/null; waitdown && say "router went down"
	waitup 120 || { say "NO ANSWER for 10 minutes. Wait 10 more minutes, then power-cycle up to 3 times, 3 minutes apart: after 3 counted starts it falls back to slot A (same kernel, proven)."; exit 1; }
	st=$(state); kv=$(S 'cut -d"(" -f2 /proc/version | cut -d")" -f1' </dev/null); say "router answers: $st; kernel built by $kv; misc now: $(misc)"
	echo "$st" | grep -q "bootslot=b root=/dev/mmcblk0p41" || stop "not on slot B (fallback to A happened?): record left as is"
	[ "$kv" = "ubuntu@ubuntu" ] || stop "slot B does not run the new kernel"
	ok=0; for i in $(seq 1 30); do h=$(S 'echo "$(wc -l < /proc/modules) $(ping -c1 -W2 1.1.1.1 >/dev/null 2>&1 && echo net)"' </dev/null); [ "$h" = "52 net" ] && { ok=1; break; }; sleep 5; done
	[ $ok = 1 ] || stop "health check failed (modules/internet: $h); slot B stays on trial, not marked successful"
	say "PASS slot B healthy with the new kernel (52 drivers, internet)"
	setmisc $SLOTS_ORIG $MISC_ORIG || stop "final misc did not verify: $(misc)"
	say "PASS original record written back (B successful, A 14/2/1): $(misc)";;
kernel-restore)
	H2=$(S 'dd if=/dev/mmcblk0p39 bs=1M 2>/dev/null | sha256sum | cut -c1-64' </dev/null); [ ${#H2} = 64 ] || stop "cannot read boot_b"
	T=300 S "blockdev --setrw /dev/mmcblk0p26 && dd if=/dev/mmcblk0p39 of=/dev/mmcblk0p26 bs=1M conv=fsync 2>/dev/null; sync; r=\$(dd if=/dev/mmcblk0p26 bs=1M iflag=direct 2>/dev/null | sha256sum | cut -d' ' -f1); blockdev --setro /dev/mmcblk0p26; [ \"\$r\" = $H2 ] && echo VERIFIED" </dev/null | grep -q VERIFIED && say "PASS boot_a = boot_b again" || stop "boot_a restore did not verify";;
back)
	echo "$st" | grep -q "bootslot=a" || say "NOTE: not on slot A right now"
	setmisc $SLOTS_ORIG $MISC_ORIG || stop "misc did not verify: $(misc)"
	say "original misc written back: $(misc); restarting into slot B"
	S 'sync; (sleep 1; reboot) >/dev/null 2>&1 </dev/null &' </dev/null; waitdown; waitup 120 || stop "no answer after the restart"
	st=$(state); say "router answers: $st; misc now: $(misc)"
	echo "$st" | grep -q "bootslot=b root=/dev/mmcblk0p41" && say "PASS BACK ON SLOT B" || say "FAIL not on slot B";;
esac
