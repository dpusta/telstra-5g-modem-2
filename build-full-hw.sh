#!/bin/bash
# usage: build-full-hw.sh <root made by build-full-base.sh>: adds the router's own drivers, modem and cooling programs (original files, checked) and our scripts
set -euo pipefail
R=$1; O=/b/root; KV=4.19.190
cp -a /exp/full/hw/. "$R/"; (cd /exp/full/hw && find . -type f) | while read -r f; do chown 0:0 "$R/$f"; done
# drivers, in the worked-out order
[ "$(wc -l < /exp/data/modules.order)" = 46 ] || { echo "driver list is not the expected one"; exit 1; }
mkdir -p "$R/lib/modules/$KV"; while read -r m; do install -m 644 "$O/lib/modules/$KV/$m.ko" "$R/lib/modules/$KV/"; done < /exp/data/modules.order
mkdir -p "$R/etc/modules.d"; cp /exp/data/modules.order "$R/etc/modules.d/10-telstra"
# optional: the original traffic offload driver, loaded between mtk_warp and mt_wifi (the same place as in the cold-start test)
if [ "${HWNAT:-}" = 1 ]; then
	install -m 644 "$O/lib/modules/$KV/hw_nat.ko" "$R/lib/modules/$KV/"; sed -i 's/^mtk_warp$/mtk_warp\nhw_nat/' "$R/etc/modules.d/10-telstra"
	[ "$(grep -A1 -x mtk_warp "$R/etc/modules.d/10-telstra" | tail -1) $(wc -l < "$R/etc/modules.d/10-telstra")" = "hw_nat 47" ] || { echo "hw_nat was not added correctly"; exit 1; }
fi
# flash image only (the memory images start after the original system, so they don't need this)
if [ "${FLASHIMG:-}" = 1 ]; then
	[ "${HWNAT:-}" = 1 ] || { echo "a flash image needs HWNAT=1"; exit 1; }
	# the reseller's kernel restarts at once, before any of our programs, if /bin/modem_status does not exist (it only checks that it exists).
	# This is the router's own file, unmodified. Nothing here uses it, and without the exec bit it can't be started by mistake.
	# NO_START_FILE=1 (the default of ./build.sh image unless RESELLER_KERNEL=1) leaves it out: for routers whose BOTH boot
	# slots run a kernel without that check (Fibocom's own, kernel/make-boot.py). The upgrade check (platform.sh) and the
	# first-install tool (flash/telstra-flash) refuse such an image on any other router.
	if [ "${NO_START_FILE:-}" != 1 ]; then
		install -m 444 "$O/bin/modem_status" "$R/bin/modem_status"
		[ "$(sha256sum "$R/bin/modem_status" | cut -d' ' -f1)" = bc58ec4e923c7873bcd3759d67294e69a40dbcc9a5757d9a217113cd96b3edfd ] || { echo "modem_status is not the original file"; exit 1; }
	fi
	# drivers that the original system had already loaded in the cold-start test that passed (without its USB host drivers)
	E="fibocom_pcb_verison_driver fibocom_pin_driver fibocom_rf_set_driver slic_driver"
	for m in $E gps_drv; do install -m 644 "$O/lib/modules/$KV/$m.ko" "$R/lib/modules/$KV/"; done
	{ for m in $E; do echo $m; done; sed 's/^mtk_warp$/gps_drv\nmtk_warp/' "$R/etc/modules.d/10-telstra"; } > "$R/etc/modules.d/new" && mv "$R/etc/modules.d/new" "$R/etc/modules.d/10-telstra"
	[ "$(wc -l < "$R/etc/modules.d/10-telstra") $(grep -A1 -x gps_drv "$R/etc/modules.d/10-telstra" | tail -1) $(head -1 "$R/etc/modules.d/10-telstra")" = "52 mtk_warp fibocom_pcb_verison_driver" ] || { echo "the early drivers were not added correctly"; exit 1; }
fi
mkdir -p "$R/lib/firmware"; install -m 644 $O/lib/firmware/mt7915_patch_e2_hdr.bin "$R/lib/firmware/"
# modem and cooling programs: copy the 6 vendor binaries from the router's own rootfs and resolve their
# transitive DT_NEEDED libraries from the same rootfs (supports both the original reseller 19.07.7 dump
# with libubus.so.20210603/libjson-c.so.2 and clean stock Fibocom/Arcadyan builds with libubus.so/libjson-c.so.4)
mkdir -p "$R/opt/telstra/bin" "$R/opt/telstra/lib" "$R/etc/thermal" "$R/data" "$R/mnt/vendor"
for b in ccci_fsd ccci_mdinit mipc_wan_cli mtk_netagent nvram_daemon thermal_core; do
	[ -f "$O/usr/bin/$b" ] || { echo "missing vendor program: usr/bin/$b"; exit 1; }
	install -m 755 "$O/usr/bin/$b" "$R/opt/telstra/bin/$b"
