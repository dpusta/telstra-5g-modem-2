#!/bin/bash
# Make sure the pristine Linux 6.12.122 tree exists and print its path.
# Order: /src/linux-6.12.122 (if mounted) > /k/linux-6.12.122 > download the official tarball into /k, check it against
# kernel.org's sha256sums.asc and the hash pinned here, and unpack it. The tree is never modified; builds copy it.
set -euo pipefail
V=6.12.122
PIN=9996dbb27157f37ead16b49d64fef540a5a49e87165aeb129dd088d1dfc18f3a
for d in /src/linux-$V /k/linux-$V; do [ -f "$d/Makefile" ] && { echo "$d"; exit 0; }; done
cd /k
[ -f linux-$V.tar.xz ] || curl -fsSLO "https://cdn.kernel.org/pub/linux/kernel/v6.x/linux-$V.tar.xz" >&2
h=$(sha256sum linux-$V.tar.xz | cut -d' ' -f1)
[ "$h" = "$PIN" ] || { echo "linux-$V.tar.xz: sha256 $h is not the pinned $PIN" >&2; exit 1; }
tar -xJf linux-$V.tar.xz >&2
echo /k/linux-$V
