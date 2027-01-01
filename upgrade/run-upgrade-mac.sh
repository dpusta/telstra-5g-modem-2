#!/bin/bash
# Upgrade the router from our image 4 to image 5 (or 5 -> newer) with OpenWrt's sysupgrade, keeping settings. Run on the Mac.
# usage: run-upgrade-mac.sh <dir with ONE upgrade file (*.bin) + upgrade-parts/>   DRYRUN=1: everything up to and including "sysupgrade --test", nothing written
set -u; umask 077; D=$1; R=192.168.1.1; OUT=$D/results-$(date +%Y%m%d-%H%M%S); mkdir -p "$OUT"
say(){ echo "[$(date +%H:%M:%S)] $*" | tee -a "$OUT/summary.txt"; }; stop(){ say "STOPPED: $*"; exit 1; }
S(){ timeout ${T:-60} ssh -q -F /dev/null -o PubkeyAuthentication=no -o PreferredAuthentications=none -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o ConnectTimeout=6 root@$R "$@" 2>/dev/null; }
(cd "$D" && shasum -a 256 -c SHA256SUMS >/dev/null) || stop "the files did not copy correctly"
UP=$(ls "$D"/*.bin 2>/dev/null); [ "$(echo "$UP" | grep -c .)" = 1 ] || stop "put exactly one upgrade file (*.bin) in $D"
NEWV=$(tar -xOf "$UP" manifest | sed -n "s/^version=//p"); [ -n "$NEWV" ] || stop "the upgrade file has no version"
got=$(S 'echo "$(sed -n "s/^DISTRIB_RELEASE=.\(.*\)./\1/p" /etc/openwrt_release) $(tr " " "\n" < /proc/cmdline | grep ^root=) $(tr "\0" "\n" < /proc/device-tree/compatible | grep -cx telstra,meteor2) $(sed -n s/^PARTNAME=//p /sys/class/block/mmcblk0p41/uevent) $(cat /etc/telstra-image 2>/dev/null || echo 4)"' </dev/null)
echo "$got" | grep -qE '^25\.12\.[67] root=/dev/mmcblk0p41 1 rootfs_b [0-9]+$' || stop "not the expected router/system: $got"
B0=$(S 'cat /proc/sys/kernel/random/boot_id' </dev/null); [ "$(S 'echo $(( $(cat /proc/sys/kernel/tainted) & 160 ))' </dev/null)" = 0 ] || stop "kernel crash flags are set; restart the router first"
S 'ubus call system watchdog' </dev/null | grep -q '"running"' || stop "watchdog not running"
say "router OK: our system, image $(echo $got | awk '{print $5}'), started from rootfs_b"
S 'sysupgrade -b /tmp/settings.tgz >/dev/null 2>&1 && cat /tmp/settings.tgz' </dev/null > "$OUT/settings-backup-PRIVATE.tgz"
tar -tzf "$OUT/settings-backup-PRIVATE.tgz" >/dev/null 2>&1 && say "settings backup saved on this Mac ($(tar -tzf "$OUT/settings-backup-PRIVATE.tgz" | wc -l | tr -d ' ') files): $OUT/settings-backup-PRIVATE.tgz" || stop "could not save a settings backup"
for f in sbin/upgraded sbin/sysupgrade lib/upgrade/stage2 lib/upgrade/do_stage2 lib/upgrade/platform.sh; do
	h=$(shasum -a 256 "$D/upgrade-parts/$f" | cut -d' ' -f1); cur=$(S "sha256sum /$f 2>/dev/null | cut -d' ' -f1" </dev/null)
	[ "$cur" = "$h" ] && continue
	S "cat > /$f.new && chmod $( [ $f = lib/upgrade/platform.sh ] && echo 644 || echo 755) /$f.new && [ \"\$(sha256sum < /$f.new | cut -d' ' -f1)\" = $h ] && mv /$f.new /$f" < "$D/upgrade-parts/$f" || stop "could not install /$f"
done
S 'rm -f /lib/upgrade/sysupgrade.backup-only; sync' </dev/null; say "upgrade parts in place (official OpenWrt 25.12.7 files + our platform.sh)"
S 'cat > /tmp/up.bin' < "$UP"; [ "$(S 'sha256sum < /tmp/up.bin | cut -d" " -f1' </dev/null)" = "$(shasum -a 256 "$UP" | cut -d' ' -f1)" ] || stop "the upgrade file did not copy correctly"
t=$(S 'sysupgrade --test /tmp/up.bin 2>&1; echo "rc=$?"' </dev/null); echo "$t" > "$OUT/test-mode.txt"
echo "$t" | grep -q "rc=0" && echo "$t" | grep -q "upgrade file OK for /dev/mmcblk0p41" && say "the router's own check accepts the upgrade file" || stop "the router's check refused the upgrade file: $(echo "$t" | grep telstra-upgrade | tail -1)"
[ -n "${DRYRUN:-}" ] && { S 'rm -f /tmp/up.bin /tmp/settings.tgz' </dev/null; say "DRY RUN finished: nothing was written (the upgrade parts stay installed; they do nothing by themselves)"; exit 0; }
say "UPGRADING NOW: the router writes the new system and restarts by itself. DO NOT UNPLUG IT for 5 minutes. Internet and Wi-Fi drop for about 3 minutes."
S 'setsid sysupgrade -v /tmp/up.bin > /tmp/upgrade.log 2>&1 < /dev/null &' </dev/null; T0=$(date +%s)
MS=000; [ "$(uname)" = Darwin ] || MS=""	# ping -W: milliseconds on a Mac, seconds on Linux
down=""; for i in $(seq 1 120); do ping -c 1 -W 1$MS $R >/dev/null 2>&1 || { down=1; break; }; sleep 2; done; [ -n "$down" ] && say "the router went down after $(( $(date +%s)-T0 ))s (restart)" || say "NOTE: the router never went down"
back=""; for i in $(seq 1 100); do [ "$(S 'echo up' </dev/null)" = up ] && { back=1; break; }; sleep 5; done
[ -n "$back" ] || stop "the router did not answer within about 8 minutes. Do not unplug it yet; wait 5 more minutes and check the lights"
B1=$(S 'cat /proc/sys/kernel/random/boot_id' </dev/null); [ "$B1" != "$B0" ] && say "the router restarted and answers after $(( $(date +%s)-T0 ))s" || say "NOTE: same start as before (no restart?)"
v=$(S 'cat /etc/telstra-image 2>/dev/null || echo 4' </dev/null); [ "$v" = "$NEWV" ] && say "PASS image $NEWV is running" || say "FAIL image $v is running (expected $NEWV)"
# the start guard marks a start successful after 90 s of healthy running; the settings area shows up in /proc/mounts after boot completes
for i in $(seq 1 36); do [ "$(S 'logread | grep -c "start marked as successful"' </dev/null)" -ge 1 ] 2>/dev/null && break; sleep 5; done
ck(){ [ "$2" = "$3" ] && say "PASS $1" || say "FAIL $1 (wanted '$2', got '$3')"; }
mt=""; for i in $(seq 1 24); do mt=$(S 'echo $(tr " " "\n" < /proc/cmdline | grep ^root=) $(awk "\$2==\"/\"{t=\$3} END{print t}" /proc/mounts) $(awk "\$2==\"/overlay\"{print \$3, substr(\$4,1,2)}" /proc/mounts)' </dev/null); [ "$mt" = "root=/dev/mmcblk0p41 overlay ext4 rw" ] && break; sleep 5; done
ck "runs from rootfs_b with its settings area" "root=/dev/mmcblk0p41 overlay ext4 rw" "$mt"
ck "settings kept (Wi-Fi names unchanged)" "$(tar -xzOf "$OUT/settings-backup-PRIVATE.tgz" etc/config/telstra_wifi | grep -c ssid) $(tar -xzOf "$OUT/settings-backup-PRIVATE.tgz" etc/config/telstra_wifi | md5)" "$(S 'grep -c ssid /etc/config/telstra_wifi' </dev/null) $(S 'cat /etc/config/telstra_wifi' </dev/null | md5)"
ck "settings backup cleaned up" absent "$(S '[ -e /sysupgrade.tgz ] && echo present || echo absent' </dev/null)"
ck "every listed driver loaded" "$(S 'grep -c . /etc/modules.d/10-telstra' </dev/null)" "$(S 'grep -c . /proc/modules' </dev/null)"
ck "Cellular page backend" telstra-cell "$(S 'ubus list telstra-cell' </dev/null)"
ck "mobile internet up" true "$(S 'ifstatus wan | jsonfilter -e @.up' </dev/null)"
ck "kernel crash flags clear" 0 "$(S 'echo $(( $(cat /proc/sys/kernel/tainted) & 160 ))' </dev/null)"
ck "start guard marked the start successful" 1 "$(S 'logread | grep -c "start marked as successful"' </dev/null)"
say "5G: $(S 'ubus call telstra-cell status | jsonfilter -e @.network.tech; echo "antennas: $(cat /tmp/antenna)"' </dev/null | tr '\n' ' ')"; say "lights: signal green=$(S 'cat /sys/class/leds/signal:green/brightness' </dev/null) red=$(S 'cat /sys/class/leds/signal:red/brightness' </dev/null) 5G=$(S 'cat /sys/class/leds/5g:signal/brightness' </dev/null)"
p=$(ping -c 10 -i 0.3 -W 2$MS 1.1.1.1 | grep -oE '[0-9.]+% packet loss'); ck "internet from this Mac" "0.0% packet loss" "$p"
S 'logread | grep -E "telstra-upgrade|config restore"' </dev/null > "$OUT/upgrade-log.txt"; say "finished"
