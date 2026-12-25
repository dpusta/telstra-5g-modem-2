#!/bin/bash
# Make /k/linux/.config: arm64 defconfig, every other arm64 platform off, then config/meteor2.config on top.
# usage (in /k/linux, inside the build container): [PROFILE=name] config.sh [initramfs list file]
# PROFILE=name adds config/name.config on top; its lines override the same symbol in meteor2.config.
# Each line of the fragment is checked in the final .config afterwards (olddefconfig silently overrides options whose
# dependencies are missing, and "--disable" does not stick for some "default y" symbols), so a mismatch stops here.
set -euo pipefail
F=/k/fragment.config
# a profile file may start with "#include <other profile>" lines: those come first, then the profile itself
profile_files() { [ -n "${PROFILE:-}" ] || return 0; for i in $(sed -n 's/^#include //p' /p/config/$PROFILE.config); do echo /p/config/$i.config; done; echo /p/config/$PROFILE.config; }
rtc_config() { if [ "${PROFILE:-}" = openwrt ] && [ "${MT6330_RTC:-0}" = 1 ]; then echo /p/config/mt6330-rtc.config; fi; }
# merge the fragments: the last line for a symbol wins, in first-seen order; comments dropped
awk 'function key(l){ if (l ~ /^CONFIG_[A-Za-z0-9_]+=/) { sub(/=.*/, "", l); return l }
                      if (l ~ /^# CONFIG_[A-Za-z0-9_]+ is not set/) { split(l, a, " "); return a[2] } return "" }
     { k = key($0); if (k == "") next; if (!(k in v)) o[n++] = k; v[k] = $0 }
     END { for (i = 0; i < n; i++) print v[o[i]] }' /p/config/meteor2.config $(profile_files) $(rtc_config) > "$F"
make ARCH=arm64 defconfig >/dev/null
plat=$(sed -n 's/^config \(ARCH_[A-Z0-9_]*\)$/\1/p' arch/arm64/Kconfig.platforms | grep -vx ARCH_MEDIATEK)
args=(); for p in $plat; do args+=(--disable "$p"); done
while IFS= read -r l; do
	case $l in
	CONFIG_*=y) args+=(--enable "${l%%=*}");;
	CONFIG_*=m) args+=(--module "${l%%=*}");;
	CONFIG_*=\"*\") v=${l#*=}; v=${v#\"}; v=${v%\"}; args+=(--set-str "${l%%=*}" "$v");;
	CONFIG_*=-[0-9]*|CONFIG_*=[0-9]*) args+=(--set-val "${l%%=*}" "${l#*=}");;
	"# CONFIG_"*" is not set") n=${l#\# }; args+=(--disable "${n%% *}");;
	esac
done < "$F"
if [ -n "${1:-}" ]; then args+=(--set-str INITRAMFS_SOURCE "$1"); else args+=(--set-str INITRAMFS_SOURCE ""); fi
./scripts/config "${args[@]}"
if [ "${PROFILE:-}" = openwrt ]; then
    # Forget defconfig gadget and storage controllers before enabling the
    # Meteor2 host. Otherwise unrelated drivers select devfreq and dual role.
    ./scripts/config --disable USB_SUPPORT --disable SCSI
    make ARCH=arm64 olddefconfig >/dev/null
    ./scripts/config "${args[@]}"
fi
make ARCH=arm64 olddefconfig >/dev/null
bad=0
while IFS= read -r l; do
	case $l in
	CONFIG_*=*) grep -qxF "$l" .config || { echo "config: wanted $l, got: $(grep -E "^${l%%=*}=|^# ${l%%=*} is not set" .config || echo absent)"; bad=1; };;
	"# CONFIG_"*" is not set") n=${l#\# }; n=${n%% *}; if grep -q "^$n=" .config; then echo "config: wanted $n off, got $(grep "^$n=" .config)"; bad=1; fi;;
	esac
done < "$F"
for p in $plat; do if grep -q "^CONFIG_$p=y" .config; then echo "config: platform $p is still on"; bad=1; fi; done
[ $bad = 0 ] && echo "config: all $(grep -c '^CONFIG_\|^# CONFIG_' "$F") fragment lines hold; other platforms off ($(echo $plat | wc -w))"
exit $bad
