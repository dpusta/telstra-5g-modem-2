#!/bin/bash
# usage: make-upgrade.sh <raw 256 MiB image> <output .bin>: the upgrade file for LuCI/sysupgrade (a tar: manifest + image.gz)
set -euo pipefail
I=$1; O=$2; T=$(mktemp -d); [ "$(stat -c %s "$I")" = 268435456 ] || { echo "image is not 256 MiB"; exit 1; }
printf 'format=telstra-meteor2-p41-v1\nsize=268435456\nsha256=%s\nversion=%s\n' "$(sha256sum < "$I" | cut -d' ' -f1)" "${VERSION:-5}" > $T/manifest
gzip -9nc "$I" > $T/image.gz; tar -C $T --owner=0 --group=0 --numeric-owner -cf "$O" manifest image.gz; rm -rf $T
echo "upgrade file $(basename "$O"): $(stat -c %s "$O") bytes, sha256 $(sha256sum < "$O" | cut -d' ' -f1)"
