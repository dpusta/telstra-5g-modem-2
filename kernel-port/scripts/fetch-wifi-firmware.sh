#!/bin/bash
# Downloads the official, publicly redistributable upstream Wi-Fi firmware (linux-firmware) and signed regulatory
# database (wireless-regdb) needed by openwrt612/build-mac.sh into kernel-port/out/wifi-firmware/. Fixed upstream
# commits, checked against the hashes below. To update: change the commit and the hashes, and test Wi-Fi on the router.
set -euo pipefail
cd "$(dirname "$0")/.."
W=out/wifi-firmware
mkdir -p "$W/mediatek"
FW_BASE="https://git.kernel.org/pub/scm/linux/kernel/git/firmware/linux-firmware.git/plain/mediatek"
FW_COMMIT=685ea4d59f01eb34b6b3587b84db88bf2987462d
REG_BASE="https://git.kernel.org/pub/scm/linux/kernel/git/wens/wireless-regdb.git/plain"
REG_COMMIT=389b9b702cf9018e9a9078ccc4fa8eaae2e054e3

for f in mt7915_rom_patch.bin mt7915_wm.bin mt7915_wa.bin; do
	[ -s "$W/mediatek/$f" ] || { echo "fetching $f..."; curl -fsSL "$FW_BASE/$f?id=$FW_COMMIT" -o "$W/mediatek/$f"; }
done
for f in regulatory.db regulatory.db.p7s; do
	[ -s "$W/$f" ] || { echo "fetching $f..."; curl -fsSL "$REG_BASE/$f?id=$REG_COMMIT" -o "$W/$f"; }
done
while read -r h f; do
	[ "$(openssl dgst -sha256 -r "$W/$f" | cut -c1-64)" = "$h" ] || { echo "kernel-port/$W/$f is not the pinned file (delete it to download it again)"; exit 1; }
done <<'E'
89fae20235b31400abc5558200d66951a119801ff4a5d6e19d3550cadc7a75d8 mediatek/mt7915_rom_patch.bin
93ada741ec11b8a8c12dde51dd1c54e05ef860a9d0c79cebea0a8c3089aa550c mediatek/mt7915_wm.bin
c28a3279fcdbd22f3ae34fa5c2adef3617015d1142b46ba8fa388beda7d968a0 mediatek/mt7915_wa.bin
7e236caecd939c8ec98be4870bf30422f28ffef2565a38aaaa2d9ddabd0c2641 regulatory.db
50332f0db09b8bcc719235ec4985c27377f2cc2f42abb7b5dcf951866c5a888a regulatory.db.p7s
E
# the kernel itself accepts the database only if one of its built-in keys signed it; this catches a mismatched pair
openssl cms -verify -inform DER -in "$W/regulatory.db.p7s" -content "$W/regulatory.db" -binary -noverify -out /dev/null 2>/dev/null \
	|| { echo "regulatory.db signature check failed"; exit 1; }
echo "upstream Wi-Fi firmware and signed regulatory.db ready in kernel-port/$W"
