#!/bin/bash
# usage: build-full-extra.sh <root after build-full-hw.sh with HWNAT=1 FLASHIMG=1>: image 5 additions
#  - the Cellular page (LuCI) and its read-only modem tool (full/cell; telstra-at built from full/at/telstra-at.c)
#  - firmware upgrades from LuCI/sysupgrade for this router only (official OpenWrt 25.12.6 stage2/upgraded + full/upgrade/platform.sh)
#  - a clearer note on the Wi-Fi page
set -euo pipefail
R=$1; N=/b/new; C=/exp/full/cell; U=/exp/full/upgrade
[ -f "$R/bin/modem_status" ] || { echo "not a flash image root (FLASHIMG=1 missing)"; exit 1; }
# Cellular page
for f in usr/sbin/telstra-at usr/libexec/rpcd/telstra-cell usr/share/rpcd/acl.d/luci-app-telstra-cell.json usr/share/luci/menu.d/luci-app-telstra-cell.json www/luci-static/resources/view/telstra/cellular.js; do
	m=755; case $f in (*.js|*.json) m=644;; esac; install -D -m $m "$C/$f" "$R/$f"
done
# the modem tool is built from full/at/telstra-at.c by sdk-build.sh; the stamp records the source it was built from
[ -f /exp/out/telstra-at ] && [ "$(cat /exp/out/telstra-at.src-sha256 2>/dev/null)" = "$(sha256sum < /exp/full/at/telstra-at.c | cut -d' ' -f1)" ] || { echo "build telstra-at first (sdk-build.sh): missing or built from another source"; exit 1; }
install -D -m 755 /exp/out/telstra-at "$R/usr/libexec/telstra/telstra-at"
# antenna switch tool (full/gpio/telstra-gpio.c): the vendor mt_gpio file is read-only, so the switch needs /dev/gpiochip0
[ -f /exp/out/telstra-gpio ] || { echo "build telstra-gpio first"; exit 1; }
install -D -m 755 /exp/out/telstra-gpio "$R/usr/libexec/telstra/telstra-gpio"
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
