#!/bin/sh
# Runs on the CURRENT system. Starts another system from memory. Writes nothing to storage.
# usage: ram-switch.sh <system.tgz> <sha256> <seconds until automatic restart>
IMG="$1"; SUM="$2"; SEC="$3"; N=/tmp/ramsys; G=/tmp/ramguard
# a file inside the folder can still be open here, so fall back to a delayed unmount (memory only)
die() { echo "STOPPED: $*"; umount "$N" 2>/dev/null || umount -l "$N" 2>/dev/null; exit 1; }
[ "$(id -u)" = 0 ] || die "not root"
case "$IMG" in /tmp/*) ;; *) die "file must be in /tmp (memory)";; esac
case "$SEC" in ''|*[!0-9]*) die "bad time limit";; esac
[ "$SEC" -ge 60 ] && [ "$SEC" -le 3600 ] || die "time limit must be 60-3600 seconds"
[ -f "$IMG" ] && [ "$(sha256sum "$IMG" | cut -d' ' -f1)" = "$SUM" ] || die "file is missing or its checksum is wrong"
[ ! -e "$N" ] && [ ! -e "$G" ] || die "an earlier attempt is still in memory; restart first"
[ "$(awk '/^MemAvailable/{print int($2/1024)}' /proc/meminfo)" -ge 300 ] || die "not enough free memory"
mkdir -p "$N" "$G" && mount -t tmpfs -o size=200M,mode=755 ramsys "$N" || die "could not create memory folder"
tar -xzf "$IMG" -C "$N" || die "could not unpack"
for f in sbin/upgraded ram/pivot.sh ram/start.sh sbin/init bin/busybox lib/libc.so lib/libgcc_s.so.1 usr/sbin/blockdev; do [ -s "$N/$f" ] || die "missing $f"; done
[ -x "$N/sbin/upgraded" ] && [ -x "$N/sbin/init" ] && chroot "$N" /bin/busybox true || die "new system cannot run here"
echo "$SEC" > "$N/ram/timeout"
# optional one-time public key made by the computer running the test
if [ -s /tmp/ramtest.pub ]; then
	[ "$(grep -cE '^ssh-(ed25519|rsa) [A-Za-z0-9+/=]+( [A-Za-z0-9._-]+)?$' /tmp/ramtest.pub)" = 1 ] && [ "$(wc -l < /tmp/ramtest.pub)" = 1 ] || die "the test key file is not valid"
	mkdir -p "$N/etc/dropbear" && cp /tmp/ramtest.pub "$N/etc/dropbear/authorized_keys" && chmod 700 "$N/etc/dropbear" && chmod 600 "$N/etc/dropbear/authorized_keys" || die "could not add the test key"
fi
# Wi-Fi test image only: copy this router's own Wi-Fi settings and calibration into memory (the originals are only read)
if [ -e "$N/ram/want-wifi" ]; then
	W=/etc/wireless; C=/mnt/vendor/nvcfg; umask 077
	mkdir -p "$N$W/mediatek" "$N/rom$W/mediatek" "$N$C" "$N/lib/firmware" || die "could not create the Wi-Fi folders"
	cpy() { [ -s "$1" ] && cp "$1" "$N$2" && cmp -s "$1" "$N$2" || die "could not copy $1"; }
	for f in l1profile.dat mediatek/mt7915.1.dat mediatek/mt7915.2.dat; do cpy "$W/$f" "$W/$f"; done
	for f in mt7615e-sku.dat mt7615e-sku-bf.dat; do cpy "/rom$W/mediatek/$f" "$W/mediatek/$f"; cpy "/rom$W/mediatek/$f" "/rom$W/mediatek/$f"; done
	cpy /rom/lib/firmware/mt7915_patch_e2_hdr.bin /lib/firmware/mt7915_patch_e2_hdr.bin
	for f in e2p e2p-2g e2p-5g; do cpy "$C/$f" "$C/$f"; done
	for f in e2p-2g e2p-5g; do
		[ "$(wc -c < "$N$C/$f")" = 131072 ] && [ "$(hexdump -n 2 -v -e '1/1 "%02x"' "$N$C/$f")" = 1579 ] || die "$f is not MT7915 calibration data"
	done
	# never start an open network: the first (only) network on each radio must have a name, a password and WPA2/WPA3 with AES
	for f in mt7915.1.dat mt7915.2.dat; do
		p="$N$W/mediatek/$f"; v() { sed -n "s/^$1=//p" "$p" | head -n 1 | tr -d '\r'; }
		[ "$(v BssidNum)" = 1 ] || die "$f: expected exactly one network"
		a=$(v AuthMode); case "${a%%;*}" in WPA2PSK|WPA3PSK|WPAPSKWPA2PSK|WPA2PSKWPA3PSK) ;; *) die "$f: Wi-Fi is not protected";; esac
		e=$(v EncrypType); [ "${e%%;*}" = AES ] || die "$f: Wi-Fi does not use AES"
		s=$(v SSID1); k=$(v WPAPSK1); [ -n "$s" ] && [ "${#k}" -ge 8 ] && [ "${#k}" -le 64 ] || die "$f: the Wi-Fi name or password is missing"
	done
	unset a e s k; umask 022
fi
# 5G test image only: copy the original modem programs from the read-only system, and check every one against our list
# (a line may list several known-good hashes, separated by commas)
if [ -e "$N/ram/want-modem" ]; then
	mkdir -p "$N/opt/telstra/bin" "$N/opt/telstra/lib" "$N/etc/config" || die "could not create the modem folders"
	n=0
	while read -r h p; do
		case "$p" in usr/bin/*) d="$N/opt/telstra/bin/${p##*/}";; lib/*|usr/lib/*) d="$N/opt/telstra/lib/${p##*/}";; *) die "unexpected file in the modem list";; esac
		cp -L "/rom/$p" "$d" && g=$(sha256sum "$d" | cut -d' ' -f1) && case ",$h," in *",$g,"*) true;; *) false;; esac && chmod 755 "$d" || die "modem file $p is missing or not the expected one"
		n=$((n+1))
	done < "$N/ram/modem.list"
	[ "$n" = "$(wc -l < "$N/ram/modem.list")" ] && [ "$n" -ge 5 ] || die "the modem file list is not complete"
	cp /rom/etc/config/netagent "$N/etc/config/netagent" || die "could not copy the netagent settings"
	for m in nvcfg nvdata protect_f protect_s mdota mdota2 fibonv; do
		[ "$(awk -v m="/mnt/vendor/$m" '$2==m{print $3}' /proc/mounts)" = ext4 ] || die "modem folder $m is not available"
	done
	[ "$(du -sm /mnt/vendor | cut -f1)" -le 80 ] || die "the modem folders are larger than expected"
