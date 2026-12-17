#!/bin/bash
# usage: build-ram-full.sh <output.tgz> [list of original files]: the full system for the memory test, WITHOUT any original vendor file.
# The switch copies those from the router's own read-only system and checks each one against the list inside.
set -euo pipefail
OUT=$1; LIST=${2:-}; T=$(mktemp -d); R=$T/r; bash /exp/build-full-base.sh $R >/dev/null; bash /exp/build-full-hw.sh $R >/dev/null
# memory tests only: another name for 2.4 GHz, so the test computer can choose the band
if [ -n "${SSID24:-}" ]; then sed -i "/radio24/,/channel/s/option ssid 'OpenWrt'/option ssid '$SSID24'/" $R/etc/config/telstra_wifi; [ "$(grep -c "option ssid '$SSID24'" $R/etc/config/telstra_wifi) $(grep -c "option ssid 'OpenWrt'" $R/etc/config/telstra_wifi)" = "1 1" ] || { echo "the 2.4 GHz name was not set"; exit 1; }; fi
mkdir -p $R/ram; V=$T/vendor; mkdir $V; : > $T/list
take(){ h=$(sha256sum "$R/$2" | cut -d' ' -f1); echo "$h $1 $2" >> $T/list; mkdir -p "$V/$(dirname "$2")"; mv "$R/$2" "$V/$2"; }
while read -r h p; do case "$p" in usr/bin/*) take $p opt/telstra/bin/${p##*/};; *) take $p opt/telstra/lib/${p##*/};; esac; done < /exp/ram/modem.list
take usr/bin/thermal_core opt/telstra/bin/thermal_core; take etc/thermal/thermal.conf etc/thermal/thermal.conf; take etc/config/netagent etc/config/netagent
take lib/firmware/mt7915_patch_e2_hdr.bin lib/firmware/mt7915_patch_e2_hdr.bin
# the 2.5G WAN socket's PHY program and its firmware files (etc/init.d/telstra-phy), if the build had them
if [ -e $R/opt/telstra/bin/aqrd ]; then take usr/bin/aqrd opt/telstra/bin/aqrd; for f in AQRFWID24163_VER926.cld aqr112c_spi_flash_ok.cld; do take etc/$f etc/$f; done; fi
for k in 1 2; do take etc/wireless/mediatek/mt7915.$k.dat usr/share/telstra/mt7915.$k.dat; done
take etc/wireless/l1profile.dat etc/wireless/l1profile.dat
for f in mt7615e-sku.dat mt7615e-sku-bf.dat; do take etc/wireless/mediatek/$f etc/wireless/mediatek/$f; echo "$(sha256sum "$V/etc/wireless/mediatek/$f" | cut -d' ' -f1) etc/wireless/mediatek/$f rom/etc/wireless/mediatek/$f" >> $T/list; done
# cold-start test: nothing is loaded yet, so the drivers are needed too. They are copied from the router's own read-only system and checked.
if [ -n "${COLD:-}" ]; then
 : > $R/ram/want-cold
 KV=4.19.190; while read -r m; do cmp -s $R/lib/modules/$KV/$m.ko /b/root/lib/modules/$KV/$m.ko || { echo "driver $m is not the original one"; exit 1; }; take lib/modules/$KV/$m.ko lib/modules/$KV/$m.ko; done < /exp/data/modules.order
 if [ "$COLD" = hwnat ]; then echo "$(sha256sum /b/root/lib/modules/$KV/hw_nat.ko | cut -d' ' -f1) lib/modules/$KV/hw_nat.ko lib/modules/$KV/hw_nat.ko" >> $T/list; sed -i 's/^mtk_warp$/mtk_warp\nhw_nat/' $R/etc/modules.d/10-telstra; [ "$(grep -A1 -x mtk_warp $R/etc/modules.d/10-telstra | tail -1)" = hw_nat ] || { echo "hw_nat was not added"; exit 1; }; fi
 [ "$(grep -c '\.ko ' $T/list)" = "$(wc -l < $R/etc/modules.d/10-telstra)" ] || { echo "the driver lists differ"; exit 1; }
fi
# memory tests only: the original NAT tool, copied from the router's own read-only system and checked like the others
if [ -n "${NOHWNAT:-}" ]; then echo "$(sha256sum /b/root/usr/bin/hwnat | cut -d' ' -f1) usr/bin/hwnat opt/telstra/bin/hwnat" >> $T/list; : > $R/ram/want-nohwnat; fi
[ -n "$LIST" ] && bash "$LIST" "$T/list" "$R"
install -m 644 $T/list $R/ram/full.list; : > $R/ram/want-full
# the drivers are already loaded; nothing here may touch the start counter
[ -n "${COLD:-}" ] || { mv $R/lib/modules $V/modules; mv $R/etc/modules.d/10-telstra $V/; }; unlink $R/etc/rc.d/S99bootguard
[ -z "$(find $R/opt/telstra -type f) $(find $R -name '*.ko')" ] || [ "$(find $R/opt/telstra -type f | wc -l)$(find $R -name '*.ko' | wc -l)" = 00 ] || { echo "vendor files are still in the image"; exit 1; }
bash /exp/ram/make-tgz.sh $R $OUT; echo "original files to take from the router: $(wc -l < $T/list)"
