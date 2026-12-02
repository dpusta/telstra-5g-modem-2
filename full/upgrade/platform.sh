# Firmware upgrades for the Telstra 5G Modem 2 (meteor2) running our own system: OpenWrt's normal sysupgrade/LuCI flow
# with our own checks and write order. It ONLY ever writes the partition the running system started from (p41, rootfs_b;
# /dev/vda1 in the test VM), and only a "telstra-meteor2-p41-v1" upgrade file: a tar with "manifest" and "image.gz".
# Write order: everything after the first C MiB first (the running system's read-only part stays intact, so a power cut
# then still starts the old system, with its settings lost), then the first C MiB (the critical part, about 0.2 s), and
# every part is read back from the storage itself and compared. A part that does not verify is written again (3 tries);
# if the critical part still fails, the old system's first C MiB are written back.
# Settings ("Keep settings"): the backup is put into the new image's settings area as /sysupgrade.tgz before anything is
# written; OpenWrt restores it at the first start (/lib/preinit/80_mount_root) and removes it afterwards.

REQUIRE_IMAGE_METADATA=0
RAMFS_COPY_BIN="sha256sum blockdev zcat gzip head tee hexdump wc tr"
TU_SIZE=268435456

tu_log() { echo "telstra-upgrade: $*"; echo "telstra-upgrade: $*" > /dev/kmsg 2>/dev/null; }

# the partition the running system started from, if it is one we may write; empty otherwise
tu_target() {
	local r=$(sed -n 's/^\(.* \)\{0,1\}root=\([^ ]*\).*/\2/p' /proc/cmdline)
	if grep -q 'telstra,meteor2' /proc/device-tree/compatible 2>/dev/null; then
		[ "$r" = /dev/mmcblk0p41 ] && [ "$(cat /sys/class/block/mmcblk0p41/uevent 2>/dev/null | sed -n 's/^PARTNAME=//p')" = rootfs_b ] && echo "$r"
	elif grep -q 'linux,dummy-virt' /proc/device-tree/compatible 2>/dev/null; then
		[ "$r" = /dev/vda1 ] && echo "$r"   # the test VM only
	fi
}

tu_manifest() { tar -xOf "$1" manifest 2>/dev/null | sed -n "s/^$2=//p" | head -n 1; }

# bytes used by the squashfs at the start of a file or device, rounded up to 64 KiB = where its settings area starts
tu_off() {
	local u=$(dd if="$1" bs=8 skip=5 count=1 2>/dev/null | hexdump -v -e '1/1 "%02x"' | sed 's/\(..\)\(..\)\(..\)\(..\)\(..\)\(..\)\(..\)\(..\)/\8\7\6\5\4\3\2\1/')
	[ "$(dd if="$1" bs=4 count=1 2>/dev/null)" = hsqs ] || return 1
	echo $(( (0x$u + 65535) / 65536 * 65536 ))
}