fi
# full-system test image: copy the original files it needs from the read-only system, and check every one against our list
if [ -e "$N/ram/want-full" ]; then
	n=0
	while read -r h p d; do
		case "$p$d" in *..*|/*) die "unexpected file in the list";; esac
		mkdir -p "$N/${d%/*}" && cp -L "/rom/$p" "$N/$d" && [ "$(sha256sum "$N/$d" | cut -d' ' -f1)" = "$h" ] || die "original file $p is missing or not the expected one"
		case "$d" in opt/telstra/*) chmod 755 "$N/$d";; *) chmod 644 "$N/$d";; esac
		n=$((n+1))
	done < "$N/ram/full.list"
	[ "$n" = "$(wc -l < "$N/ram/full.list")" ] && [ "$n" -ge 20 ] || die "the list of original files is not complete"
	for m in nvcfg nvdata protect_f protect_s mdota mdota2 fibonv; do
		[ "$(awk -v m="/mnt/vendor/$m" '$2==m{print $3}' /proc/mounts)" = ext4 ] || die "modem folder $m is not available"
	done
	[ "$(du -sm /mnt/vendor | cut -f1)" -le 80 ] || die "the modem folders are larger than expected"
fi
# extra guard: in memory only, replace every firmware-writing program with a plain restart
printf '#!/bin/sh\necho "ramguard: firmware writer blocked, restarting" > /dev/kmsg\necho s > /proc/sysrq-trigger\nsleep 1\necho u > /proc/sysrq-trigger\nsleep 1\necho b > /proc/sysrq-trigger\n' > "$G/guard"; chmod 755 "$G/guard"
for f in /sbin/upgraded /sbin/sysupgrade /lib/upgrade/stage2 /lib/upgrade/do_stage2 /lib/upgrade/platform.sh /lib/upgrade/bootctrl.sh; do
	[ -e "$f" ] || continue
	case "$f" in */platform.sh|*/bootctrl.sh) continue;; esac
	mount -o bind "$G/guard" "$f" && cmp -s "$G/guard" "$f" || die "could not guard $f"
done
echo guard | gzip -c > "$G/none.gz"; sync
[ "$4" = "check-only" ] && { echo "CHECKS OK (nothing started)"; exit 0; }
echo "starting the memory system (automatic restart in ${SEC}s unless cancelled)"
ubus call system sysupgrade "{\"prefix\":\"$N\",\"path\":\"$G/none.gz\",\"command\":\"/bin/false\",\"force\":true}"
echo "handover returned: $?"
