#!/bin/bash
# Trial start of slot A (A/B "try boot"), run from a Mac or Linux PC. Slot B stays the fallback.
#   usage: slotA-trial-mac.sh <raw image for rootfs_a> [prepare|trial|observe|back|to-a|live|...]   TRIES=1..3 (default 3; 1 for live, owrt, to-a, b-*)   DRYRUN=1: checks + upload only
#   prepare: write the image to rootfs_a (p28) and verify it (slot B and misc untouched)
#   trial:   set misc like the SDK's own "set_bootctrl a" (A: priority 15, TRIES tries (default 3), success 0, byte 11 = 0;
#            B unchanged but priority 14), restart, and check that the router runs from p28 (bootslot=a)
#   observe: restart WITHOUT touching misc and report which slot started and the record (shows the try counting/fallback)
#   kernel:  BOOT=<signed boot image + .sha256> : write it to boot_a (p26) only, if boot_a still holds the original (= boot_b)
#            or already this image; verify by reading back. kernel-restore: copy boot_b (p39) into boot_a again
#            (from slot B only)
#   kernel-b: BOOT=<image proven on slot A> ORIG=<original boot_b + .sha256>: put that kernel into boot_b with slot A
#            (same kernel, proven) as the fallback: misc first set to B on trial (B 15/3/0, A 14/2/1), then boot_b written and
#            verified (original written back on failure), restart; if B runs the new kernel and is healthy, the original
#            record (B successful) is written back
#   pstore:  read-only: copy /sys/fs/pstore (the kernel log of the previous start, kept in LK's ramoops region across a
#            warm restart) into the results folder. For a kernel that has no network of its own (kernel-port/ bring-up):
#            kernel (BOOT=its boot image), TRIES=1 trial (it restarts itself after 10 minutes; the preloader then falls
#            back to B), pstore, back, kernel-restore
#   back:    write the original misc bytes (A 0e 02 01 01, B 0f 02 01 01), restart, and check it runs from p41 again
# For a router that runs from slot A and keeps it (slot B gets the new system, slot A stays the fallback):
#   b-install: BOOT=<slot B image or shared image with LK_SLOT_ROOT=1>: save boot_b and rootfs_b on this computer, switch slot B
#            off in misc, write both and verify them. Nothing of slot A is written and the router does not restart
#   b-trial: one counted try of slot B with slot A (successful) as the fallback, restart, report
#   b-commit: on slot B, after its start guard confirmed a healthy start: mark slot B successful, slot A stays the fallback
#   b-back:  from slot B: make slot A the first choice again and restart into it
#   b-restore: BOOT=old-boot_b-PRIVATE.img, image old-rootfs_b-PRIVATE.img from b-install's results folder: write them back
#            from slot A, and slot B's part of the slot record too (old-record-b.txt there)
#   b-test:  prove the fallback without writing any system: one counted start of whatever slot B holds now, a second
#            restart, and the router must be back on slot A by itself. Then the record from before is written back
#   SSH_AUTH=password asks for the router's password; an image of "-" means no image, for the steps that write none
#   SSH_AUTH_B: how to log in to slot B (b-trial: default no password, as a fresh OpenWrt; b-test: default SSH_AUTH)
# Record at misc 0x800 (preloader code, both preloaders): magic "\0AB0", 4 bytes, then per slot (A at +8, B at +12):
# priority, tries, success, (byte read by no slot function). success=1: no counting. Normal start with success=0: tries>0 ->
# tries-1; tries=0 -> that slot gets priority 0, the other 15, and the preloader switches. Crash restarts count as abnormal
# (no counting); a power cycle is always a normal start.
set -u; I=$1; STEP=${2:-prepare}; R=192.168.1.1; OUT=$(dirname "$I")/slotA-results-$(date +%Y%m%d-%H%M%S); mkdir -p "$OUT"
say(){ echo "[$(date +%H:%M:%S)] $*" | tee -a "$OUT/summary.txt"; }; stop(){ say "STOPPED: $*"; exit 1; }
# SSH_AUTH: how to log in (default: no password, as a fresh OpenWrt); e.g. SSH_AUTH="-i ~/.ssh/router_key" for a key
# SSH_AUTH=password: ask for it. One connection is kept open, so it is asked once, and again after each restart
perl_timeout(){ timeout(){ perl -e 'alarm shift; exec @ARGV' "$@"; }; }
ssh_auth(){ # sets SSH_AUTH from $1
	SSH_AUTH=$1; [ "$1" = password ] || return 0
	perl_timeout	# the real one puts ssh in the background, where it cannot ask for anything
	[ -n "${MUX:-}" ] || { MUX=$(mktemp -d /tmp/slot-ssh.XXXXXX) || exit 1; trap 'for c in "$MUX"/*; do [ -S "$c" ] && ssh -F /dev/null -o ControlPath="$c" -O exit x 2>/dev/null; done; rm -rf "$MUX"' EXIT; }
	SSH_AUTH="-o PubkeyAuthentication=no -o PreferredAuthentications=password,keyboard-interactive -o ControlMaster=auto -o ControlPersist=yes -o ControlPath=$MUX/%C -o ServerAliveInterval=5 -o ServerAliveCountMax=2"; }
