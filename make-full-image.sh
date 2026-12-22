#!/bin/bash
# usage: make-full-image.sh <root folder> <output image>: squashfs + two start-counter records + ready-made settings area (256 MiB)
set -euo pipefail
R=$1; O=$2; SZ=268435456; T=$(mktemp -d); Q=$T/sq.img; D=$T/data.ext4; pad=0
trap 'rm -f "$Q" "$D"; rmdir "$T"' EXIT
while :; do
	mksquashfs "$R" "$Q" -comp xz -b 256k -noappend -no-xattrs -root-owned -no-progress -quiet >/dev/null
	U=$(python3 -I -c 'import struct,sys;print(struct.unpack_from("<Q",open(sys.argv[1],"rb").read(96),40)[0])' "$Q"); OFF=$(( (U+65535)/65536*65536 ))
	[ $((OFF-U)) -ge 20480 ] && break
	pad=$((pad+1)); [ $pad -le 8 ] || { echo "could not make room for the start counter"; exit 1; }
	head -c $((pad*20000)) /dev/urandom > "$R/usr/share/image-padding"
done
L=$((SZ-OFF)); [ $L -gt 100000000 ] || { echo "image too large"; exit 1; }
truncate -s $L "$D"; mkfs.ext4 -q -F -L rootfs_data -m 0 -O ^metadata_csum,^metadata_csum_seed,^orphan_file,^64bit "$D"
truncate -s 0 "$O"; truncate -s $SZ "$O"; dd if="$Q" of="$O" conv=notrunc bs=1M status=none
for b in $((OFF-16384)) $((OFF-8192)); do printf '%-4096s' "TGUARD1 0 9" | dd of="$O" bs=4096 seek=$((b/4096)) conv=notrunc status=none; done
dd if="$D" of="$O" bs=64K seek=$((OFF/65536)) conv=notrunc,sparse status=none
echo "system $U bytes, counter records at $((OFF-16384)) and $((OFF-8192)), settings at $OFF, total $(stat -c %s "$O")"