done
install -m 644 "$O/etc/thermal/thermal.conf" "$R/etc/thermal/"
# 2.5G WAN socket: the router's own PHY program and the two firmware files it opens (see etc/init.d/telstra-phy)
if [ -f "$O/usr/bin/aqrd" ]; then
	install -m 755 "$O/usr/bin/aqrd" "$R/opt/telstra/bin/aqrd"
	for f in AQRFWID24163_VER926.cld aqr112c_spi_flash_ok.cld; do install -m 644 "$O/etc/$f" "$R/etc/$f"; done
	while read -r h p; do [ "$(sha256sum < "$O/$p" | cut -d' ' -f1)" = "$h" ] || { echo "NOTE: $p differs from the tested file"; [ "${STRICT_VENDOR_HASH:-}" != 1 ] || exit 1; }; done < /exp/data/phy.list
	ln -s ../init.d/telstra-phy "$R/etc/rc.d/S19telstra-phy"
else
	echo "NOTE: usr/bin/aqrd not present: the 2.5G WAN socket will have no link (the 4 LAN sockets work)"
fi
need() { readelf -dW "$1" | sed -n 's/.*NEEDED.*\[\(.*\)\]/\1/p'; }
have() { [ -e "$R/opt/telstra/lib/$1" ] || [ -e "$R/lib/$1" ] || [ -e "$R/usr/lib/$1" ]; }
changed=1; while [ $changed = 1 ]; do changed=0
	for x in "$R"/opt/telstra/bin/* "$R"/opt/telstra/lib/*; do [ -f "$x" ] || continue
		for l in $(need "$x"); do
			case $l in libc.so|libgcc_s.so.1|libstdc++.so.6) have "$l" || { echo "base system lacks $l"; exit 1; }; continue;; esac
			[ -e "$R/opt/telstra/lib/$l" ] && continue
			src=""
			for d in "$O/lib" "$O/usr/lib"; do [ -e "$d/$l" ] && { src="$d/$l"; break; }; done
			[ -n "$src" ] || { echo "vendor rootfs lacks $l (needed by ${x##*/})"; exit 1; }
			cp -L "$src" "$R/opt/telstra/lib/$l"; chmod 755 "$R/opt/telstra/lib/$l"; changed=1
		done
	done
done
# report any vendor binary/library whose hash isn't in the tested reseller or Fibocom pin lists
for x in "$R"/opt/telstra/bin/* "$R"/opt/telstra/lib/*; do [ -f "$x" ] || continue
	h=$(sha256sum "$x" | cut -d' ' -f1)
	if ! grep -Eq "(^|,)$h[ ,]" /exp/ram/modem.list /exp/data/fibocom-na.list /exp/data/phy.list; then
		echo "NOTE: ${x##*/} ($h) differs from tested reseller/Fibocom hashes (using your stock rootfs build)"
		if [ "${STRICT_VENDOR_HASH:-}" = 1 ]; then exit 1; fi
	fi
done
n=$(find "$R/opt/telstra/bin" "$R/opt/telstra/lib" -maxdepth 1 -type f | wc -l)
install -m 644 "$O/etc/config/netagent" "$R/etc/config/netagent"
# Wi-Fi: the original driver's default settings files are only templates; our script writes the real ones into memory
mkdir -p "$R/usr/share/telstra" "$R/etc/wireless/mediatek"
for k in 1 2; do install -m 644 $O/etc/wireless/mediatek/mt7915.$k.dat "$R/usr/share/telstra/"; ln -s /tmp/telstra-wifi/mt7915.$k.dat "$R/etc/wireless/mediatek/mt7915.$k.dat"; done
install -m 644 $O/etc/wireless/l1profile.dat "$R/etc/wireless/"; install -m 644 $O/etc/wireless/mediatek/mt7615e-sku.dat $O/etc/wireless/mediatek/mt7615e-sku-bf.dat "$R/etc/wireless/mediatek/"
for s in 96telstra-leds 95telstra-wifi 05telstra-data 20telstra-antenna 21telstra-modem; do ln -s "../init.d/${s#??}" "$R/etc/rc.d/S$s"; done; ln -s ../init.d/telstra-modem "$R/etc/rc.d/K20telstra-modem"
# no admin password at first start (the owner's choice, the OpenWrt default); SSH only on the home network
sed -i 's/^root:[^:]*:/root::/' "$R/etc/shadow"
printf "config dropbear main\n\toption enable '1'\n\toption PasswordAuth 'on'\n\toption RootPasswordAuth 'on'\n\toption Port '22'\n\toption DirectInterface 'lan'\n" > "$R/etc/config/dropbear"
# nothing that could write to or update the original storage, and none of the extras that were left out
[ -z "$(find "$R" -name 'disable_thermal*' -o -name 'ql_ril*' -o -name 'telnetd*' -o -name '*tailscale*' -o -name '*openclash*' -o -name 'fibo*' | grep -vxE "$R/lib/modules/$KV/fibocom_(pcb_verison|pin|rf_set)_driver\.ko" | head -1)" ] || { echo "an unwanted file is in the image"; exit 1; }
[ -z "$(find "$R/etc/dropbear" -type f | head -1)" ] || { echo "an SSH key is in the image"; exit 1; }
! grep -rlE 'mkfs|githubusercontent|HNXYWIFI|mt_gpio.*41|(mode|dir|out) 41 ' "$R/usr/sbin/"telstra-* "$R/etc/init.d/"telstra-* "$R/lib/netifd/proto/telstra.sh" | grep . || { echo "unexpected command in our scripts"; exit 1; }
echo "full system ready: $(wc -l < "$R/etc/modules.d/10-telstra") drivers, $n original programs and libraries, $(du -sm "$R" | cut -f1) MiB unpacked"