ssh_auth "${SSH_AUTH:-}"
# older macOS has no timeout
command -v timeout >/dev/null || perl_timeout
# the stock system's SSH server only has an ssh-rsa host key
S(){ timeout ${T:-120} ssh -q -F /dev/null ${SSH_AUTH:--o PubkeyAuthentication=no -o PreferredAuthentications=none} -o HostKeyAlgorithms=+ssh-rsa -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o ConnectTimeout=6 root@$R "$@" 2>/dev/null; }
# live, owrt, to-a and the slot B steps restart by themselves: one counted try, unless TRIES says otherwise
case $STEP in live|owrt|to-a|b-*) TRIES=${TRIES:-1};; *) TRIES=${TRIES:-3};; esac; case $TRIES in 1|2|3) ;; *) echo "TRIES must be 1-3"; exit 1;; esac
slot(){ printf '%02x%02x%02x%02x' "$1" "$2" "$3" "$4"; }   # priority tries success byte11
SLOTS_ORIG=$(slot 14 2 1 1)$(slot 15 2 1 1); SLOTS_TRY=$(slot 15 $TRIES 0 0)$(slot 14 2 1 1)
MISC_ORIG=0041423000000000$SLOTS_ORIG; MISC_TRY=0041423000000000$SLOTS_TRY
# the record a finished one-try trial leaves behind (A used up: 00 00 00 00, B normal): a new trial may start from it
MISC_FALLBACK=0041423000000000000000000f020101
[ "$(echo $SLOTS_TRY | cut -c5-6)" = 00 ] && [ "$(echo $SLOTS_TRY | cut -c1-2)" = 0f ] || { echo "internal: trial record wrong: $SLOTS_TRY"; exit 1; }
state(){ S 'echo "$(tr " " "\n" < /proc/cmdline | grep -E "^(root|bootslot)=" | sort | tr "\n" " ")$(cat /etc/telstra-image 2>/dev/null)"' </dev/null; }
# read from the storage itself, not from memory (dd without iflag: the old system)
misc(){ S 'D=""; dd if=/dev/mmcblk0p1 of=/dev/null bs=4096 count=1 iflag=direct 2>/dev/null && D=iflag=direct; dd if=/dev/mmcblk0p1 bs=4096 count=1 $D 2>/dev/null | dd bs=1 skip=2048 count=16 2>/dev/null | hexdump -v -e "1/1 \"%02x\""' </dev/null; }
setmisc(){ # $1 = the 8 slot bytes in hex, $2 = expected 16-byte record after writing. The bytes are built in a file and
	# checked before anything is written (BusyBox printf stops at a zero byte, so zeros come from /dev/zero). Only the
	# partition named misc, and only if it holds a slot record already
	S "[ \"\$(sed -n s/^PARTNAME=//p /sys/class/block/mmcblk0p1/uevent)\" = misc ] && [ \"\$(dd if=/dev/mmcblk0p1 bs=1 skip=2048 count=8 2>/dev/null | hexdump -v -e '1/1 \"%02x\"')\" = 0041423000000000 ] || exit 1; w=1; rm -f /tmp/slot.bin; for b in \$(echo $1 | sed 's/../& /g'); do if [ \$b = 00 ]; then dd if=/dev/zero bs=1 count=1 2>/dev/null; else printf \"\\\\\$(printf %o 0x\$b)\"; fi; done > /tmp/slot.bin; [ \"\$(hexdump -v -e '1/1 \"%02x\"' /tmp/slot.bin)\" = $1 ] && [ \$(wc -c < /tmp/slot.bin) = 8 ] && (command -v blockdev >/dev/null && blockdev --setrw /dev/mmcblk0p1 || true) && [ \"\$(cat /sys/class/block/mmcblk0p1/ro)\" = 0 ] && dd if=/tmp/slot.bin of=/dev/mmcblk0p1 bs=1 seek=2056 count=8 conv=notrunc,fsync 2>/dev/null && w=0; sync; (command -v blockdev >/dev/null && blockdev --setro /dev/mmcblk0p1 || true); rm -f /tmp/slot.bin; exit \$w" </dev/null || return 1
	[ "$(misc)" = "$2" ]; }
commit_a(){ # marks the running slot A successful (B stays the valid fallback); only from a slot-A trial record
	m=$(misc); case "$m" in 00414230000000000f0[0-3]00000e020101) ;; *) stop "misc is not a slot-A trial record: $m";; esac	# 0-3 tries left
	SLOTS_COMMIT=$(slot 15 2 1 1)$(slot 14 2 1 1)
	setmisc $SLOTS_COMMIT 0041423000000000$SLOTS_COMMIT || stop "misc did not verify: $(misc) (DO NOT RESTART; ask for help)"; }
PW=1000; [ "$(uname)" = Darwin ] || PW=1	# ping -W: milliseconds on a Mac, seconds on Linux
# --- slot B steps. Slot A must be first in line and successful; slot B off, or behind it. Sets m (the record) and KEEP
# (slot A's tries, success and last byte, which stay as they are)
need_a(){
	echo "$st" | grep -q "bootslot=a root=/dev/mmcblk0p28" || stop "not running from slot A: $st"
	m=$(misc); case "$m" in 00414230000000000f0[1-3]010[01]00000000|00414230000000000f0[1-3]010[01]0e0[0-3]0[01]0[01]) ;; *) stop "slot A is not first in line and marked successful: $m. Nothing written";; esac
	KEEP=${m:18:6}; }
putmisc(){ setmisc $1 0041423000000000$1 && return 0	# $1 = the 8 slot bytes; on failure the record m goes back
	setmisc ${m:16} $m && stop "misc did not verify; the previous record was written back" || stop "MISC IS WRONG: $(misc). DO NOT RESTART; ask for help"; }
restart(){ S 'sync; (sleep 1; reboot) >/dev/null 2>&1 </dev/null &' </dev/null; waitdown && say "router went down" || say "NOTE: router never went down"; }
b_parts(){ # the partitions are the expected ones, and nothing of slot B is in use
	pre=$(S 'for p in 26 28 39 41 1; do printf "%s %s " "$(sed -n s/^PARTNAME=//p /sys/class/block/mmcblk0p$p/uevent)" $(( $(cat /sys/class/block/mmcblk0p$p/size) * 512 )); done' </dev/null)
	[ "$pre" = "boot_a 33554432 rootfs_a 268435456 boot_b 33554432 rootfs_b 268435456 misc 524288 " ] || stop "unexpected partitions: $pre"
	# the stock system can mount the other slot's system partition by itself
	used=$(S '[ -r /proc/mounts ] || echo unknown; { cat /proc/mounts; cat /sys/block/loop*/loop/backing_file; } 2>/dev/null | grep -E "mmcblk0p(39|41)( |$)"; echo checked' </dev/null)
	[ "$used" = checked ] || stop "slot B's partitions are in use; unmount them first: $used"; }
