#!/bin/bash
# usage: openwrt612/make-upgrade.sh <raw 256 MiB rootfs_a image> <output .bin> <version> <kernel.notes>
# Creates the LuCI/sysupgrade tar (manifest + image.gz) for Linux 6.12 on slot A (format: telstra-meteor2-612-p28-v2).
set -euo pipefail
I=$1; O=$2; V=${3:-612}
test -s "$4" || { echo "missing kernel.notes" >&2; exit 1; }
K=$(shasum -a 256 "$4" | cut -d' ' -f1)
SZ=$(wc -c < "$I" | tr -d '[:space:]')
[ "$SZ" = 268435456 ] || { echo "image is not 256 MiB ($SZ)"; exit 1; }
SHA=$(shasum -a 256 "$I" 2>/dev/null | cut -d' ' -f1 || sha256sum "$I" | cut -d' ' -f1)
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
printf 'format=telstra-meteor2-612-p28-v2\nsize=268435456\nsha256=%s\nversion=%s\nkernel=%s\n' "$SHA" "$V" "$K" > "$T/manifest"
gzip -9nc "$I" > "$T/image.gz"
COPYFILE_DISABLE=1 tar -C "$T" -cf "$O" manifest image.gz
chmod 600 "$O"
shasum -a 256 "$O" | cut -c1-64 > "$O.sha256"
echo "upgrade file $(basename "$O"): $(wc -c < "$O" | tr -d '[:space:]') bytes, sha256 $(cat "$O.sha256")"
