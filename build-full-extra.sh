#!/bin/bash
# usage: build-full-extra.sh <root after build-full-hw.sh with HWNAT=1 FLASHIMG=1>: image 5 additions
#  - the Cellular page (LuCI) and its read-only modem tool (full/cell; telstra-at built from full/at/telstra-at.c)
#  - firmware upgrades from LuCI/sysupgrade for this router only (official OpenWrt 25.12.7 stage2/upgraded + full/upgrade/platform.sh)
#  - a clearer note on the Wi-Fi page
set -euo pipefail
R=$1; N=/b/new; C=/exp/full/cell; U=/exp/full/upgrade
grep -qx fibocom_pin_driver "$R/etc/modules.d/10-telstra" || { echo "not a flash image root (FLASHIMG=1 missing)"; exit 1; }
[ -f "$R/bin/modem_status" ] || [ "${NO_START_FILE:-}" = 1 ] || { echo "/bin/modem_status missing (NO_START_FILE=1 not set)"; exit 1; }
# Cellular page
for f in usr/sbin/telstra-at usr/libexec/rpcd/telstra-cell usr/share/rpcd/acl.d/luci-app-telstra-cell.json usr/share/luci/menu.d/luci-app-telstra-cell.json www/luci-static/resources/view/telstra/cellular.js; do
	m=755; case $f in (*.js|*.json) m=644;; esac; install -D -m $m "$C/$f" "$R/$f"
done
# the modem tool is built from full/at/telstra-at.c by sdk-build.sh; the stamp records the source it was built from
[ -f /exp/out/telstra-at ] && [ "$(cat /exp/out/telstra-at.src-sha256 2>/dev/null)" = "$(cat /exp/full/at/telstra-at.c /exp/full/at/mipc.h | sha256sum | cut -d' ' -f1)" ] || { echo "build telstra-at first (sdk-build.sh): missing or built from another source"; exit 1; }
install -D -m 755 /exp/out/telstra-at "$R/usr/libexec/telstra/telstra-at"
# antenna switch tool (full/gpio/telstra-gpio.c): the vendor mt_gpio file is read-only, so the switch needs /dev/gpiochip0
[ -f /exp/out/telstra-gpio ] || { echo "build telstra-gpio first"; exit 1; }
install -D -m 755 /exp/out/telstra-gpio "$R/usr/libexec/telstra/telstra-gpio"
# optional (FIBOCOM=1, after setup/prepare-fibocom.sh): use Fibocom's own builds for the vendor files the reseller firmware
# had rebuilt (Wi-Fi driver, conninfra, mtk_warp, gps, mtk_netagent, mipc_wan_cli, libmipc_msg) and take every library
# the vendor programs need from the same Fibocom package
if [ "${FIBOCOM:-}" = 1 ]; then
	F=/b/fibocom-root; KV=4.19.190; [ -d $F ] || { echo "run setup/prepare-fibocom.sh first"; exit 1; }
	while read -r h p; do [ "$(sha256sum < $F/$p | cut -d' ' -f1)" = "$h" ] || { echo "Fibocom file differs from the pinned one: $p"; exit 1; }; done < /exp/data/fibocom-na.list
	for m in conninfra mtk_warp gps_drv mt_wifi; do install -m 644 $F/lib/modules/$KV/$m.ko "$R/lib/modules/$KV/$m.ko"; done
	for b in mtk_netagent mipc_wan_cli; do install -m 755 $F/usr/bin/$b "$R/opt/telstra/bin/$b"; done
	for b in "$R"/opt/telstra/bin/*; do cmp -s "$b" "$F/usr/bin/${b##*/}" || { echo "not Fibocom's build: ${b##*/}"; exit 1; }; done
	rm -f "$R"/opt/telstra/lib/*
	need() { readelf -dW "$1" | sed -n 's/.*NEEDED.*\[\(.*\)\]/\1/p'; }
	have() { [ -e "$R/opt/telstra/lib/$1" ] || [ -e "$R/lib/$1" ] || [ -e "$R/usr/lib/$1" ]; }
	changed=1; while [ $changed = 1 ]; do changed=0
		for x in "$R"/opt/telstra/bin/* "$R"/opt/telstra/lib/*; do [ -f "$x" ] || continue
			for l in $(need "$x"); do
				case $l in libc.so|libgcc_s.so.1|libstdc++.so.6) have $l || { echo "base system lacks $l"; exit 1; }; continue;; esac
				[ -e "$R/opt/telstra/lib/$l" ] && continue
				src=$(find $F/lib $F/usr/lib -maxdepth 1 -name "$l" 2>/dev/null | head -1); [ -n "$src" ] || { echo "Fibocom package lacks $l (needed by ${x##*/})"; exit 1; }
				cp -L "$src" "$R/opt/telstra/lib/$l"; chmod 755 "$R/opt/telstra/lib/$l"; changed=1
			done; done; done
	echo "Fibocom builds in use: $(ls "$R"/opt/telstra/bin | tr '\n' ' ')/ libraries: $(ls "$R"/opt/telstra/lib | tr '\n' ' ')"
fi
# firmware upgrades: the official files that finalize.sh removed, unchanged, plus our platform.sh
for f in sbin/upgraded sbin/sysupgrade lib/upgrade/stage2 lib/upgrade/do_stage2; do install -m 755 "$N/$f" "$R/$f"; done
rm -f "$R/lib/upgrade/sysupgrade.backup-only"
install -m 644 "$U/platform.sh" "$R/lib/upgrade/platform.sh"
echo "${VERSION:-5}" > "$R/etc/telstra-image"
# Wi-Fi page: make the "applies after a restart" rule impossible to miss
W="$R/www/luci-static/resources/view/telstra/wifi.js"
grep -q "return m.render();" "$W" || { echo "wifi.js changed unexpectedly"; exit 1; }
sed -i "s#\t\treturn m.render();#\t\treturn m.render().then(function(n) { n.insertBefore(E('div', { 'class': 'alert-message warning' }, _('Saved Wi-Fi settings take effect only after the router restarts (System > Reboot). \"No changes\" after saving is normal: the settings are saved.')), n.firstChild); return n; });#" "$W"
grep -q "alert-message warning" "$W" || { echo "Wi-Fi note not added"; exit 1; }
sh -n "$R/lib/upgrade/platform.sh"; sh -n "$R/usr/libexec/rpcd/telstra-cell"
echo "image additions done (version ${VERSION:-5})"