write_b(){ # upload $I and $B, check them, switch slot B off and write both
	gzip -1nc "$I" | T=600 S 'cat > /tmp/rootfs_b.img.gz'; gzip -9nc "$B" | S 'cat > /tmp/boot_b.img.gz'
	[ "$(T=300 S 'zcat /tmp/rootfs_b.img.gz | sha256sum | cut -d" " -f1' </dev/null)" = "$H" ] && [ "$(S 'zcat /tmp/boot_b.img.gz | sha256sum | cut -d" " -f1' </dev/null)" = "$BH" ] || { S 'rm -f /tmp/rootfs_b.img.gz /tmp/boot_b.img.gz' </dev/null; stop "upload did not verify. Nothing written"; }
	say "checks passed: running from slot A (successful), slot B not in use; images uploaded and verified"
	[ -n "${DRYRUN:-}" ] && { S 'rm -f /tmp/rootfs_b.img.gz /tmp/boot_b.img.gz' </dev/null; say "DRY RUN: nothing written"; exit 0; }
	# slot B off first: it must never be started half written
	[ "${m:24}" = 00000000 ] || putmisc ${m:16:8}00000000
	m=$(misc); put_b 41 rootfs_b.img.gz $H || stop "rootfs_b did not verify. Slot B is off and slot A is unchanged: the router still starts from slot A"
	put_b 39 boot_b.img.gz $BH || stop "boot_b did not verify. Slot B is off and slot A is unchanged: the router still starts from slot A"; }
part_sha(){ T=600 S "dd if=/dev/mmcblk0p$1 bs=1M 2>/dev/null | sha256sum | cut -c1-64" </dev/null; }
put_b(){ # $1 = partition number (39 or 41 only), $2 = uploaded file, $3 = sha256
	case $1 in 39|41) ;; *) return 1;; esac
	T=900 S "OF=''; IF=''; dd if=/dev/zero of=/dev/null bs=4096 count=1 oflag=direct 2>/dev/null && { OF=oflag=direct; IF=iflag=direct; }; (command -v blockdev >/dev/null && blockdev --setrw /dev/mmcblk0p$1 || true) && [ \"\$(cat /sys/class/block/mmcblk0p$1/ro)\" = 0 ] && zcat /tmp/$2 | dd of=/dev/mmcblk0p$1 bs=1M \$OF conv=fsync 2>/dev/null; sync; [ -z \"\$IF\" ] && echo 3 > /proc/sys/vm/drop_caches 2>/dev/null || true; r=\$(dd if=/dev/mmcblk0p$1 bs=1M \$IF 2>/dev/null | sha256sum | cut -d' ' -f1); (command -v blockdev >/dev/null && blockdev --setro /dev/mmcblk0p$1 || true); rm -f /tmp/$2; [ \"\$r\" = $3 ] && echo VERIFIED" </dev/null | grep -q VERIFIED; }
