# OpenWrt 25.12.7 for the Telstra 5G Modem 2 (Arcadyan AW1000 Ultra, MediaTek T750 / MT6890)

This source tree targets **OpenWrt 25.12.7** and **Linux 6.12.122** for the
`telstra,meteor2` board with the built-in Fibocom FG360-EAU. Build the kernel
and slot A filesystem together. Keep a working slot B for recovery.

Slot A includes [USB host and PPPoE](openwrt612/README.md#usb-host-and-pppoe).
The USB-A socket supplies power. Never connect it to another host with an
A-to-A cable. Ethernet WAN still defaults to DHCP.

The [mobile interface](openwrt612/README.md#mobile-interface) offers IPv4,
IPv6, dual stack and optional PAP or CHAP. The default remains dual stack
without authentication. The [GNSS build](kernel-port/gnss/README.md) and
[5gmodem integration](integrations/5gmodem/README.md) are optional.

> Read [docs/FINDINGS.md](docs/FINDINGS.md) before flashing. A mistake can
> brick the router. There is no proven USB/BROM recovery method for this model.

**Write-up:** [Part 1](https://blog.euhe.eu/posts/second-hand-router-backdoor/) covers why this project exists: a resold unit that came
pre-joined to the seller's Tailscale network, plus what else was in the stock firmware. [Part 2](https://blog.euhe.eu/posts/telstra-5g-modem-2-linux-6-12/)
walks through the Linux 6.12 port trial by trial.

> **This project is free.** Its only source is this repository, and its only releases are on this repository's
> [Releases](https://github.com/dpusta/telstra-5g-modem-2/releases) page. Paid or token-locked firmware for this router
> built on it (for example "Byte Ultra") is not mine, and I don't support it. The code is GPL-2.0: if you bought such a
> build, you are entitled to its full source code from the seller.

## Two Kernel Tracks

| | **Linux 6.12.122** *(Recommended — Slot A)* | **Linux 4.19.190** *(Fallback — Slot B)* |
|---|---|---|
| **Source build** | 6.12.122 + `612-23` | Fibocom 4.19.190 + `image 8` |
| **Build location** | `kernel-port/` + `openwrt612/` | `build.sh` + `setup/` + `full/` |
| **Kernel** | Self-built mainline 6.12.122 + MT6890/eCCCI backport | Signed Fibocom FG360 NA 4.19.190 + board DTB |
| **Wi-Fi (2× MT7915)** | Mainline `mt7915e` (`mt76`) + signed `regulatory.db`, standard LuCI Wireless (use `HE80` on 5 GHz for full 4×4 chains; `HE160` drops MT7915 to 2×2) | Vendor `mt_wifi` + `mtk_warp` (WED), custom LuCI page (needs reboot to apply) |
| **Firewall & Offload** | **`firewall4` (`nftables`)** + 4-core IRQ/RPS balancing (`telstra-tune`; single-CPU RPS on `ccmni1` and Software Flow Offload off by default to avoid UDP gaming jitter — toggleable in LuCI) | Legacy `fw3` (`iptables-legacy`) + vendor `hw_nat` |
| **QoS / Bufferbloat** | `fq_codel` on 5G + default qdisc (`CAKE` + `tc-tiny` built in for optional bandwidth-capped SQM), `BBR`, 4 MiB socket buffers | Basic qdiscs (bypassed by `hw_nat`) |
| **Mobile data (5G/LTE)** | 5G NSA + LTE CA, **IPv4 + IPv6** (`/64` delegated to LAN), auto-reconnect, optional **automatic band selection** (Cellular page: avoids congested sub-1 GHz LTE bands, falls back to all bands by itself) | 5G NSA + LTE CA, IPv4 only |
| **VPN & VLANs** | Built-in **WireGuard** + NEON ChaCha20/Poly1305, built-in **802.1Q VLANs** | Not included |
| **Hardening** | `FORTIFY_SOURCE`, `INIT_ON_ALLOC_DEFAULT_ON`, `ZERO_CALL_USED_REGS`, `MODULE_SIG_FORCE`, `dmesg_restrict=1`, `vm.mmap_rnd_bits=24`, no `/dev/mem` or `debugfs`, **`procd-ujail` + `procd-seccomp`** | No namespaces/seccomp (4.19 kernel limits) |
| **CPU scaling** | Linux CPUFreq with `schedutil`, 16 shared steps from 500 MHz to 2 GHz via MCUPM | Vendor MCUPM driver |
| **CPU idle** | WFI and per-core PSCI suspend on all four cores. The cluster stays powered | Vendor low-power driver |
| **eMMC** | 8-bit HS200/HS400 with data strobe tuning at boot | Vendor MSDC driver |
| **Ethernet PPE** | [Optional IPv4 TCP/UDP hardware flow offload](KERNEL_PORT.md#ethernet-ppe) between the RTL8221B WAN and MT7531 LAN ports | Vendor hardware NAT |
| **Thermals & Cooling** | CPU passive cooling at 95 °C, MT6330 sensors, kernel LVTS (12 zones) + board NTCs + 5G PA MUTT cooler (no `thermal_core` needed) | Vendor `thermal_core` + kernel thermal zones |
| **LuCI `sysupgrade`** | The slot it runs from (`telstra-meteor2-612-p28-v2`), keeps settings, checks kernel build ID and Wi-Fi module | Slot B (`rootfs_b`, `telstra-meteor2-p41-v1`), keeps settings |
| **Shared features** | Official signed OpenWrt 25.12.7 packages, Cellular LuCI page, working antenna switch, board MACs from `nvcfg`, status LEDs + LIGHT/WPS/RESET buttons, boot guard + RAM rescue, storage RO locks, zero vendor remote access | Same |

---

## Matching build artifacts

The prebuilt kernel is Linux 6.12.122 for OpenWrt 25.12.7
([`v25.12.7-6.12-owrt21`](https://github.com/dpusta/telstra-5g-modem-2/releases/tag/v25.12.7-6.12-owrt21)).
To use it instead of compiling the kernel, check out that tag, unpack its
`build-kit` archive in the root of this repo and skip step 1 of the 6.12 build
below. It only holds the kernel, DTB, Wi-Fi modules, config, build ID and public
module certificate: the root filesystem is still built from your own router.

Kernel, modules and root filesystem must come from the same build. A new kernel
does not load older modules, so do not mix releases or update only the kernel.
If you build from source, use a fresh kernel volume and keep the module signing
key private. Re-run setup when upgrading the SDK or changing MIPC sources.

For OpenWrt 25.12.6, use
[`v25.12.6-6.12-owrt15`](https://github.com/dpusta/telstra-5g-modem-2/releases/tag/v25.12.6-6.12-owrt15)
with the scripts from that tag: the install scripts here wait for 25.12.7
and would report a working 25.12.6 system as not started.

Because the OpenWrt rootfs images copy 6 vendor modem daemons and 10 libraries (and, for 4.19, vendor kernel modules and the 2.5G PHY program `aqrd` with its 2 firmware files)
from **your own router's firmware**, full rootfs `.img`/`.bin` files are **built locally** from your own `rootfs_b.img`
dump and never redistributed here.

---

## Building From Source

### 1. Linux 4.19.190 + OpenWrt 25.12.7 (Slot B / base vendor extract)
```sh
# 1. Raw copies of rootfs_b (p41) and boot_b (p39) from YOUR router while running stock firmware
mkdir -p out
ssh root@192.168.1.1 'cat /dev/mmcblk0p41' > rootfs_b.img
ssh root@192.168.1.1 'cat /dev/mmcblk0p39' > out/boot-original-PRIVATE.img
# 2. Once: tools, vendor files, SDK builds, official base system (needs Docker; arm64 host recommended)
./build.sh setup rootfs_b.img
# 3. Build raw image + LuCI sysupgrade .bin
VERSION=8 ./build.sh image
```

### 2. Linux 6.12.122 + OpenWrt 25.12.7 (Slot A)
```sh
# 1. Build the 6.12.122 kernel, DTB, and signed mt76/mt7915e modules
docker build --platform linux/arm64 -t telstra-kp-img kernel-port
docker run -d --name telstra-kp --platform linux/arm64 -v "$PWD/kernel-port:/p" -v kport-612122:/k telstra-kp-img sleep infinity
docker exec -e PROFILE=openwrt telstra-kp bash /p/scripts/build.sh

# 2. Pack & sign boot_a with your router's boot header + MediaTek SDK test keys
python3 kernel/make-boot.py --raw-aligned out/boot-original-PRIVATE.img \
  kernel-port/out/openwrt/Image kernel-port/out/openwrt/mt6890-meteor2.dtb \
  /path/to/hsm_test_keys out/boot-612-122-PRIVATE.img
shasum -a 256 out/boot-612-122-PRIVATE.img | cut -c1-64 > out/boot-612-122-PRIVATE.img.sha256
# Fast storage (HS400) is only tested on two units. For another eMMC chip, or if yours logs storage errors, use
# mt6890-meteor2-safe-emmc.dtb instead of mt6890-meteor2.dtb: the same, with storage at 52 MHz (about 40 MB/s, not 250)

# 3. Build the clean OpenWrt 25.12.7 rootfs + LuCI sysupgrade .bin (auto-fetches linux-firmware + signed wireless-regdb)
bash openwrt612/build-mac.sh out/telstra-image8-PRIVATE.img 23
```

**Keep SSH (dropbear) running, and keep the LAN bridge named `br-lan` with an IPv4 address.** The boot guard counts a
start as good only when both work, because they are the way back in after a mistake. Without them the router restarts
after 5 minutes (4.19: 10), and after three such starts it opens the rescue system instead.

### 3. Flashing Safely (A/B Slot Trial)
Always flash kernel changes from **Slot B** into **Slot A** with a 1-try trial so Slot B stays untouched as automatic fallback:
```sh
# On the build host, before writing either partition (requires unsquashfs):
python3 openwrt612/check-pair.py out/boot-612-122-PRIVATE.img \
  out/telstra-owrt612-23-PRIVATE.img kernel-port/out/openwrt/kernel.notes
# From Slot B (wired Ethernet recommended):
BOOT=out/boot-612-122-PRIVATE.img bash upgrade/slotA-trial-mac.sh out/telstra-owrt612-23-PRIVATE.img kernel
bash upgrade/slotA-trial-mac.sh out/telstra-owrt612-23-PRIVATE.img prepare
TRIES=1 BOOT=out/boot-612-122-PRIVATE.img bash upgrade/slotA-trial-mac.sh out/telstra-owrt612-23-PRIVATE.img trial
# After verifying Slot A + /tmp/bootguard.ok:
bash upgrade/slotA-trial-mac.sh out/telstra-owrt612-23-PRIVATE.img commit
```

Do not use a kernel-only live update or a standalone rootfs upgrade to change
kernel versions. Use the paired slot trial above. Commit only after checking
the kernel, LAN management, Wi-Fi and mobile connectivity.

### Optional shared boot image for the stock Meteor2 eMMC LK

On boards where LK rewrites the stock `root=/dev/mmcblk0p32` placeholder, the same boot image can
serve either slot on that router. LK must pass p28 for A or p41 for B to Linux. **p32 itself is
`pi_img_b`** on these boards. Keep the default fixed roots if the loader is unknown or does not
perform this substitution. This option does not change the rootfs, slot records or fallback policy.

* For a source build, add `-e LK_SLOT_ROOT=1` alongside `-e PROFILE=openwrt` in step 1. This applies to
  both eMMC speeds. Existing fixed-root release DTBs stay fixed.
* Use `export LK_SLOT_ROOT=1` in the host shell for the pair checks and slot trial. In this mode
  the checks require the placeholder and reject fixed roots. Unset the variable for fixed images.
* For B, skip the separate Slot B conversion below. Pass the original shared boot image to
  `check-pair.py --slot b` and use the same path for `BOOT` in the B steps. Keep the backup and
  one-try trial. Check `bootslot` and `root` in `/proc/cmdline` before committing either slot.

### If your router runs from Slot A
Check with `grep -o 'bootslot=.' /proc/cmdline`. Then the new system goes into **Slot B**, and the system you have now stays in
Slot A as the fallback. The system image is the same for both slots. By default the boot image from step 2 always starts
the system in Slot A. **Never write a fixed Slot A image to `boot_b`.** Make a Slot B version of it first:
```sh
python3 kernel/make-boot.py --slot-b out/boot-612-122-PRIVATE.img /path/to/hsm_test_keys out/boot-612-122-b-PRIVATE.img
shasum -a 256 out/boot-612-122-b-PRIVATE.img | cut -c1-64 > out/boot-612-122-b-PRIVATE.img.sha256
python3 openwrt612/check-pair.py --slot b out/boot-612-122-b-PRIVATE.img \
  out/telstra-owrt612-23-PRIVATE.img kernel-port/out/openwrt/kernel.notes

export BOOT=out/boot-612-122-b-PRIVATE.img SSH_AUTH="-i ~/.ssh/router_key"   # or SSH_AUTH=password to be asked for it
bash upgrade/slotA-trial-mac.sh out/telstra-owrt612-23-PRIVATE.img b-install   # saves boot_b and rootfs_b first
bash upgrade/slotA-trial-mac.sh out/telstra-owrt612-23-PRIVATE.img b-trial     # one try, Slot A is the fallback
# After verifying Slot B + /tmp/bootguard.ok (the new system has no password yet):
SSH_AUTH= bash upgrade/slotA-trial-mac.sh out/telstra-owrt612-23-PRIVATE.img b-commit
```
**Rehearse first.** This needs no image and no build. It starts what Slot B holds now once, and checks that the router returns to
Slot A by itself. It writes only the slot record (8 bytes) and puts it back. It refuses when Slot B holds a **stock system**: that one marks itself as
successful when it starts, so the router would stay on Slot B (#84). The new system does not do that, so its one-try start
below still falls back to Slot A:
```sh
SSH_AUTH=password bash upgrade/slotA-trial-mac.sh - b-test
```
If Slot B does not accept your login, wait: after about 12 minutes the script asks for one power cycle, which brings Slot A back.

Without `b-commit`, the next restart returns to Slot A. `b-back` returns to Slot A later. All of these steps were run on one
router (2027-01-02, from a 6.12 system in Slot A; not yet from a stock system).
`b-restore` puts a saved Slot B back (`BOOT=<results folder>/old-boot_b-PRIVATE.img`, image `old-rootfs_b-PRIVATE.img` from there).
Upgrades from LuCI write the slot they run from. The system image is the same for both.

---

## Documentation

* [docs/FINDINGS.md](docs/FINDINGS.md): boot chain, signing keys, hidden start check, slots, modem/MIPC/AT, antenna switch, stability notes. **Read first.**
* [KERNEL_PORT.md](KERNEL_PORT.md) & [kernel-port/STATUS.md](kernel-port/STATUS.md): historical Linux 6.12 port log and bring-up notes.
* [openwrt612/README.md](openwrt612/README.md): details of the 6.12 OpenWrt 25.12.7 image and overlay scripts.
* [docs/BUILD.md](docs/BUILD.md): building the 4.19 image from your own firmware dump.
* [docs/INSTALL.md](docs/INSTALL.md): first install from stock firmware, upgrades, risks and safety rules.
* [kernel.md](kernel.md): closed vs open components across the device.
* [docs/TESTING.md](docs/TESTING.md): QEMU test suite coverage.
* [docs/STOCK-FIRMWARE.md](docs/STOCK-FIRMWARE.md): audit notes on the third-party stock firmware.

## Contributing & Testing

The offline tests run on GitHub for every pull request, with BusyBox ash and dash.

Issues and PRs are welcome — especially if you own an AW1000 Ultra / Telstra 5G Modem 2 and can help test:

- **2.5G WAN (`eth0` / RTL8221B)** throughput above 1 Gbit/s
- **Other hardware revisions or carrier variants** (board DTB/GPIO differences, newer Fibocom FG360 baseband versions/hashes)
- **5-second RESET button** factory-reset path on real hardware

## Licence

The scripts, patches, and programs in this repository are GPL-2.0-only (see [LICENSE](LICENSE)). OpenWrt and Linux kernel
sources keep their own licences. Vendor userspace binaries/blobs copied from your router are not covered and must not be
redistributed publicly.