# unpack and check the image; leaves it at /tmp/telstra-new.img on success
tu_unpack() {
	local img="$1" sha size fmt
	fmt=$(tu_manifest "$img" format); sha=$(tu_manifest "$img" sha256); size=$(tu_manifest "$img" size)
	[ "$fmt" = telstra-meteor2-p41-v1 ] || { tu_log "not an upgrade file for this router"; return 74; }
	[ "$size" = $TU_SIZE ] && [ ${#sha} = 64 ] || { tu_log "the upgrade file's manifest is not valid"; return 74; }
	rm -f /tmp/telstra-new.img
	tar -xOf "$img" image.gz 2>/dev/null | zcat > /tmp/telstra-new.img 2>/dev/null
	[ "$(wc -c < /tmp/telstra-new.img 2>/dev/null)" = $TU_SIZE ] || { rm -f /tmp/telstra-new.img; tu_log "the image could not be unpacked (not enough memory, or a damaged file)"; return 1; }
	[ "$(sha256sum < /tmp/telstra-new.img | cut -d' ' -f1)" = "$sha" ] || { rm -f /tmp/telstra-new.img; tu_log "the image checksum is wrong"; return 1; }
	tu_off /tmp/telstra-new.img >/dev/null || { rm -f /tmp/telstra-new.img; tu_log "the image does not start with a system (squashfs)"; return 74; }
	return 0
}

platform_check_image() {
	local t=$(tu_target) rc m
	[ -n "$t" ] || { tu_log "this system did not start from the router's rootfs_b partition; refusing"; return 74; }
	[ "$(blockdev --getsize64 "$t" 2>/dev/null)" = $TU_SIZE ] || { tu_log "$t is not the expected size"; return 74; }
	tu_unpack "$1"; rc=$?; [ $rc = 0 ] || return $rc
	# the router's kernel restarts at once if /bin/modem_status is missing from the new system: check inside the image
	m=/tmp/telstra-chk; mkdir -p $m
	if mount -t squashfs -o loop,ro /tmp/telstra-new.img $m 2>/dev/null; then
		[ -f $m/bin/modem_status ] && [ -x $m/etc/preinit ] && grep -q bootguard $m/etc/preinit; rc=$?
		umount $m
	else rc=1; fi
	rmdir $m 2>/dev/null; rm -f /tmp/telstra-new.img
	[ $rc = 0 ] || { tu_log "the new system lacks a file the router's kernel requires, or the start guard; refusing"; return 74; }
	tu_log "upgrade file OK for $t"
	return 0
}

# "Keep settings": put the backup into the new image's settings area (in memory, before anything is written), so it is
# written and verified with the rest; OpenWrt restores /sysupgrade.tgz at the first start and then deletes it
tu_inject() {
	local m=/tmp/telstra-newov
	[ -f "$UPGRADE_BACKUP" ] || { tu_log "no settings backup requested: the new system starts with default settings"; return 0; }
	mkdir -p $m
	if mount -t ext4 -o loop,offset="$1" /tmp/telstra-new.img $m 2>/tmp/telstra-mount.err; then
		mkdir -p $m/upper && cp "$UPGRADE_BACKUP" $m/upper/sysupgrade.tgz && sync && tu_log "settings backup added ($(wc -c < "$UPGRADE_BACKUP") bytes); restored at the first start"
		umount $m
	else
		tu_log "WARNING: settings could not be added ($(head -c 150 /tmp/telstra-mount.err | tr -d '\n')): the new system starts with default settings"
	fi
}

# write <from MiB> <count MiB> from the new image, then read it back from the storage and compare
tu_put() {
	local t="$1" s=$2 n=$3 try a b
	a=$(dd if=/tmp/telstra-new.img bs=1M skip=$s count=$n 2>/dev/null | sha256sum | cut -d' ' -f1)
	for try in 1 2 3; do
		dd if=/tmp/telstra-new.img of="$t" bs=1M skip=$s seek=$s count=$n oflag=direct conv=notrunc,fsync 2>/dev/null
		b=$(dd if="$t" bs=1M skip=$s count=$n iflag=direct 2>/dev/null | sha256sum | cut -d' ' -f1)
		[ "$a" = "$b" ] && return 0
		tu_log "MiB $s-$((s+n)) did not verify (try $try)"
	done
	return 1
}

platform_do_upgrade() {
	local t=$(tu_target) oo no c mib=1048576 a b
	[ -n "$t" ] || { tu_log "no target; nothing written"; return 1; }
	tu_unpack "$1" || { tu_log "nothing written"; return 1; }
	oo=$(tu_off "$t") || oo=$TU_SIZE; no=$(tu_off /tmp/telstra-new.img)
	tu_inject "$no"
	c=$(( ( (oo > no ? oo : no) + mib - 1 ) / mib )); [ $c -ge 1 ] && [ $c -le 64 ] || { tu_log "unexpected layout (critical part $c MiB); nothing written"; return 1; }
	dd if="$t" of=/tmp/telstra-old.img bs=1M count=$c iflag=direct 2>/dev/null
	[ "$(wc -c < /tmp/telstra-old.img)" = $((c * mib)) ] || { tu_log "could not keep a copy of the present system; nothing written"; return 1; }
	blockdev --setrw "$t" 2>/dev/null; [ "$(blockdev --getro "$t")" = 0 ] || { tu_log "$t is read-only; nothing written"; return 1; }
	# test write with the same contents first: if the storage refuses writes, nothing has changed
	a=$(dd if="$t" bs=1M skip=255 count=1 iflag=direct 2>/dev/null | tee /tmp/telstra-last.bin | sha256sum | cut -d' ' -f1)
	dd if=/tmp/telstra-last.bin of="$t" bs=1M seek=255 count=1 oflag=direct conv=notrunc,fsync 2>/dev/null
	b=$(dd if="$t" bs=1M skip=255 count=1 iflag=direct 2>/dev/null | sha256sum | cut -d' ' -f1); rm -f /tmp/telstra-last.bin
	[ -n "$a" ] && [ "$a" = "$b" ] || { tu_log "the test write did not work; nothing changed"; return 1; }
	tu_log "writing the part after the first $c MiB (the present system still starts if the power fails now)"
	tu_put "$t" $c $((256 - c)) || { tu_log "FAILED before the critical part: the present system's read-only part is unchanged"; return 1; }
	tu_log "CRITICAL PART STARTS: first $c MiB"
	if ! tu_put "$t" 0 $c; then
		tu_log "the critical part did not verify; writing the old system back"
		dd if=/tmp/telstra-old.img of="$t" bs=1M count=$c oflag=direct conv=notrunc,fsync 2>/dev/null
		[ "$(dd if="$t" bs=1M count=$c iflag=direct 2>/dev/null | sha256sum | cut -d' ' -f1)" = "$(sha256sum < /tmp/telstra-old.img | cut -d' ' -f1)" ] \
			&& tu_log "old system written back (its settings are lost)" || tu_log "OLD SYSTEM COULD NOT BE WRITTEN BACK"
		return 1
	fi
	tu_log "CRITICAL PART ENDS"
	[ "$(dd if="$t" bs=1M count=256 iflag=direct 2>/dev/null | sha256sum | cut -d' ' -f1)" = "$(sha256sum < /tmp/telstra-new.img | cut -d' ' -f1)" ] \
		&& tu_log "WRITTEN AND VERIFIED: the whole partition is the new image" || tu_log "WARNING: the final full comparison did not match"
	rm -f /tmp/telstra-old.img
	return 0
}

platform_copy_config() {
	# the settings backup was already written together with the image (tu_inject)
	rm -f /tmp/telstra-new.img
	return 0
}