boot_b_image(){ # sets B and BH; the boot image must start the system in rootfs_b, not the one in rootfs_a
	B=${BOOT:-}; BH=$(cat "$B.sha256" 2>/dev/null); [ ${#BH} = 64 ] && [ "$(shasum -a 256 "$B" | cut -d' ' -f1)" = "$BH" ] || stop "BOOT image or its .sha256 missing or wrong"
	python3 "$(dirname "$0")/../openwrt612/check-pair.py" --slot b --boot-only "$B" 2>> "$OUT/summary.txt" || stop "BOOT is not a boot image for slot B under the selected root policy (see summary.txt)"; }
waitdown(){ for i in $(seq 1 90); do ping -c 1 -W $PW $R >/dev/null 2>&1 || return 0; sleep 2; done; return 1; }
waitup(){ local end=$((SECONDS + ${1:-120} * 10)); for i in $(seq 1 ${1:-120}); do [ $SECONDS -lt $end ] || return 1; [ "$(S 'echo up' </dev/null)" = up ] && return 0; sleep 5; done; return 1; }
# these steps write no system image: "-" stands for "no image"
case $I:$STEP in -:b-test|-:b-commit|-:b-back|-:back|-:commit|-:to-a|-:observe|-:pstore) ;;
*) H=$(cat "$I.sha256" 2>/dev/null); [ ${#H} = 64 ] && [ "$(shasum -a 256 "$I" | cut -d' ' -f1)" = "$H" ] || stop "image or its .sha256 missing or wrong";; esac
st=$(state); say "router now: $st"
case $STEP in
prepare)
	pre=$(S 'echo "$(sed -n s/^PARTNAME=//p /sys/class/block/mmcblk0p28/uevent) $(( $(cat /sys/class/block/mmcblk0p28/size) * 512 )) $(sed -n s/^PARTNAME=//p /sys/class/block/mmcblk0p1/uevent)"' </dev/null)
	[ "$pre" = "rootfs_a 268435456 misc" ] || stop "unexpected partitions: $pre"
	echo "$st" | grep -q "bootslot=b root=/dev/mmcblk0p41" || stop "not running from slot B"
	# the original record, or the one a finished trial leaves (A: no tries, priority 0: it cannot start)
	m=$(misc); [ "$m" = $MISC_ORIG ] || [ "$m" = $MISC_FALLBACK ] || stop "misc is neither the original record nor a finished trial's: $m"
	gzip -9nc "$I" | S 'cat > /tmp/slotA.img.gz' ; [ "$(S 'zcat /tmp/slotA.img.gz | sha256sum | cut -d" " -f1' </dev/null)" = "$H" ] || stop "upload did not verify"
	say "checks passed: running from B, p28 is rootfs_a (256 MiB), misc is $([ "$m" = $MISC_ORIG ] && echo the original record || echo the record of a finished trial); image uploaded and verified"
	[ -n "${DRYRUN:-}" ] && { S 'rm -f /tmp/slotA.img.gz' </dev/null; say "DRY RUN: nothing written"; exit 0; }
	T=600 S "OF=''; IF=''; dd if=/dev/zero of=/dev/null bs=4096 count=1 oflag=direct 2>/dev/null && { OF=oflag=direct; IF=iflag=direct; }; (command -v blockdev >/dev/null && blockdev --setrw /dev/mmcblk0p28 || true) && [ \"\$(cat /sys/class/block/mmcblk0p28/ro)\" = 0 ] && zcat /tmp/slotA.img.gz | dd of=/dev/mmcblk0p28 bs=1M \$OF conv=fsync 2>/dev/null; sync; [ -z \"\$IF\" ] && echo 3 > /proc/sys/vm/drop_caches 2>/dev/null || true; r=\$(dd if=/dev/mmcblk0p28 bs=1M count=256 \$IF 2>/dev/null | sha256sum | cut -d' ' -f1); (command -v blockdev >/dev/null && blockdev --setro /dev/mmcblk0p28 || true); rm -f /tmp/slotA.img.gz; [ \"\$r\" = $H ] && echo VERIFIED" </dev/null | grep -q VERIFIED && say "PASS rootfs_a written and verified (slot B and misc untouched)" || stop "rootfs_a did not verify";;
trial)
	echo "$st" | grep -q "bootslot=b root=/dev/mmcblk0p41" || stop "not running from slot B"
	m=$(misc); [ "$m" = $MISC_ORIG ] || [ "$m" = $MISC_FALLBACK ] || stop "misc is neither the original record nor a finished trial's: $m"
	[ "$(S 'dd if=/dev/mmcblk0p28 bs=1M count=256 2>/dev/null | sha256sum | cut -d" " -f1' </dev/null)" = "$H" ] || stop "rootfs_a does not hold the prepared image; run prepare first"
	# optional: BOOT=<signed boot image + .sha256>: boot_a must hold exactly that kernel (e.g. the OpenWrt 6.12 one)
	if [ -n "${BOOT:-}" ]; then BH=$(cat "$BOOT.sha256" 2>/dev/null); [ ${#BH} = 64 ] || stop "BOOT .sha256 missing"
		[ "$(T=300 S 'dd if=/dev/mmcblk0p26 bs=1M 2>/dev/null | sha256sum | cut -c1-64' </dev/null)" = "$BH" ] || stop "boot_a does not hold $BOOT"; fi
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
	pre=$(S 'echo "$(sed -n s/^PARTNAME=//p /sys/class/block/mmcblk0p26/uevent) $(( $(cat /sys/class/block/mmcblk0p26/size) * 512 )) $(sed -n s/^PARTNAME=//p /sys/class/block/mmcblk0p39/uevent)"' </dev/null)
	[ "$pre" = "boot_a 33554432 boot_b" ] || stop "unexpected partitions: $pre"
	m=$(misc); [ "$m" = $MISC_ORIG ] || [ "$m" = $MISC_FALLBACK ] || stop "misc is neither the original record nor a finished trial's: $m"
	cur=$(S 'echo "$(dd if=/dev/mmcblk0p26 bs=1M 2>/dev/null | sha256sum | cut -c1-64) $(dd if=/dev/mmcblk0p39 bs=1M 2>/dev/null | sha256sum | cut -c1-64)"' </dev/null)
	# boot_a may hold the original (= boot_b), this image, or one of our own earlier test images (out/boot-612-*.sha256)
	known=$(cat "$(dirname "$B")"/boot-612-*.sha256 2>/dev/null)
	set -- $cur; [ "$1" = "$2" ] || [ "$1" = "$BH" ] || echo "$known" | grep -qx "$1" || stop "boot_a holds something unexpected ($1)"
	gzip -9nc "$B" | S 'cat > /tmp/boot_a.img.gz'; [ "$(S 'zcat /tmp/boot_a.img.gz | sha256sum | cut -d" " -f1' </dev/null)" = "$BH" ] || stop "upload did not verify"
	say "checks passed: on slot B, p26 is boot_a (32 MiB), boot_a = boot_b (original) or this image; new image uploaded and verified"
	[ -n "${DRYRUN:-}" ] && { S 'rm -f /tmp/boot_a.img.gz' </dev/null; say "DRY RUN: nothing written"; exit 0; }
	T=300 S "OF=''; IF=''; dd if=/dev/zero of=/dev/null bs=4096 count=1 oflag=direct 2>/dev/null && { OF=oflag=direct; IF=iflag=direct; }; (command -v blockdev >/dev/null && blockdev --setrw /dev/mmcblk0p26 || true) && [ \"\$(cat /sys/class/block/mmcblk0p26/ro)\" = 0 ] && zcat /tmp/boot_a.img.gz | dd of=/dev/mmcblk0p26 bs=1M \$OF conv=fsync 2>/dev/null; sync; [ -z \"\$IF\" ] && echo 3 > /proc/sys/vm/drop_caches 2>/dev/null || true; r=\$(dd if=/dev/mmcblk0p26 bs=1M \$IF 2>/dev/null | sha256sum | cut -d' ' -f1); (command -v blockdev >/dev/null && blockdev --setro /dev/mmcblk0p26 || true); rm -f /tmp/boot_a.img.gz; [ \"\$r\" = $BH ] && echo VERIFIED" </dev/null | grep -q VERIFIED && say "PASS boot_a written and verified (boot_b, misc and slot B untouched)" || stop "boot_a did not verify: run kernel-restore";;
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
	# only from slot B, with slot B first in line: with slot A active this would put the old kernel under the new system
	echo "$st" | grep -q "bootslot=b root=/dev/mmcblk0p41" || stop "not running from slot B (run back first)"
	pre=$(S 'for p in 26 39; do printf "%s %s " "$(sed -n s/^PARTNAME=//p /sys/class/block/mmcblk0p$p/uevent)" $(( $(cat /sys/class/block/mmcblk0p$p/size) * 512 )); done; dd if=/dev/mmcblk0p39 bs=8 count=1 2>/dev/null' </dev/null)
	[ "$pre" = "boot_a 33554432 boot_b 33554432 ANDROID!" ] || stop "unexpected partitions: $pre"
	m=$(misc); [ "$m" = $MISC_ORIG ] || [ "$m" = $MISC_FALLBACK ] || stop "misc is neither the original record nor a finished trial's: $m"
	# a 6.12 boot image made for slot B starts the system in rootfs_b from either slot
	[ "$(S 'grep -q "root=[/]dev/mmcblk0p41" /dev/mmcblk0p39; echo $?' </dev/null)" = 1 ] || stop "boot_b holds a 6.12 kernel for slot B, which cannot start slot A. Write a slot A image with the kernel step instead"
	H2=$(S 'dd if=/dev/mmcblk0p39 bs=1M 2>/dev/null | sha256sum | cut -c1-64' </dev/null); [ ${#H2} = 64 ] || stop "cannot read boot_b"
	T=300 S "IF=''; dd if=/dev/zero of=/dev/null bs=4096 count=1 iflag=direct 2>/dev/null && IF=iflag=direct; (command -v blockdev >/dev/null && blockdev --setrw /dev/mmcblk0p26 || true) && [ \"\$(cat /sys/class/block/mmcblk0p26/ro)\" = 0 ] && dd if=/dev/mmcblk0p39 of=/dev/mmcblk0p26 bs=1M conv=fsync 2>/dev/null; sync; [ -z \"\$IF\" ] && echo 3 > /proc/sys/vm/drop_caches 2>/dev/null || true; r=\$(dd if=/dev/mmcblk0p26 bs=1M \$IF 2>/dev/null | sha256sum | cut -d' ' -f1); (command -v blockdev >/dev/null && blockdev --setro /dev/mmcblk0p26 || true); [ \"\$r\" = $H2 ] && echo VERIFIED" </dev/null | grep -q VERIFIED && say "PASS boot_a = boot_b again" || stop "boot_a restore did not verify";;
pstore)
	S 'grep -q " /sys/fs/pstore " /proc/mounts || mount -t pstore pstore /sys/fs/pstore' </dev/null
	files=$(S 'ls /sys/fs/pstore' </dev/null); [ -n "$files" ] || stop "pstore is empty (no warm restart since the kernel under test ran, or a power cycle cleared it)"
	for f in $files; do case $f in *[!A-Za-z0-9._-]*) continue;; esac; S "cat /sys/fs/pstore/$f" </dev/null > "$OUT/pstore-$f"; done
	say "pstore files saved in $OUT: $(echo $files)"
	grep -h "telstra-6.12:" "$OUT"/pstore-* 2>/dev/null | head -5 | while IFS= read -r l; do say "  $l"; done;;
back)
	echo "$st" | grep -q "bootslot=a" || say "NOTE: not on slot A right now"
	m=$(misc); case "$m" in 0041423000000000????????0[ef]020101) ;; *) stop "slot B is not marked as good in misc, or misc is unexpected: $m. Nothing written";; esac
	setmisc $SLOTS_ORIG $MISC_ORIG || stop "misc did not verify: $(misc)"
	say "original misc written back: $(misc); restarting into slot B"
	S 'sync; (sleep 1; reboot) >/dev/null 2>&1 </dev/null &' </dev/null; waitdown; waitup 120 || stop "no answer after the restart"
	st=$(state); say "router answers: $st; misc now: $(misc)"
	echo "$st" | grep -q "bootslot=b root=/dev/mmcblk0p41" && say "PASS BACK ON SLOT B" || say "FAIL not on slot B";;
