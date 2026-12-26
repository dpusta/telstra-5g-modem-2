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
cp -r /p/backport/. /k/linux/
python3 /p/scripts/apply.py
if [ "${PROFILE:-}" = openwrt ]; then
    python3 /p/scripts/meteor2_kaslr.py
    (cd /k/linux && sha256sum -c /p/scripts/mt6890-ppe.inputs &&
        patch --batch --fuzz=0 -p1 < /p/scripts/mt6890-ppe.patch &&
        patch --batch --fuzz=0 -p1 < /p/scripts/mt6890-wed.patch &&
        patch --batch --fuzz=0 -p1 < /p/scripts/mt6890-wo.patch &&
        patch --batch --fuzz=0 -p1 < /p/scripts/mt6890-wo-restart.patch &&
        patch --batch --fuzz=0 -p1 < /p/scripts/mt76-rx-amsdu.patch)
    if [ "${MT6890_MED:-0}" = 1 ]; then
        (cd /k/linux &&
            patch --batch --fuzz=0 -p1 < /p/scripts/mt6890-med.patch &&
            patch --batch --fuzz=0 -p1 < /p/scripts/mt6890-med-flows.patch)
    fi
    echo '#include "mt6890-meteor2-usb.dtsi"' >> /k/linux/arch/arm64/boot/dts/mediatek/mt6890-meteor2.dts
fi
cd /k/linux
bash /p/scripts/config.sh "${1:-}"
