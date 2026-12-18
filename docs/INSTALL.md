# Installing

**Read [FINDINGS.md](FINDINGS.md) §11–12 first.** There is no proven way to recover a bricked AW1000 Ultra. Everything
below is designed to fail safe, but a power cut during the few critical seconds can still brick the router.

What the install and upgrade tools write: **only `rootfs_b` (partition 41)**, the partition the router already starts
from. Bootloaders, modem firmware, activation (`proinfo`) and IMEI/calibration are never touched by any tool here. The
optional kernel replacement (`upgrade/slotA-trial-mac.sh`) writes only `boot_a`, `boot_b`, `rootfs_a` and the 8 slot bytes
in `misc`, each step separately, verified, and with the other slot as a proven fallback (FINDINGS "Replacing the kernel").

## First install (from the stock firmware)

The stock firmware's kernel (the reseller's) refuses to start without `/bin/modem_status`, and `./build.sh image` leaves
that file out by default. Either build the first image with `RESELLER_KERNEL=1 ./build.sh image`, or replace the kernel
first (Fibocom's own, both slots: `kernel/make-boot.py` and `upgrade/slotA-trial-mac.sh`, see FINDINGS "Replacing the
kernel"). `flash/telstra-flash` and the upgrade check refuse an image without the file while the reseller's kernel is
in either boot slot.

The tools in `ram/`, `cold/` and `flash/` do this in one supervised run from a Mac (Wi-Fi) or a Linux PC (cable):

1. **Cold start into memory.** A one-time start script (`cold/S000zcoldtest`, removes itself before doing anything) runs
   right after the stock system mounts its storage and before it starts the modem, Wi-Fi or `hw_nat`. It switches to
   a memory-only copy of our system (`ram/ram-switch.sh`, `ram/start.sh`). Storage is locked read-only; the router's own
   vendor files are copied from the stock system and checked against `ram/modem.list`.
2. **Real hardware checks** from memory: all drivers, modem data, mobile internet, both Wi-Fi radios, watchdog, IMEI /
   calibration / activation copies unchanged, kernel crash flags clear. Any failure: the router restarts into the stock
   system, nothing was written.
3. **Flash.** `flash/telstra-flash` checks the image, makes a same-contents test write (if the storage refuses writes,
   nothing changed), then writes everything after the critical part first, then the **critical part** (the first F MiB,
   proven by `check-first.py`; 17 MiB for the tested image, about 0.2 s), and verifies every part by reading it back
   with direct I/O. On a failure it writes the old data back. `flash/flash-run` restarts only when that is safe.
4. **First start from storage** and the same checks again; then a second restart to show the settings are kept.

```sh
./build.sh setup rootfs_b.img && ./build.sh image
ssh-keyscan -t rsa 192.168.1.1 > router_known_hosts     # check it is really your router
./make-install-bundle.sh out/telstra-image5-PRIVATE.img router_known_hosts
cd out/install-bundle-PRIVATE
DRYRUN=1 ./run-flash-mac.sh     # copies and checks everything, writes nothing, restarts nothing
./run-flash-mac.sh              # the real install; do not unplug the router until it says so
```

The Mac script asks for the stock root password through SSH (the router's host key is checked first). Optional:
`AVOID_HOST=<ip>` stops the run if that device (e.g. a file server) is on, because Wi-Fi is open during the test.
`ram/linux/run-test.sh` is the wired Linux variant of the memory test.

**From Linux, by cable:** the same bundle contains `run-install-linux.sh` (made by `flash/linux/make.py` from the Mac
script, with the Wi-Fi steps replaced by the cable checks of `ram/linux/run-test.sh`). It runs in stages; run them in
this order, and only go on when the previous one ends with `RESULT: ... PASSED`:

```sh
STAGE=dry   ./run-install-linux.sh   # copies and checks everything, writes nothing, restarts nothing
STAGE=cold  ./run-install-linux.sh   # cold start into memory and every check before the write, then back. Writes nothing
STAGE=check ./run-install-linux.sh   # the same, plus the flasher's read-only check of rootfs_b. Writes nothing
STAGE=flash ./run-install-linux.sh   # the same, then writes rootfs_b only after you type FLASH
```

It needs `ssh`, `sha256sum`, `timeout`, `ip`, `ping`, `curl`, `getent`, `gzip` and `tar`, and the computer must reach
the router directly through the cable (no Wi-Fi, no VPN). Use a native Linux system: under WSL2 the cable connection
disappears while the router restarts.

**Plug the cable into one of the 4 LAN sockets, not the separate 2.5G WAN socket.** That socket has its own PHY, which
only the router's own `aqrd` program starts. The original system starts it after the one-time cold-start script, and
bundles built before `aqrd` was added to our system (`etc/init.d/telstra-phy`) don't start it at all. After the
install, with `aqrd`, the 2.5G socket works too (tested on one router, 2026-12-18).

Tested: every stage in the QEMU VM. On a router (AW1000 Ultra with the 20365312-sector eMMC, native Ubuntu, LAN
socket, bundle from a466ea4): `dry`, `cold`, `check` and `flash` passed, including both starts from storage.

After the install: no root password and an open Wi-Fi called `OpenWrt` (and `OpenWrt-24` on 2.4 GHz). Set both right
away; Wi-Fi changes apply after a restart.

## Upgrades (from this system)

LuCI → System → Backup / Flash firmware → upload `telstra-upgradeN-PRIVATE.bin`, keep settings. Or on the router:
`sysupgrade -v /tmp/telstra-upgradeN-PRIVATE.bin`. `upgrade/run-upgrade-mac.sh` does the same from a Mac with checks
before and after, and saves a settings backup on the Mac first.

What `full/upgrade/platform.sh` does:

* refuses anything that is not a `telstra-meteor2-p41-v1` upgrade file, or a router that did not start from
  `rootfs_b` (`PARTNAME=rootfs_b`, board `telstra,meteor2`), or an image whose system lacks `/bin/modem_status` (unless both boot slots run a kernel without the start check) or the
  start guard (it mounts the new squashfs to check);
* in OpenWrt's memory-only upgrade stage: unpacks and checksums the image, adds the settings backup to the new image's
  settings area, keeps a copy of the old first C MiB, makes a same-contents test write, writes everything after the
  first C MiB, then the first C MiB (the critical part, C ≈ 8), verifies each part and the whole partition, and writes
  the old part back if the critical part fails. A power cut before the critical part leaves the old system startable
  (without its settings).

Tested in QEMU (image 4 → 5 and 5 → 5 with kept settings, refusals, power cuts in both phases) and on the real router:
image 4 → image 5 (built from a fresh clone of this repository) with kept settings; the router went down after 75 s and
answered again after 142 s.

## Never

* the stock `sysupgrade`/LuCI firmware update on the stock system (it rewrites slot A, bootloaders and `misc`);
* anything that writes partitions other than `rootfs_b`;
* a USB-A to USB-A cable;
* cutting power during an install, an upgrade, or a settings restore.
