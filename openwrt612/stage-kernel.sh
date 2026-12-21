#!/bin/bash
# Stage exactly one OpenWrt kernel build into a fresh rootfs.
set -euo pipefail
ko=${1:?kernel output}
root=${2:?staging root}
kv=6.12.122
grep -q "^# Linux/arm64 6[.]12[.]122 Kernel Configuration" "$ko/config"
test -s "$ko/kernel.notes"
(cd "$ko" && shasum -a 256 -c SHA256SUMS)
dest="$root/lib/modules/$kv"
mkdir -p "$dest" "$root/etc"
module() {
    LC_ALL=C grep -aq 'vermagic=6[.]12[.]122 ' "$1"
    tail -c 28 "$1" | grep -q 'Module signature appended'
    install -m 644 "$1" "$2"
}
for name in mt76 mt76-connac-lib mt7915e; do
    module "$ko/modules/$name.ko" "$dest/$name.ko"
done
shasum -a 256 "$ko/kernel.notes" | cut -c1-64 > "$root/etc/telstra-kernel.sha256"
if [ -n "${GNSS_RUNTIME:-}" ]; then
    # Only accept a private runtime prepared separately from the factory image.
    test -x "$GNSS_RUNTIME/mnld"
    test -x "$GNSS_RUNTIME/receiver"
    test -s "$GNSS_RUNTIME/lib/libgnsshal.so"
    (cd "$ko" && shasum -a 256 -c GNSS-SHA256SUMS)
    module "$ko/conninfra.ko" "$dest/conninfra.ko"
    module "$ko/gps_drv.ko" "$dest/gps_drv.ko"
    cp -R kernel-port/gnss/files/. "$root/"
    dir="$root/opt/fg360-gnss"
    module "$ko/power/vcn18.ko" "$dir/vcn18.ko"
    cp -R "$GNSS_RUNTIME/lib" "$dir/"
    install -m 755 "$GNSS_RUNTIME/mnld" "$dir/mnld"
    install -m 755 "$GNSS_RUNTIME/receiver" "$dir/receiver"
    mkdir -p "$root/etc/rc.d"
    ln -sf ../init.d/fg360-gnss-driver "$root/etc/rc.d/S99fg360-gnss-driver"
fi
