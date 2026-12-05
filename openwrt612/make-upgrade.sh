#!/bin/bash
# usage: openwrt612/make-upgrade.sh <raw 256 MiB rootfs_a image> <output .bin> [version]
# Creates the LuCI/sysupgrade tar (manifest + image.gz) for Linux 6.12 on slot A (format: telstra-meteor2-612-p28-v1).
set -euo pipefail
I=$1; O=$2; V=${3:-612}
SZ=$(stat -f %z "$I" 2>/dev/null || stat -c %s "$I")
[ "$SZ" = 268435456 ] || { echo "image is not 256 MiB ($SZ)"; exit 1; }
SHA=$(shasum -a 256 "$I" 2>/dev/null | cut -d' ' -f1 || sha256sum "$I" | cut -d' ' -f1)
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
printf 'format=telstra-meteor2-612-p28-v1\nsize=268435456\nsha256=%s\nversion=%s\n' "$SHA" "$V" > "$T/manifest"
gzip -9nc "$I" > "$T/image.gz"
COPYFILE_DISABLE=1 tar -C "$T" -cf "$O" manifest image.gz
chmod 600 "$O"
shasum -a 256 "$O" | cut -c1-64 > "$O.sha256"
echo "upgrade file $(basename "$O"): $(stat -f %z "$O" 2>/dev/null || stat -c %s "$O") bytes, sha256 $(cat "$O.sha256")"
