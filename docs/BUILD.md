# Building

## Requirements

* Docker. An **arm64 host** (Apple Silicon, arm64 Linux) is recommended: the build container and the QEMU tests run
  aarch64 natively; the OpenWrt SDK step runs as linux/amd64 (emulated on arm64, slow but fine).
* A raw copy of `rootfs_b` (partition 41) from **your own** router while it runs the stock firmware:
  `ssh root@192.168.1.1 'cat /dev/mmcblk0p41' > rootfs_b.img` (256 MiB; the squashfs at its start is what matters).
  The build takes the router's closed drivers, modem programs, Wi-Fi templates/firmware and `/bin/modem_status` from it.
  This repository contains none of them.
* Internet access during `setup` (official OpenWrt downloads only, all checksum- or signature-checked).

## Steps

```sh
./build.sh setup rootfs_b.img    # once (or after changing patches/, full/at/, full/gpio/)
./build.sh image                 # VERSION=5 by default
```

`setup` does, in order:

1. `setup/Dockerfile` → container `telstra-build` (repo mounted at `/exp`, work folder volume at `/b`).
2. `setup/fetch-tools.sh`: the official `openwrt-25.12.7-armsr-armv8-generic-targz-rootfs.tar.gz` (sha256-checked) as a
   chroot that provides `apk` and the 25.12 signing key; repositories = official 25.12.7 mediatek/filogic + aarch64_cortex-a53.
3. `setup/prepare-vendor.sh`: unpacks your `rootfs_b` to `/b/root` and checks the expected drivers and programs
   (`data/modules.order`, `ram/modem.list`, the `modem_status` hash).
4. `setup/make-stub-apk.sh`: an empty `telstra-vendor-kernel` package that tells apk the router's kernel already has
   the iptables drivers (they are loaded from the router's own modules).
5. `sdk-build.sh` in the official OpenWrt 25.12.7 SDK (checksum-checked): `ubusd` with
   `patches/ubus/900-urandom-fallback-old-kernels.patch` (4.19 has no `GRND_INSECURE`), and three helper programs.
   `telstra-at` and `telstra-bands` share `full/at/mipc.h`. Rebuild both if the header changes.
   `telstra-gpio` controls the antenna switch.
6. `build-base.sh`: installs the official packages (signature-checked) into `/b/new`.
7. `finalize.sh`: makes it a safe generic system in `/b/fin` (removes parts for other MediaTek boards, locks root,
   SSH only on LAN, firewall defaults, runs the package setup scripts offline).

`image` runs:

1. `build-full-base.sh`: the start guard (`full/files/etc/preinit.guard` → `/etc/preinit`), boot counter and rescue.
2. `build-full-hw.sh` (`HWNAT=1 FLASHIMG=1`): the router's drivers in `data/modules.order` order + `hw_nat` + the five
   early drivers, modem/cooling programs into `/opt/telstra` (hash-checked), Wi-Fi files, `/bin/modem_status` (mode 0444; only with `RESELLER_KERNEL=1`: by default it is left out, for Fibocom's kernel in both slots),
   our services from `full/hw/`, and a list of safety checks (no tunnels, no Fibocom management, no SSH keys, no GPIO 41).
3. `build-full-extra.sh`: the Cellular page (`full/cell/`), `telstra-at`, `telstra-gpio`, firmware-upgrade support
   (official `stage2`, `do_stage2`, `upgraded`, `sysupgrade` + `full/upgrade/platform.sh`), the Wi-Fi page note.
4. `make-full-image.sh`: squashfs (xz, 256 KiB blocks) + two start-counter records + a ready-made ext4 settings area
   (classic features only, for the 4.19 kernel), exactly 256 MiB = the size of `rootfs_b`.
5. `make-upgrade.sh`: the upgrade file for LuCI/sysupgrade: a tar with `manifest` (format, size, sha256, version) and
   `image.gz`.

Outputs: `out/telstra-image5-PRIVATE.img` (raw, for the first install) and `out/telstra-upgrade5-PRIVATE.bin`.
**Both contain your router's vendor files: never publish them.**

## Optional: Fibocom's own builds instead of the reseller's (image 7 and later)

`./build.sh setup rootfs_b.img "fg360-na firmware update.zip"` additionally unpacks Fibocom's FG360 NA package (checked
by its sha256). The image step then uses Fibocom's builds of the vendor files that the reseller firmware had rebuilt
(`mt_wifi`, `conninfra`, `mtk_warp`, `gps_drv`, `mtk_netagent`, `mipc_wan_cli`, `libmipc_msg`) and takes every library the
vendor programs need from the same package. `data/fibocom-na.list` pins each file's hash. The package itself is not part
of this repository and must not be redistributed.

## Verified

A fresh clone on an Apple Silicon Mac with a new container and empty caches: `./build.sh setup` took 9 minutes
(most of it the emulated SDK step), `./build.sh image` 2 minutes. The result matched the hardware-tested image file by file,
apart from the build timestamp, apk metadata of upstream-republished LuCI packages (identical files) and the two small
programs compiled by the SDK, which were then checked on the router.

## Notes

* The build is mostly deterministic, but squashfs output and `apk` install order can change between runs, so image
  hashes are not stable. Each bundle pins the hash of the image it was made with.
* `build-ram-full.sh` makes the memory-only systems used by the first install and the hardware tests; they contain no
  vendor files (the switch copies them from the router's own system at run time and checks each against `ram/modem.list`).
* The analysis helpers (`modsel.py`, `mods.py`, `modem-files.py`, `vendor-load.py`, `mtkparts.py`) document how the
  driver order and the vendor file list were worked out; they are not needed for a normal build.