to-a)
	# Switch back from slot B to an already-installed slot A without touching rootfs_a (preserves overlay). Its settings
	# changed since it was written, so it cannot be compared with an image: it gets a counted try, and is made permanent
	# only after its start guard confirmed a healthy start.
	echo "$st" | grep -q "bootslot=b root=/dev/mmcblk0p41" || stop "not running from slot B: $st"
	m=$(misc); [ "$m" = $MISC_ORIG ] || stop "misc is not the original slot-B record: $m"
	if [ -n "${BOOT:-}" ]; then BH=$(cat "$BOOT.sha256" 2>/dev/null); [ ${#BH} = 64 ] || stop "BOOT .sha256 missing"
		[ "$(T=300 S 'dd if=/dev/mmcblk0p26 bs=1M 2>/dev/null | sha256sum | cut -c1-64' </dev/null)" = "$BH" ] || stop "boot_a does not hold $BOOT"; fi
	setmisc $SLOTS_TRY $MISC_TRY || { setmisc $SLOTS_ORIG $MISC_ORIG && stop "misc did not verify; the original was written back" || stop "MISC IS WRONG: $(misc). DO NOT RESTART; ask for help"; }
	say "misc set for a trial of slot A ($TRIES tries): $(misc); restarting into slot A"
	S 'sync; (sleep 1; reboot) >/dev/null 2>&1 </dev/null &' </dev/null; waitdown
	waitup 120 || stop "no answer after the restart. Slot A is only on trial: the next failed start falls back to slot B. If slot A needs another login, run commit with SSH_AUTH"
	st=$(state); say "router answers: $st; misc now: $(misc)"
	echo "$st" | grep -q "bootslot=a root=/dev/mmcblk0p28" || stop "FAIL not on slot A (it fell back to slot B)"
	say "on slot A; waiting for its start guard to confirm a healthy start"
	ok=0; for i in $(seq 1 120); do [ "$(S '[ -e /tmp/bootguard.ok ] && echo healthy' </dev/null)" = healthy ] && { ok=1; break; }; sleep 5; done
	[ $ok = 1 ] || stop "slot A is not healthy after 10 minutes; it stays on trial and the router falls back to slot B"
	commit_a; say "PASS BACK ON SLOT A, healthy and permanent: $(misc)";;
live)
	# The user's request (2026-12-04): flash and test the next 6.12 image straight from the running 6.12 system, without
	# the round trip through slot B. Same guards as kernel/trial: only boot_a (p26) and the slot bytes of misc (p1) are
	# written, both verified by reading back; boot_b and the rest of misc are checked unchanged; the next start is one
	# counted try of slot A, so a kernel that fails falls back to slot B by itself. The 6.12 test system has every block
	# device read-only (/modem.sh): the whole disk is made writable only for these two writes and locked again.
	B=${BOOT:-}; BH=$(cat "$B.sha256" 2>/dev/null); [ ${#BH} = 64 ] && [ "$(shasum -a 256 "$B" | cut -d' ' -f1)" = "$BH" ] || stop "BOOT image or its .sha256 missing or wrong"
	[ "$(S 'uname -r' </dev/null)" = 6.12.122 ] || stop "the router is not running the 6.12 test system"
	echo "$st" | grep -q "bootslot=a" || stop "not running from slot A"
	MISC_INTRIAL=00414230000000000f0000000e020101
	# a slot-A trial record with 0-3 tries left (LK counts a try down at each start), slot B unchanged as the fallback
	# or the committed slot-A record (A 15/2/successful, B 14/2/successful): a kernel update of the permanent system;
	# the trial record written below still makes the next start one counted try with slot B as the fallback
	m=$(misc); case "$m" in 00414230000000000f0[0-3]00000e020101|$MISC_TRY|$MISC_FALLBACK|00414230000000000f0201010e020101) ;; *) stop "misc is not a trial record: $m";; esac
	pre=$(S 'echo "$(sed -n s/^PARTNAME=//p /sys/class/block/mmcblk0p26/uevent) $(blockdev --getsize64 /dev/mmcblk0p26) $(sed -n s/^PARTNAME=//p /sys/class/block/mmcblk0p39/uevent) $(sed -n s/^PARTNAME=//p /sys/class/block/mmcblk0p1/uevent)"' </dev/null)
	[ "$pre" = "boot_a 33554432 boot_b misc" ] || stop "unexpected partitions: $pre"
	cur=$(S 'echo "$(dd if=/dev/mmcblk0p26 bs=1M 2>/dev/null | sha256sum | cut -c1-64) $(dd if=/dev/mmcblk0p39 bs=1M 2>/dev/null | sha256sum | cut -c1-64)"' </dev/null)
	set -- $cur; A0=$1; B0=$2; known=$(cat "$(dirname "$B")"/boot-612-*.sha256 2>/dev/null)
	echo "$known" | grep -qx "$A0" || stop "boot_a holds something unexpected ($A0)"
	gzip -9nc "$B" | S 'cat > /tmp/boot_a.img.gz'; [ "$(S 'zcat /tmp/boot_a.img.gz | sha256sum | cut -d" " -f1' </dev/null)" = "$BH" ] || stop "upload did not verify"
	say "checks passed: on 6.12 slot A, boot_a holds a test image, misc is a trial record; new image uploaded and verified"
	[ -n "${DRYRUN:-}" ] && { S 'rm -f /tmp/boot_a.img.gz' </dev/null; say "DRY RUN: nothing written"; exit 0; }
	# The trial record first: the present record may say "slot A is good", and then a boot_a that was only partly written
	# would be started again and again. With the trial record, a failed or interrupted write falls back to slot B.
	# The whole disk goes back to how it was: locked on the test system, writable on the permanent one (which runs from it).
	ro=$(S 'cat /sys/class/block/mmcblk0/ro' </dev/null); case $ro in 0) relock=--setrw;; 1) relock=--setro;; *) stop "cannot read the disk's state";; esac
	S 'blockdev --setrw /dev/mmcblk0' </dev/null
	setmisc $SLOTS_TRY $MISC_TRY || { setmisc ${m:16} $m; ok=$?; S "blockdev $relock /dev/mmcblk0" </dev/null
		[ $ok = 0 ] && stop "misc did not verify; the previous record was written back, boot_a is untouched" || stop "MISC IS WRONG: $(misc). DO NOT RESTART; ask for help"; }
	T=300 S "blockdev --setrw /dev/mmcblk0p26 && zcat /tmp/boot_a.img.gz | dd of=/dev/mmcblk0p26 bs=1M oflag=direct conv=fsync 2>/dev/null; sync; r=\$(dd if=/dev/mmcblk0p26 bs=1M iflag=direct 2>/dev/null | sha256sum | cut -d' ' -f1); blockdev --setro /dev/mmcblk0p26; rm -f /tmp/boot_a.img.gz; [ \"\$r\" = $BH ] && echo VERIFIED" </dev/null | grep -q VERIFIED; ok=$?
	S "blockdev $relock /dev/mmcblk0" </dev/null
	[ $ok = 0 ] || stop "boot_a did not verify. Slot A is on trial, so the router falls back to slot B after $TRIES failed start(s). Run back, then kernel-restore"
	[ "$(S 'dd if=/dev/mmcblk0p39 bs=1M iflag=direct 2>/dev/null | sha256sum | cut -c1-64' </dev/null)" = "$B0" ] || stop "BOOT_B CHANGED: DO NOT RESTART; ask for help"
	say "PASS boot_a written and verified, misc set for one slot-A try ($(misc)), boot_b unchanged; restarting"
	# the test system restarts on /tmp/restart; the OpenWrt system (kernel update of the permanent system) has no such
	# watcher, so it is restarted with reboot
	S 'touch /tmp/restart; [ -f /etc/openwrt_release ] && { sync; (sleep 1; reboot) >/dev/null 2>&1 </dev/null & }; true' </dev/null; waitdown || say "NOTE: router never went down"
	for i in $(seq 1 120); do [ "$(S 'uname -r' </dev/null)" = 6.12.122 ] && break; sleep 5; done
	st=$(state); say "router answers: $st ($(S 'uname -r' </dev/null))";;
