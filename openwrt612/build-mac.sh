#!/bin/bash
# Clean OpenWrt 25.12.6 for the Telstra 5G Modem 2 on our Linux 6.12 kernel (slot A). Run on the host (needs Docker).
#   usage: openwrt612/build-mac.sh <image 8 root folder OR raw telstra-image8-PRIVATE.img> [version]
# Inputs: image 8's own tools (modem programs, Cellular page, telstra-at/-gpio, scripts), openwrt612/files (the 6.12
# replacements), the 6.12 kernel's Wi-Fi modules (kernel-port/out/openwrt/modules) and its config (to check the
# drivers the packages expect are built in). No settings of any router are included.
# Output: out/telstra-owrt612-<version>-PRIVATE.img (256 MiB, for rootfs_a) + out/telstra-owrt612-<version>-upgrade-PRIVATE.bin
set -euo pipefail
cd "$(dirname "$0")/.."
I8=${1:?image 8 root folder or raw image 8 .img}; V=${2:-18}; C=${BUILD_CONTAINER:-telstra-build}
[ -f out/telstra-bands ] && [ -s out/telstra-bands ] && [ -x out/telstra-bands ] || {
	echo "Missing or non-executable out/telstra-bands. Run ./build.sh setup with your rootfs_b image first." >&2
	exit 1
}
KO=kernel-port/out/openwrt
[ -f "$KO/config" ] && ls "$KO"/modules/mt7915e.ko >/dev/null || { echo "build (or download) the openwrt 6.12 kernel into $KO first"; exit 1; }
[ -s kernel-port/out/wifi-firmware/regulatory.db.p7s ] || bash kernel-port/scripts/fetch-wifi-firmware.sh
[ -s openwrt612/work/telstra-kernel-612.apk ] || bash openwrt612/make-stub-apk.sh
docker start "$C" >/dev/null
S=$(mktemp -d); trap 'rm -rf "$S"' EXIT; R=$S/root; mkdir -p "$R"
if [ -f "$I8" ]; then
	echo "extracting image 8 rootfs from $I8 inside $C..."
	docker exec "$C" rm -rf /b/i8-ext /b/i8.img
	docker cp "$I8" "$C:/b/i8.img"
	docker exec "$C" sh -c 'unsquashfs -no-xattrs -d /b/i8-ext /b/i8.img >/dev/null && rm -f /b/i8.img'
	docker cp "$C:/b/i8-ext" "$S/i8"
	docker exec "$C" rm -rf /b/i8-ext
	I8="$S/i8"
fi
# 1. image 8's tools, exactly as shipped
for p in opt/telstra etc/thermal/thermal.conf etc/config/netagent \
	etc/init.d/telstra-data etc/init.d/telstra-modem etc/init.d/telstra-antenna etc/init.d/telstra-leds \
	usr/sbin/telstra-antenna usr/sbin/telstra-at usr/sbin/telstra-cli usr/sbin/telstra-data usr/sbin/telstra-sigs usr/sbin/telstra-state \
	usr/libexec/telstra/telstra-at usr/libexec/telstra/telstra-gpio usr/libexec/rpcd/telstra-cell \
	usr/share/luci/menu.d/luci-app-telstra-cell.json usr/share/rpcd/acl.d/luci-app-telstra-cell.json \
	www/luci-static/resources/protocol/telstra.js www/luci-static/resources/view/telstra/cellular.js; do
	[ -e "$I8/$p" ] || { echo "image 8 lacks $p"; exit 1; }
	mkdir -p "$R/$(dirname "$p")"; cp -a "$I8/$p" "$R/$p"
done
# 2. the Cellular page from this repo (image 8 ships an older copy), then the 6.12 replacements and additions
for p in usr/libexec/rpcd/telstra-cell usr/share/luci/menu.d/luci-app-telstra-cell.json usr/share/rpcd/acl.d/luci-app-telstra-cell.json \
	www/luci-static/resources/view/telstra/cellular.js; do cp -a "full/cell/$p" "$R/$p"; done
cp -a openwrt612/files/. "$R/"
install -m 755 out/telstra-bands "$R/usr/libexec/telstra/telstra-bands"
# 3. MT7915 firmware (linux-firmware, kernel.org; OpenWrt 25.12 has no package of it for this target)
W=kernel-port/out/wifi-firmware/mediatek; mkdir -p "$R/lib/firmware/mediatek"
for f in mt7915_rom_patch.bin mt7915_wm.bin mt7915_wa.bin; do cp "$W/$f" "$R/lib/firmware/mediatek/"; done
# the official signed regulatory database (wireless-regdb, signed by wens, whose key the kernel has)
openssl cms -verify -inform DER -in "${W%/mediatek}/regulatory.db.p7s" -content "${W%/mediatek}/regulatory.db" -binary -noverify -out /dev/null 2>/dev/null || { echo "regulatory.db signature does not verify"; exit 1; }
cp "${W%/mediatek}/regulatory.db" "${W%/mediatek}/regulatory.db.p7s" "$R/lib/firmware/"
# 4. the kernel's Wi-Fi modules (everything else is built in)
KV=$(sed -n 's/^# Linux\/arm64 \([^ ]*\) Kernel Configuration$/\1/p' "$KO/config"); [ -n "$KV" ] || KV=6.12.118
mkdir -p "$R/lib/modules/$KV"; cp "$KO"/modules/*.ko "$R/lib/modules/$KV/"
cp "$KO/config" "$S/kernel.config"
cp openwrt612/build-in-container.sh openwrt612/work/telstra-kernel-612.apk "$S/"
echo "staged: $(find "$R" -type f | wc -l) files, kernel $KV"
docker exec "$C" rm -rf /b/stage612; docker cp "$S/." "$C:/b/stage612"
docker exec -e VERSION="612-$V" "$C" bash /b/stage612/build-in-container.sh
mkdir -p out; O=out/telstra-owrt612-$V-PRIVATE.img
docker cp "$C:/b/out612/image.img" "$O"; chmod 600 "$O"
shasum -a 256 "$O" | cut -c1-64 > "$O.sha256"; echo "image: $O ($(stat -f %z "$O" 2>/dev/null || stat -c %s "$O") bytes) sha256 $(cat "$O.sha256")"
bash openwrt612/make-upgrade.sh "$O" "out/telstra-owrt612-$V-upgrade-PRIVATE.bin" "612-$V"
