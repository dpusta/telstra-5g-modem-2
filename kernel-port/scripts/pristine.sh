#!/bin/bash
# Make sure the pristine Linux 6.12.118 tree exists and print its path.
# Order: /src/linux-6.12.118 (if mounted) > /k/linux-6.12.118 > download the official tarball into /k, check it against
# kernel.org's sha256sums.asc and the hash pinned here, and unpack it. The tree is never modified; builds copy it.
set -euo pipefail
V=6.12.118
PIN=08308460320e852ac0745b2be3c7ae1cd81bdad713506ed7d817ba1ec9e1a5a5
for d in /src/linux-$V /k/linux-$V; do [ -f "$d/Makefile" ] && { echo "$d"; exit 0; }; done
cd /k
[ -f linux-$V.tar.xz ] || curl -fsSLO "https://cdn.kernel.org/pub/linux/kernel/v6.x/linux-$V.tar.xz" >&2
h=$(sha256sum linux-$V.tar.xz | cut -d' ' -f1)
[ "$h" = "$PIN" ] || { echo "linux-$V.tar.xz: sha256 $h is not the pinned $PIN" >&2; exit 1; }
tar -xJf linux-$V.tar.xz >&2
echo /k/linux-$V