commit)
	# The user's request (2026-12-04): make the OpenWrt system in slot A permanent; image 8 stays in slot B as a valid,
	# bootable fallback (the "back" step switches to it). Run on the OpenWrt system (SSH as a fresh OpenWrt: no
	# password unless SSH_AUTH says otherwise) after its start guard confirmed a healthy start. Writes only the 8 slot
	# bytes of misc: A priority 15, 2 tries, successful; B priority 14, 2 tries, successful (the original record with
	# the slots swapped). Verified by reading back.
	echo "$st" | grep -q "bootslot=a root=/dev/mmcblk0p28" || stop "not running from slot A: $st"
	case "$(S 'cat /etc/telstra-image' </dev/null)" in 612-*) ;; *) stop "slot A is not running the OpenWrt 6.12 system";; esac
	[ "$(S '[ -e /tmp/bootguard.ok ] && echo healthy' </dev/null)" = healthy ] || stop "the start guard has not confirmed a healthy start yet"
	commit_a
	say "PASS slot A is permanent: $(misc) (A 15/2/successful, B 14/2/successful as the fallback)";;
owrt)
	# The user's request (2026-12-04): a clean OpenWrt 25.12 on our 6.12 kernel in slot A, image 8 kept in slot B.
	# Run from the running 6.12 test system (it runs from RAM and never uses rootfs_a). Writes only rootfs_a (p28,
	# ROOTFS = openwrt612 image) and boot_a (p26, BOOT = its kernel), each verified by reading back; boot_b, rootfs_b
	# and the rest of misc are checked unchanged; the next start is ONE counted try of slot A: if the new system does
	# not come up, its start guard restarts it (at most 10 min) and the preloader then falls back to slot B by itself.
	B=${BOOT:-}; BH=$(cat "$B.sha256" 2>/dev/null); [ ${#BH} = 64 ] && [ "$(shasum -a 256 "$B" | cut -d' ' -f1)" = "$BH" ] || stop "BOOT image or its .sha256 missing or wrong"
	F=${ROOTFS:-}; FH=$(cat "$F.sha256" 2>/dev/null); [ ${#FH} = 64 ] && [ "$(shasum -a 256 "$F" | cut -d' ' -f1)" = "$FH" ] || stop "ROOTFS image or its .sha256 missing or wrong"
	[ "$(wc -c < "$F" | tr -d '[:space:]')" = 268435456 ] || stop "ROOTFS image is not 256 MiB"
	[ "$(S 'uname -r' </dev/null)" = 6.12.122 ] || stop "the router is not running the 6.12 test system"
	echo "$st" | grep -q "bootslot=a" || stop "not running from slot A"
	grep -q ' / ' <<< "$(S 'grep " / " /proc/mounts' </dev/null)" && [ -z "$(S 'grep -E "mmcblk0p28|loop" /proc/mounts' </dev/null)" ] || stop "rootfs_a is in use"
	m=$(misc); case "$m" in 00414230000000000f0[0-3]00000e020101|$MISC_TRY|$MISC_FALLBACK) ;; *) stop "misc is not a trial record: $m";; esac
	pre=$(S 'for p in 26 28 39 41 1; do printf "%s %s " $(sed -n s/^PARTNAME=//p /sys/class/block/mmcblk0p$p/uevent) $(blockdev --getsize64 /dev/mmcblk0p$p); done' </dev/null)
	[ "$pre" = "boot_a 33554432 rootfs_a 268435456 boot_b 33554432 rootfs_b 268435456 misc 524288 " ] || stop "unexpected partitions: $pre"
	cur=$(T=300 S 'for p in 26 39 41; do dd if=/dev/mmcblk0p$p bs=1M 2>/dev/null | sha256sum | cut -c1-64; done' </dev/null)
	set -- $cur; A0=$1; B0=$2; RB0=$3; known=$(cat "$(dirname "$B")"/boot-612-*.sha256 2>/dev/null)
	echo "$known" | grep -qx "$A0" || stop "boot_a holds something unexpected ($A0)"
	gzip -1nc "$F" | T=600 S 'cat > /tmp/rootfs_a.img.gz'; gzip -9nc "$B" | S 'cat > /tmp/boot_a.img.gz'
	[ "$(T=300 S 'zcat /tmp/rootfs_a.img.gz | sha256sum | cut -d" " -f1' </dev/null)" = "$FH" ] && [ "$(S 'zcat /tmp/boot_a.img.gz | sha256sum | cut -d" " -f1' </dev/null)" = "$BH" ] || stop "upload did not verify"
	say "checks passed: on 6.12 slot A, rootfs_a unused, boot_a holds a test image, misc is a trial record; OpenWrt images uploaded and verified"
	[ -n "${DRYRUN:-}" ] && { S 'rm -f /tmp/rootfs_a.img.gz /tmp/boot_a.img.gz' </dev/null; say "DRY RUN: nothing written"; exit 0; }
	T=900 S "blockdev --setrw /dev/mmcblk0 && blockdev --setrw /dev/mmcblk0p28 && zcat /tmp/rootfs_a.img.gz | dd of=/dev/mmcblk0p28 bs=1M oflag=direct conv=fsync 2>/dev/null; sync; r=\$(dd if=/dev/mmcblk0p28 bs=1M iflag=direct 2>/dev/null | sha256sum | cut -d' ' -f1); blockdev --setro /dev/mmcblk0p28; rm -f /tmp/rootfs_a.img.gz; [ \"\$r\" = $FH ] && echo VERIFIED" </dev/null | grep -q VERIFIED || { S 'blockdev --setro /dev/mmcblk0' </dev/null; stop "rootfs_a did not verify (boot_a, misc and slot B untouched)"; }
	T=300 S "blockdev --setrw /dev/mmcblk0p26 && zcat /tmp/boot_a.img.gz | dd of=/dev/mmcblk0p26 bs=1M oflag=direct conv=fsync 2>/dev/null; sync; r=\$(dd if=/dev/mmcblk0p26 bs=1M iflag=direct 2>/dev/null | sha256sum | cut -d' ' -f1); blockdev --setro /dev/mmcblk0p26; rm -f /tmp/boot_a.img.gz; [ \"\$r\" = $BH ] && echo VERIFIED" </dev/null | grep -q VERIFIED || { S 'blockdev --setro /dev/mmcblk0' </dev/null; stop "boot_a did not verify (slot B untouched; misc unchanged)"; }
	setmisc $SLOTS_TRY $MISC_TRY; ok=$?; S 'blockdev --setro /dev/mmcblk0' </dev/null
	[ $ok = 0 ] || stop "misc did not verify: $(misc) (DO NOT RESTART; ask for help)"
	after=$(T=300 S 'for p in 39 41; do dd if=/dev/mmcblk0p$p bs=1M iflag=direct 2>/dev/null | sha256sum | cut -c1-64; done' </dev/null)
	[ "$after" = "$(printf '%s\n%s' "$B0" "$RB0")" ] || stop "SLOT B CHANGED: DO NOT RESTART; ask for help"
	say "PASS rootfs_a and boot_a written and verified, misc set for one slot-A try ($(misc)), boot_b and rootfs_b unchanged; restarting into OpenWrt"
	S 'touch /tmp/restart' </dev/null; waitdown || say "NOTE: router never went down"
	say "the router now starts OpenWrt from slot A (no password at first start, LAN 192.168.1.1; SSH keys of the test system are not in it)";;
b-install)
	boot_b_image
	[ "$(wc -c < "$I" | tr -d '[:space:]')" = 268435456 ] || stop "the system image is not 256 MiB"
	need_a; b_parts
	for p in 39:boot_b 41:rootfs_b; do f=$OUT/old-${p#*:}-PRIVATE.img
		(umask 077; T=900 S "dd if=/dev/mmcblk0p${p%%:*} bs=1M 2>/dev/null" </dev/null > "$f")
		h=$(part_sha ${p%%:*}); [ ${#h} = 64 ] && [ "$(shasum -a 256 "$f" | cut -d' ' -f1)" = "$h" ] || stop "the copy of ${p#*:} did not verify. Nothing written"
		echo "$h" > "$f.sha256"
	done
	echo "${m:24}" > "$OUT/old-record-b.txt"
	say "boot_b and rootfs_b saved and verified in $OUT (private: keep them)"
	write_b
	say "PASS boot_b and rootfs_b written and verified; slot B is off ($(misc)), slot A untouched. Next: b-trial";;
b-restore)
	B=${BOOT:-}; BH=$(cat "$B.sha256" 2>/dev/null); [ ${#BH} = 64 ] && [ "$(shasum -a 256 "$B" | cut -d' ' -f1)" = "$BH" ] || stop "BOOT image or its .sha256 missing or wrong"
	rec=$(cat "$(dirname "$B")/old-record-b.txt" 2>/dev/null); case "$rec" in 00000000|0e0[0-3]0[01]0[01]) ;; *) stop "old-record-b.txt is missing or wrong next to BOOT: $rec";; esac
	[ "$(wc -c < "$I" | tr -d '[:space:]')" = 268435456 ] && [ "$(head -c 4 "$I")$(head -c 8 "$B")" = 'hsqsANDROID!' ] || stop "these are not a system and a boot image"
	need_a; b_parts; write_b
	[ "$rec" = 00000000 ] || putmisc ${m:16:8}$rec
	say "PASS the saved slot B is back, slot A untouched: $(misc). To prove that it starts: b-test";;
b-trial)
	boot_b_image; need_a
	[ "$(part_sha 39)" = "$BH" ] && [ "$(part_sha 41)" = "$H" ] || stop "slot B does not hold these images; run b-install first"
	putmisc 0e${KEEP}0f0${TRIES}0000
	say "misc set for a trial of slot B ($TRIES tries), slot A as the fallback: $(misc). RESTARTING; do not unplug unless told"
	restart; ssh_auth "${SSH_AUTH_B:-}"
	waitup 120 || { say "NO ANSWER for 10 minutes. Wait 10 more minutes (the start guard restarts an unhealthy system), then power-cycle the router, up to $((TRIES + 1)) times, 5 minutes apart: it returns to slot A by itself."; exit 1; }
	st=$(state); say "router answers: $st; misc now: $(misc)"
	echo "$st" | grep -q "bootslot=b root=/dev/mmcblk0p41" || stop "not on slot B (it fell back to slot A?)"
	say "PASS RUNNING FROM SLOT B, on trial: the next restart returns to slot A unless you run b-commit";;
b-commit)
	echo "$st" | grep -q "bootslot=b root=/dev/mmcblk0p41" || stop "not running from slot B: $st"
	case "$(S 'cat /etc/telstra-image' </dev/null)" in 612-*) ;; *) stop "slot B is not running the OpenWrt 6.12 system";; esac
	[ "$(S '[ -e /tmp/bootguard.ok ] && echo healthy' </dev/null)" = healthy ] || stop "the start guard has not confirmed a healthy start yet"
	m=$(misc); case "$m" in 00414230000000000e0[1-3]010[01]0f0[0-3]0000) ;; *) stop "misc is not a slot-B trial record: $m. Nothing written";; esac
	putmisc ${m:16:8}$(slot 15 2 1 1)
	say "PASS slot B is permanent, slot A is the fallback: $(misc)";;
