#!/bin/bash
# Common first step of every build: pristine 6.12.122 -> /k/linux, the backport/ overlay, apply.py, then the config.
# usage (inside the build container): prepare.sh [initramfs list file]
set -euo pipefail
P=$(bash /p/scripts/pristine.sh)
mkdir -p /k/linux
# puts every patched file back to pristine (build outputs stay, so builds are incremental). By content, and with the
# current time on what it rewrites: with -a (times kept) a file put back to pristine looked older than its object,
# so make reused the object built from the patched version (owrt8 kept the 3 s watchdog of the stage markers).
rsync -rlD --checksum "$P"/ /k/linux/
# rsync restores existing kernel files but leaves files created from /dev/null.
# Reset only these generated sources, including when switching MED off. Keep
# the object cache and all unrelated files in the incremental build tree.
reset_med_sources() {
    local src=$1 tree=$2 path
    for path in drivers/misc/mediatek/medmcu/{Makefile,include/medmcu_ipi_pin.h,med_desc.h,med_layout.h,transport.c} \
                include/linux/mt6890_med.h; do
        if [ -e "$src/$path" ]; then
            echo "unexpected MED file in pristine sources: $path" >&2
            return 1
        fi
        rm -f -- "$tree/$path"
    done
}
reset_med_sources "$P" /k/linux
cp -r /p/backport/. /k/linux/
python3 /p/scripts/apply.py
if [ "${PROFILE:-}" = openwrt ]; then
    (cd /k/linux && bash /p/scripts/prepare-buttons.sh /k/buttons-25.12.7)
    python3 /p/scripts/meteor2_kaslr.py
    if [ "${OPENWRT_WIFI:-0}" = 1 ]; then
        source /p/scripts/wifi/openwrt.sh
        owrt_git show "$rev:target/linux/generic/pending-6.12/731-net-permit-ieee80211_ptr-even-with-no-CFG82111-suppo.patch" |
            patch --batch --fuzz=0 -p1 -d /k/linux
    fi
    (cd /k/linux && sha256sum -c /p/scripts/mt6890-ppe.inputs &&
        patch --batch --fuzz=0 -p1 < /p/scripts/mtk-wdt-restart.patch &&
        patch --batch --fuzz=0 -p1 < /p/scripts/mt6890-ppe.patch &&
        patch --batch --fuzz=0 -p1 < /p/scripts/mt6890-wed.patch &&
        patch --batch --fuzz=0 -p1 < /p/scripts/mt6890-wo.patch &&
        patch --batch --fuzz=0 -p1 < /p/scripts/mt6890-wo-restart.patch &&
        patch --batch --fuzz=0 -p1 < /p/scripts/mt6890-wo-mid-ready.patch &&
        patch --batch --fuzz=0 -p1 < /p/scripts/mt76-rx-amsdu.patch)
    if [ "${MT6890_MED:-0}" = 1 ]; then
        (cd /k/linux &&
            patch --batch --fuzz=0 -p1 < /p/scripts/mt6890-med.patch &&
            patch --batch --fuzz=0 -p1 < /p/scripts/mt6890-med-flows.patch &&
            patch --batch --fuzz=0 -p1 < /p/scripts/mt6890-med-restart.patch &&
            patch --batch --fuzz=0 -p1 < /p/scripts/mt6890-med-start.patch &&
            patch --batch --fuzz=0 -p1 < /p/scripts/mt6890-med-block.patch)
        if [ "${OPENWRT_WIFI:-0}" = 1 ]; then
            patch --batch --forward --fuzz=0 -p1 -d /k/linux < /p/scripts/wifi/med-wed.patch
        fi
        patch --batch --forward --fuzz=0 -p1 -d /k/linux < /p/scripts/mt6890-wo-quiesce.patch
    fi
    echo '#include "mt6890-meteor2-usb.dtsi"' >> /k/linux/arch/arm64/boot/dts/mediatek/mt6890-meteor2.dts
fi
cd /k/linux
bash /p/scripts/config.sh "${1:-}"
