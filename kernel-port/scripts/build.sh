#!/bin/bash
# Full build of the 6.12 kernel for the Telstra 5G Modem 2 (MT6890): pristine 6.12.122 + backport/ overlay + apply.py,
# config from config/meteor2.config, the bring-up initramfs (initramfs/init + Debian's static busybox) built in.
# Run inside the build container (mounts: /k = volume kport, /p = this folder). Outputs: out/Image, out/mt6890-meteor2.dtb,
# out/SHA256SUMS, out/config. PROFILE=netboot builds the first-boot test kernel (config/netboot.config: no modem stack,
# no PCIe) into out/netboot/ instead. TELNET=1 adds an unauthenticated telnet shell to the bring-up system (lab use only).
set -euo pipefail
BB=$(command -v busybox || true); case "$( [ -n "$BB" ] && ldd "$BB" 2>&1 || true)" in *"not a dynamic"*) ;; *) echo "needs a static busybox (Debian: apt-get install busybox-static)"; exit 1;; esac
L=/k/initramfs.list
# bring-up frame dumper (initramfs/pktdump.c, read only), built static
[ -f /p/initramfs/pktdump.c ] && gcc -static -O2 -o /k/pktdump /p/initramfs/pktdump.c
{ echo "dir /dev 755 0 0"; echo "nod /dev/console 600 0 0 c 5 1"; echo "nod /dev/null 666 0 0 c 1 3"
  for d in /bin /sbin /proc /sys /tmp /www /usr /usr/bin /usr/sbin; do echo "dir $d 755 0 0"; done
  echo "file /bin/busybox $BB 755 0 0"; echo "slink /bin/sh busybox 777 0 0"
  [ -f /k/pktdump ] && echo "file /bin/pktdump /k/pktdump 755 0 0"
  echo "file /init /p/initramfs/init 755 0 0"
  # live debugging (the user's go-ahead, 2026-12-03): SSH with the user's public key only, no passwords
  # (out/ssh-authorized-keys-PRIVATE, never in git; dropbear itself comes with the modem userspace below)
  if [ -s /p/out/ssh-authorized-keys-PRIVATE ]; then
    echo "dir /etc 755 0 0"; for d in /etc/dropbear /root /root/.ssh; do echo "dir $d 700 0 0"; done
    echo "file /etc/dropbear/authorized_keys /p/out/ssh-authorized-keys-PRIVATE 600 0 0"
    echo "file /root/.ssh/authorized_keys /p/out/ssh-authorized-keys-PRIVATE 600 0 0"
  fi
  # 5G bring-up: /modem.sh, and the original modem programs + their musl runtime taken from the router
  # (out/modem-userspace-PRIVATE: vendor files, never in git). Without that directory the system has no modem part.
  M=/p/out/modem-userspace-PRIVATE
  if [ -f /p/initramfs/modem.sh ] && [ -d $M/opt/telstra ]; then
    echo "file /modem.sh /p/initramfs/modem.sh 644 0 0"
    (cd $M && find . -mindepth 1 -type d | sort | while read -r d; do case ${d#.} in /bin|/sbin|/usr|/usr/bin|/usr/sbin) ;; *) echo "dir ${d#.} 755 0 0";; esac; done
     find . -type l | sort | while read -r f; do echo "slink ${f#.} $(readlink "$f") 777 0 0"; done
     find . -type f | sort | while read -r f; do echo "file ${f#.} $M/${f#./} 755 0 0"; done)
  fi
  # the user's Wi-Fi settings (image 8's telstra_wifi), baked in "for now" at the user's request (2026-12-04);
  # out/*PRIVATE is never in git. Without the file the test system starts no access point.
  [ -s /p/out/wifi-telstra_wifi-PRIVATE ] && { echo "dir /etc/config 755 0 0"; echo "file /etc/config/telstra_wifi /p/out/wifi-telstra_wifi-PRIVATE 600 0 0"; }
  [ "${TELNET:-}" = 1 ] && echo "file /bin/telnet.enabled /dev/null 755 0 0"; true; } > $L
# PROFILE=openwrt: the kernel of the OpenWrt system on slot A: no built-in bring-up system (root = rootfs_a, squashfs)
if case "${PROFILE:-}" in openwrt*) true;; *) false;; esac; then bash /p/scripts/prepare.sh; else bash /p/scripts/prepare.sh $L; fi
cd /k/linux
# Wi-Fi (two MT7915): mt7915e and its mt76 libraries are modules (loaded by /init once the calibration copies exist),
# so the kernel and modules are built first (modpost checks against this vmlinux), and the three stripped mt76
# modules are added to the initramfs list with the firmware (linux-firmware), regulatory.db + .p7s (wireless-regdb),
# and hostapd + iw (Debian, with their glibc libraries); the final Image link below then embeds them. Nothing here holds
# a setting: the test network's name and password are given to the running system over SSH, in RAM only.
if grep -q '^CONFIG_MT7915E=m' .config; then
  MT=drivers/net/wireless/mediatek/mt76
  # one run: modpost needs the fresh vmlinux.o of this config (a modules-only run uses a stale one); only mt76 is kept
  make ARCH=arm64 -j"$(nproc)" Image modules > /k/make-modules.log 2>&1 || { grep -nE "error:|ERROR|Error [0-9]" /k/make-modules.log | head -20; exit 1; }
  rm -rf /k/modstage && mkdir -p /k/modstage
  for m in mt76 mt76-connac-lib mt7915/mt7915e; do aarch64-linux-gnu-strip --strip-debug -o /k/modstage/${m##*/}.ko $MT/$m.ko 2>/dev/null || strip --strip-debug -o /k/modstage/${m##*/}.ko $MT/$m.ko; done
  if grep -q '^CONFIG_MODULE_SIG=y' .config; then
    for f in /k/modstage/*.ko; do
      ./scripts/sign-file sha256 certs/signing_key.pem certs/signing_key.x509 "$f"
      tail -c 28 "$f" | grep -q 'Module signature appended' || { echo "FATAL: module signature missing on $f"; exit 1; }
    done
    echo "modules signed (sha256): $(ls /k/modstage | tr '\n' ' ')"
  fi
  { echo "dir /lib 755 0 0"; echo "dir /lib/modules 755 0 0"; echo "dir /lib/firmware 755 0 0"; echo "dir /lib/firmware/mediatek 755 0 0"
    for f in /k/modstage/*.ko; do echo "file /lib/modules/$(basename "$f") $f 644 0 0"; done
    W=/p/out/wifi-firmware
    for f in mt7915_rom_patch.bin mt7915_wm.bin mt7915_wa.bin; do [ -f $W/mediatek/$f ] && echo "file /lib/firmware/mediatek/$f $W/mediatek/$f 644 0 0"; done
    [ -f $W/regulatory.db ] && echo "file /lib/firmware/regulatory.db $W/regulatory.db 644 0 0"
    [ -f $W/regulatory.db.p7s ] && echo "file /lib/firmware/regulatory.db.p7s $W/regulatory.db.p7s 644 0 0"
    echo "dir /lib/aarch64-linux-gnu 755 0 0"
    for b in /usr/sbin/hostapd /usr/sbin/iw /usr/sbin/radvd; do [ -x $b ] && echo "file $b $b 755 0 0"; done	# radvd: IPv6 on the LAN
    for l in $(ldd /usr/sbin/hostapd /usr/sbin/iw /usr/sbin/radvd 2>/dev/null | awk '/=> \// {print $3} /^\t\/lib\/ld-linux/ {print $1}' | sort -u); do
      r=$(readlink -f "$l"); echo "file $l $r 755 0 0"; done
  } >> $L
  awk '!seen[$1" "$2]++' $L > $L.u && mv $L.u $L	# one entry per path (dir /lib also comes with the modem userspace)
fi
make ARCH=arm64 -j"$(nproc)" Image dtbs > /k/make.log 2>&1 || { grep -nE "error:|Error [0-9]" /k/make.log | head -40; tail -8 /k/make.log; exit 1; }
O=/p/out${PROFILE:+/$PROFILE}
mkdir -p "$O"
cp arch/arm64/boot/Image "$O"/Image
cp arch/arm64/boot/dts/mediatek/mt6890-meteor2.dtb "$O"/mt6890-meteor2.dtb
cp .config "$O"/config
if case "${PROFILE:-}" in openwrt*) true;; *) false;; esac; then
  # LK keeps the DT's bootargs and appends its own (ramoops.*, bootslot=a, ...). The OpenWrt kernel only ever runs
  # from boot_a, so its root is rootfs_a (p28); image 8's /etc/preinit guard keeps its start counter there too.
  # init=/etc/preinit: OpenWrt's own kernels start /etc/preinit first (a patch); mainline starts /sbin/init (procd),
  # which runs preinit with PREINIT set, and then the guard steps aside (no counter, no health deadline): owrt1 hung.
  fdtput -t s "$O"/mt6890-meteor2.dtb /chosen bootargs "console=ttyS0,921600n1 loglevel=5 root=/dev/mmcblk0p28 rootfstype=squashfs rootwait ro init=/etc/preinit panic=10 ramoops.ftrace_size=4096 ramoops.record_size=4096 clk_ignore_unused pd_ignore_unused log_buf_len=1M"
  echo "bootargs: $(fdtget "$O"/mt6890-meteor2.dtb /chosen bootargs)"
# The module ABI alone cannot identify built-in USB or PPP drivers.
objcopy=$(command -v aarch64-linux-gnu-objcopy || command -v objcopy)
"$objcopy" -j .notes -O binary vmlinux "$O/kernel.notes"
test -s "$O/kernel.notes"
  rm -rf "$O"/modules; mkdir -p "$O"/modules; cp /k/modstage/*.ko "$O"/modules/ 2>/dev/null || true
  echo "modules for /lib/modules/$(make -s kernelrelease): $(ls "$O"/modules | tr '\n' ' ')"
fi
cd "$O" && sha256sum Image mt6890-meteor2.dtb config > SHA256SUMS
export O
python3 - <<'PY'
import struct
import os
d = open(os.environ["O"] + "/Image", "rb").read(64)
_, _, off, size, flags = struct.unpack_from("<IIQQQ", d)
win = 0x2800000   # LK's kernel window: 40 MiB from 0x40080000, ending where its pstore reservation starts
print(f"Image: text_offset {off:#x}, image_size {size:#x} ({size / 2**20:.1f} MiB) of LK's {win / 2**20:.0f} MiB window")
if size > win: raise SystemExit("TOO BIG for LK's kernel window")
PY
cat SHA256SUMS