b-back)
	echo "$st" | grep -q "bootslot=b root=/dev/mmcblk0p41" || stop "not running from slot B: $st"
	# slot B stays a valid fallback only if it was marked successful
	m=$(misc); case "$m" in 00414230000000000e0[1-3]010[01]0f0[0-3]010[01]) b=0e${m:26};; 00414230000000000e0[1-3]010[01]0f0[0-3]0000) b=00000000;; *) stop "slot A is not marked as good in misc, or misc is unexpected: $m. Nothing written";; esac
	putmisc 0f${m:18:6}$b; say "slot A is the first choice again: $(misc); restarting"
	restart; waitup 120 || stop "no answer after the restart (slot A may need another login: SSH_AUTH)"
	st=$(state); say "router answers: $st; misc now: $(misc)"
	echo "$st" | grep -q "bootslot=a root=/dev/mmcblk0p28" && say "PASS BACK ON SLOT A" || stop "FAIL not on slot A";;
b-test)
	need_a; before=$m
	[ "$(S 'dd if=/dev/mmcblk0p39 bs=8 count=1 2>/dev/null; dd if=/dev/mmcblk0p41 bs=4 count=1 2>/dev/null' </dev/null)" = 'ANDROID!hsqs' ] || stop "slot B does not hold a kernel and a system. Nothing written"
	# a stock system marks the slot it runs from as successful (zmtk_boot_done), so it would stay on slot B
	case "$(S 'd=/tmp/slotb; mkdir -p $d && mount -t squashfs -o ro /dev/mmcblk0p41 $d && { (cd $d && for f in etc/rc.d/S*zmtk_boot_done; do [ -L $f ] && echo marks || echo ok; done); umount $d; }; rmdir $d' </dev/null)" in
	ok) ;;
	marks) stop "slot B holds a stock system. It marks itself as successful, so the router would not return to slot A by itself. Nothing written";;
	*) stop "could not read the system in slot B. Nothing written";; esac
	[ -n "${DRYRUN:-}" ] && { say "DRY RUN: checks passed ($m); nothing written"; exit 0; }
	TRIES=1; putmisc 0e${KEEP}0f010000
	say "misc set for one try of slot B as it is: $(misc). RESTARTING; do not unplug unless told"
	restart; AUTH_A=${SSH_AUTH:-}; ssh_auth "${SSH_AUTH_B:-$AUTH_A}"; on_b=0
	if waitup 72; then st=$(state); say "router answers: $st; misc now: $(misc)"
		echo "$st" | grep -q "bootslot=b root=/dev/mmcblk0p41" && { on_b=1
			if [ "$(misc)" != 00414230000000000e${KEEP}0f000000 ]; then
				putmisc ${before:16}; say "slot B changed the record (it marks itself as successful?). The record from before is written back: $(misc); restarting"
				restart; SSH_AUTH=$AUTH_A; waitup 120 || stop "no answer after the restart"
				stop "$(state): there is no automatic return from this slot B"
			fi
			say "slot B started; restarting WITHOUT changing misc: the router must now return to slot A by itself"; restart; }
	else say "NO LOGIN to slot B. Power-cycle the router once now: its only try is used, so it must return to slot A"; fi
	SSH_AUTH=$AUTH_A; ok=0
	for i in $(seq 1 180); do st=$(state); case "$st" in *bootslot=a*) ok=1; break;; esac; sleep 5; done
	[ $ok = 1 ] || stop "the router is not back on slot A after 15 minutes: $st"
	m=$(misc); say "router answers: $st; misc now: $m"
	[ "$m" = 00414230000000000f${KEEP}00000000 ] || stop "on slot A, but the record is not the expected one. Left as it is"
	[ $on_b = 1 ] || stop "on slot A again, but slot B was not seen running: it stays off"
	say "PASS the router returned from slot B to slot A by itself"
	putmisc ${before:16}; say "PASS the record from before is written back: $(misc)";;
esac
