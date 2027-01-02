# Firmware upgrades for the Telstra 5G Modem 2 (meteor2) running OpenWrt 25.12 on Linux 6.12 (slot A or B).
# Uses OpenWrt's normal sysupgrade/LuCI flow with our own checks and safe write order.
# ONLY ever writes the system partition it runs from on Linux 6.12: /dev/mmcblk0p28 (rootfs_a) or /dev/mmcblk0p41
# (rootfs_b). ONLY accepts a "telstra-meteor2-612-p28-v2" upgrade file (a tar with "manifest" and "image.gz"; the system
# is the same for both slots, the name is from when only slot A had it). Never touches the other slot's system, boot_a,
# boot_b, misc, or any calibration/modem partition. Kernel updates still go through the A/B slot trial script.
# Require the complete signed base module set to match the running system.

REQUIRE_IMAGE_METADATA=0
RAMFS_COPY_BIN="sha256sum blockdev zcat gzip head tee hexdump wc tr uname"
TU_SIZE=268435456

tu_log() { echo "telstra-upgrade: $*"; echo "telstra-upgrade: $*" > /dev/kmsg 2>/dev/null; }

tu_target() {
	local args root slot r n
	case "$(uname -r)" in 6.12.*) ;; *) return 0;; esac
	tr '\000' '\n' < /proc/device-tree/compatible | grep -qx 'telstra,meteor2' || return 0
	# A fixed root in the wrong slot can point at the fallback system.
	# Keep every occurrence so duplicate arguments cannot match either pair.
	args=$(tr ' \t' '\n' < /proc/cmdline) || return 0
	root=$(printf '%s\n' "$args" | sed -n '/^root=/p')
	slot=$(printf '%s\n' "$args" | sed -n '/^bootslot=/p')
	case "$slot:$root" in
		bootslot=a:root=/dev/mmcblk0p28) n=rootfs_a;;
		bootslot=b:root=/dev/mmcblk0p41) n=rootfs_b;;
		*) return 0;;
	esac
	r=${root#root=}
	[ "$(sed -n 's/^PARTNAME=//p' "/sys/class/block/${r#/dev/}/uevent" 2>/dev/null)" = "$n" ] && echo "$r"
}

tu_manifest() { tar -xOf "$1" manifest 2>/dev/null | sed -n "s/^$2=//p" | head -n 1; }

tu_off() {
	local u=$(dd if="$1" bs=8 skip=5 count=1 2>/dev/null | hexdump -v -e '1/1 "%02x"' | sed 's/\(..\)\(..\)\(..\)\(..\)\(..\)\(..\)\(..\)\(..\)/\8\7\6\5\4\3\2\1/')
	[ "$(dd if="$1" bs=4 count=1 2>/dev/null)" = hsqs ] || return 1
	echo $(( (0x$u + 65535) / 65536 * 65536 ))
}

tu_kernel_matches() {
	local running
	running=$(sha256sum < /sys/kernel/notes 2>/dev/null | cut -d' ' -f1)
	[ "${#running}" = 64 ] && [ "$running" = "$1" ]
}

tu_unpack() {
	local img="$1" sha size fmt
	fmt=$(tu_manifest "$img" format); sha=$(tu_manifest "$img" sha256); size=$(tu_manifest "$img" size)
	[ "$fmt" = telstra-meteor2-612-p28-v2 ] || { tu_log "not a 6.12 upgrade file for this router"; return 74; }
	tu_kernel_matches "$(tu_manifest "$img" kernel)" || {
		tu_log "different kernel build; install boot and rootfs together via the slot trial"
		return 74
	}
	[ "$size" = $TU_SIZE ] && [ ${#sha} = 64 ] || { tu_log "the upgrade file's manifest is not valid"; return 74; }
	rm -f /tmp/telstra-new.img
	tar -xOf "$img" image.gz 2>/dev/null | zcat > /tmp/telstra-new.img 2>/dev/null
	[ "$(wc -c < /tmp/telstra-new.img 2>/dev/null)" = $TU_SIZE ] || { rm -f /tmp/telstra-new.img; tu_log "the image could not be unpacked (not enough memory, or a damaged file)"; return 1; }
	[ "$(sha256sum < /tmp/telstra-new.img | cut -d' ' -f1)" = "$sha" ] || { rm -f /tmp/telstra-new.img; tu_log "the image checksum is wrong"; return 1; }
	tu_off /tmp/telstra-new.img >/dev/null || { rm -f /tmp/telstra-new.img; tu_log "the image does not start with a system (squashfs)"; return 74; }
	return 0
}

tu_modules_match() {
	local running="$1" candidate="$2" module cur new
	set -- mt76.ko mt76-connac-lib.ko mt7915e.ko
	# Keep backports and the hardware drivers together on rootfs-only upgrades.
	for module in compat.ko cfg80211.ko mac80211.ko; do
		if [ -e "$running/$module" ] || [ -e "$candidate/$module" ]; then
			set -- "$@" compat.ko cfg80211.ko mac80211.ko
			break
		fi
	done
	# Older builds have flow offload built in. Reject a one-sided module.
	if [ -e "$running/nft_flow_offload.ko" ] || [ -e "$candidate/nft_flow_offload.ko" ]; then
		set -- "$@" nft_flow_offload.ko
	fi
	for module in "$@"; do
		[ -s "$running/$module" ] && [ -s "$candidate/$module" ] || return 1
		cur=$(sha256sum < "$running/$module") || return 1
		new=$(sha256sum < "$candidate/$module") || return 1
		[ -n "$cur" ] && [ "$cur" = "$new" ] || return 1
	done
	return 0
}

platform_check_image() {
	local t=$(tu_target) rc m kv mod_ok=0
	[ -n "$t" ] || { tu_log "expected Meteor2 on Linux 6.12 with matching bootslot, root and partition name; refusing"; return 74; }
	[ "$(blockdev --getsize64 "$t" 2>/dev/null)" = $TU_SIZE ] || { tu_log "$t is not the expected size"; return 74; }
	tu_unpack "$1"; rc=$?; [ $rc = 0 ] || return $rc
	kv=$(uname -r)
	m=/tmp/telstra-chk; mkdir -p $m
	if mount -t squashfs -o loop,ro /tmp/telstra-new.img $m 2>/dev/null; then
		[ -x $m/etc/preinit ] && grep -q bootguard $m/etc/preinit; rc=$?
		tu_kernel_matches "$(cat "$m/etc/telstra-kernel.sha256" 2>/dev/null)" &&\
			tu_modules_match "/lib/modules/$kv" "$m/lib/modules/$kv" && mod_ok=1
		umount $m
	else rc=1; fi
	rmdir $m 2>/dev/null; rm -f /tmp/telstra-new.img
	[ $rc = 0 ] || { tu_log "the new system lacks the start guard; refusing"; return 74; }
	[ $mod_ok = 1 ] || { tu_log "Kernel build or module in upgrade image does not match the running kernel ($kv); flash kernel+rootfs via slotA-trial-mac.sh instead"; return 74; }
	tu_log "upgrade file OK for $t"
	return 0
}

tu_inject() {
	local m=/tmp/telstra-newov saved=0
	[ -n "$UPGRADE_BACKUP" ] || { tu_log "no settings backup requested"; return 0; }
	[ -s "$UPGRADE_BACKUP" ] || return 1
	mkdir -p "$m" || return 1
	mount -t ext4 -o loop,offset="$1" /tmp/telstra-new.img "$m" 2>/tmp/telstra-mount.err || return 1
	if mkdir -p "$m/upper" && cp "$UPGRADE_BACKUP" "$m/upper/sysupgrade.tgz" && sync; then
		saved=1
	fi
	umount "$m" || return 1
	[ "$saved" = 1 ] || return 1
	tu_log "settings backup added for the first start"
}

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
	tu_inject "$no" || { tu_log "could not preserve settings; nothing written"; return 1; }
	c=$(( ( (oo > no ? oo : no) + mib - 1 ) / mib )); [ $c -ge 1 ] && [ $c -le 64 ] || { tu_log "unexpected layout (critical part $c MiB); nothing written"; return 1; }
	dd if="$t" of=/tmp/telstra-old.img bs=1M count=$c iflag=direct 2>/dev/null
	[ "$(wc -c < /tmp/telstra-old.img)" = $((c * mib)) ] || { tu_log "could not keep a copy of the present system; nothing written"; return 1; }
	blockdev --setrw "$t" 2>/dev/null; [ "$(blockdev --getro "$t")" = 0 ] || { tu_log "$t is read-only; nothing written"; return 1; }
	dd if="$t" of=/tmp/telstra-last.bin bs=1M skip=255 count=1 iflag=direct 2>/dev/null || return 1
	[ "$(wc -c < /tmp/telstra-last.bin)" = "$mib" ] || return 1
	a=$(sha256sum < /tmp/telstra-last.bin | cut -d' ' -f1)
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
	rm -f /tmp/telstra-new.img
	return 0
}
