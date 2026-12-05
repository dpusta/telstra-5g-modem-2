#!/bin/bash
# Downloads the official, publicly redistributable upstream Wi-Fi firmware (linux-firmware) and signed regulatory
# database (wireless-regdb) needed by openwrt612/build-mac.sh into kernel-port/out/wifi-firmware/.
set -euo pipefail
cd "$(dirname "$0")/.."
W=out/wifi-firmware
mkdir -p "$W/mediatek"
FW_BASE="https://git.kernel.org/pub/scm/linux/kernel/git/firmware/linux-firmware.git/plain/mediatek"
REG_BASE="https://git.kernel.org/pub/scm/linux/kernel/git/wens/wireless-regdb.git/plain"

for f in mt7915_rom_patch.bin mt7915_wm.bin mt7915_wa.bin; do
	[ -s "$W/mediatek/$f" ] || { echo "fetching $f..."; curl -fsSL "$FW_BASE/$f" -o "$W/mediatek/$f"; }
done
for f in regulatory.db regulatory.db.p7s; do
	[ -s "$W/$f" ] || { echo "fetching $f..."; curl -fsSL "$REG_BASE/$f" -o "$W/$f"; }
done
openssl cms -verify -inform DER -in "$W/regulatory.db.p7s" -content "$W/regulatory.db" -binary -noverify -out /dev/null 2>/dev/null \
	|| { echo "regulatory.db signature check failed"; exit 1; }
echo "upstream Wi-Fi firmware and signed regulatory.db ready in kernel-port/$W"
