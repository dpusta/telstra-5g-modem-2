# OpenWrt 25.12.6 for the Telstra 5G Modem 2 (Arcadyan AW1000 Ultra, MediaTek T750 / MT6890)

Clean, reproducible **OpenWrt 25.12.6** builds for the Telstra 5G Modem 2 ("AW1000 Ultra", board `telstra,meteor2`,
Fibocom FG360-EAU modem), shipped with **both** a modern hardened **Linux 6.12.118** port and the proven **Linux
4.19.190 (Fibocom)** fallback build. Bootloaders (preloader/LK) and modem firmware stay untouched.

> **Status (December 2026): tested and running on real hardware.**
> Slot A runs **Linux 6.12.118 (`owrt15` + `612-21`)** permanently (`tainted=0`, `0` kernel warnings, idle load `~0.10`);
> Slot B keeps **Linux 4.19.190 (image 8)** as an untouched A/B fallback. Read [docs/FINDINGS.md](docs/FINDINGS.md) before
> flashing: a mistake can brick the router and **there is no proven USB/BROM recovery method** for this model.

**Write-up:** [Part 1](https://blog.euhe.eu/posts/second-hand-router-backdoor/) covers why this project exists: a resold unit that came
pre-joined to the seller's Tailscale network, plus what else was in the stock firmware. [Part 2](https://blog.euhe.eu/posts/telstra-5g-modem-2-linux-6-12/)
walks through the Linux 6.12 port trial by trial.

> **This project is free.** Its only source is this repository, and its only releases are on this repository's
> [Releases](https://github.com/dpusta/telstra-5g-modem-2/releases) page. Paid or token-locked firmware for this router
> built on it (for example "Byte Ultra") is not mine, and I don't support it. The code is GPL-2.0: if you bought such a
> build, you are entitled to its full source code from the seller.

## Two Kernel Tracks

| | **Linux 6.12.118** *(Recommended — Slot A)* | **Linux 4.19.190** *(Fallback — Slot B)* |
|---|---|---|
| **Current release** | `owrt15` + `612-22` | Fibocom 4.19.190 + `image 8` |
| **Build location** | `kernel-port/` + `openwrt612/` | `build.sh` + `setup/` + `full/` |
| **Kernel** | Self-built mainline 6.12.118 + MT6890/eCCCI backport | Signed Fibocom FG360 NA 4.19.190 + board DTB |
| **Wi-Fi (2× MT7915)** | Mainline `mt7915e` (`mt76`) + signed `regulatory.db`, standard LuCI Wireless (use `HE80` on 5 GHz for full 4×4 chains; `HE160` drops MT7915 to 2×2) | Vendor `mt_wifi` + `mtk_warp` (WED), custom LuCI page (needs reboot to apply) |
| **Firewall & Offload** | **`firewall4` (`nftables`)** + 4-core IRQ/RPS balancing (`telstra-tune`; single-CPU RPS on `ccmni1` and Software Flow Offload off by default to avoid UDP gaming jitter — toggleable in LuCI) | Legacy `fw3` (`iptables-legacy`) + vendor `hw_nat` |
| **QoS / Bufferbloat** | `fq_codel` on 5G + default qdisc (`CAKE` + `tc-tiny` built in for optional bandwidth-capped SQM), `BBR`, 4 MiB socket buffers | Basic qdiscs (bypassed by `hw_nat`) |
| **Mobile data (5G/LTE)** | 5G NSA + LTE CA, **IPv4 + IPv6** (`/64` delegated to LAN), auto-reconnect, optional **automatic band selection** (Cellular page: avoids congested sub-1 GHz LTE bands, falls back to all bands by itself) | 5G NSA + LTE CA, IPv4 only |
| **VPN & VLANs** | Built-in **WireGuard** + NEON ChaCha20/Poly1305, built-in **802.1Q VLANs** | Not included |
| **Hardening** | `FORTIFY_SOURCE`, `INIT_ON_ALLOC_DEFAULT_ON`, `ZERO_CALL_USED_REGS`, `MODULE_SIG_FORCE`, `dmesg_restrict=1`, `vm.mmap_rnd_bits=24`, no `/dev/mem` or `debugfs`, **`procd-ujail` + `procd-seccomp`** | No namespaces/seccomp (4.19 kernel limits) |
| **Thermals & Cooling** | Kernel LVTS (12 zones) + board NTCs + 5G PA MUTT cooler (no `thermal_core` needed) | Vendor `thermal_core` + kernel thermal zones |
| **LuCI `sysupgrade`** | Slot A (`rootfs_a`, `telstra-meteor2-612-p28-v1`), keeps settings, enforces `mt7915e.ko` match | Slot B (`rootfs_b`, `telstra-meteor2-p41-v1`), keeps settings |
| **Shared features** | Official signed OpenWrt 25.12.6 packages, Cellular LuCI page, working antenna switch, board MACs from `nvcfg`, status LEDs + LIGHT/WPS/RESET buttons, boot guard + RAM rescue, storage RO locks, zero vendor remote access | Same |

---

## Prebuilt 6.12 Kernel Release (Pure GPL-2.0)

Prebuilt **Linux 6.12.118 (`owrt15`)** kernel artifacts — **100% GPL-2.0, zero proprietary vendor binaries or router
flash bytes** — are published under **Releases** ([`v25.12.6-6.12-owrt15`](https://github.com/dpusta/telstra-5g-modem-2/releases/tag/v25.12.6-6.12-owrt15)) so you don't have to compile the kernel yourself:

- `telstra-meteor2-6.12.118-owrt15-Image.gz` — compiled Linux 6.12.118 `Image` (`gunzip` into `kernel-port/out/openwrt/Image`)
- `telstra-meteor2-6.12.118-owrt15-mt6890-meteor2.dtb` — board device tree (`kernel-port/out/openwrt/mt6890-meteor2.dtb`)
- `telstra-meteor2-6.12.118-owrt15-modules.tar.gz` — the 3 signed `mt76`/`mt76-connac-lib`/`mt7915e` `.ko` modules (`kernel-port/out/openwrt/modules/`)
- `telstra-meteor2-6.12.118-owrt15-config` — exact kernel `.config` (`kernel-port/out/openwrt/config`)
- `SHA256SUMS` — SHA-256 checksums

Because the OpenWrt rootfs images copy 6 vendor modem daemons and 10 libraries (and, for 4.19, vendor kernel modules and the 2.5G PHY program `aqrd` with its 2 firmware files)
from **your own router's firmware**, full rootfs `.img`/`.bin` files are **built locally** from your own `rootfs_b.img`
dump and never redistributed here.

---

## Building From Source

### 1. Linux 4.19.190 + OpenWrt 25.12.6 (Slot B / base vendor extract)
```sh
# 1. Raw copies of rootfs_b (p41) and boot_b (p39) from YOUR router while running stock firmware
ssh root@192.168.1.1 'cat /dev/mmcblk0p41' > rootfs_b.img
ssh root@192.168.1.1 'cat /dev/mmcblk0p39' > out/boot-original-PRIVATE.img
# 2. Once: tools, vendor files, SDK builds, official base system (needs Docker; arm64 host recommended)
./build.sh setup rootfs_b.img
# 3. Build raw image + LuCI sysupgrade .bin
VERSION=8 ./build.sh image
```

### 2. Linux 6.12.118 + OpenWrt 25.12.6 (Slot A)
```sh
# 1. Build the 6.12.118 kernel, DTB, and signed mt76/mt7915e modules (or unpack the Release assets into kernel-port/out/openwrt/)
docker build --platform linux/arm64 -t telstra-kp-img kernel-port
docker run -d --name telstra-kp --platform linux/arm64 -v "$PWD/kernel-port:/p" -v kport:/k telstra-kp-img sleep infinity
docker exec -e PROFILE=openwrt telstra-kp bash /p/scripts/build.sh

# 2. Pack & sign boot_a with your router's boot header + MediaTek SDK test keys
STOCK_TEXT_OFFSET=1 python3 kernel/make-boot.py --raw out/boot-original-PRIVATE.img \
  kernel-port/out/openwrt/Image kernel-port/out/openwrt/mt6890-meteor2.dtb \
  /path/to/hsm_test_keys out/boot-612-owrt15-PRIVATE.img
shasum -a 256 out/boot-612-owrt15-PRIVATE.img | cut -c1-64 > out/boot-612-owrt15-PRIVATE.img.sha256

# 3. Build the clean OpenWrt 25.12.6 rootfs + LuCI sysupgrade .bin (auto-fetches linux-firmware + signed wireless-regdb)
bash openwrt612/build-mac.sh out/telstra-image8-PRIVATE.img 22
```

### 3. Flashing Safely (A/B Slot Trial)
Always flash kernel changes from **Slot B** into **Slot A** with a 1-try trial so Slot B stays untouched as automatic fallback:
```sh
# From Slot B (wired Ethernet recommended):
BOOT=out/boot-612-owrt15-PRIVATE.img bash upgrade/slotA-trial-mac.sh out/telstra-owrt612-22-PRIVATE.img kernel
bash upgrade/slotA-trial-mac.sh out/telstra-owrt612-22-PRIVATE.img prepare
TRIES=1 BOOT=out/boot-612-owrt15-PRIVATE.img bash upgrade/slotA-trial-mac.sh out/telstra-owrt612-22-PRIVATE.img trial
# After verifying Slot A + /tmp/bootguard.ok:
bash upgrade/slotA-trial-mac.sh out/telstra-owrt612-22-PRIVATE.img commit
```

Kernel-only update of a running, committed `612-19` system (config, DTB and modules unchanged, as `owrt14` → `owrt15`):
```sh
# writes boot_a + a one-try trial record, reboots; a kernel that fails falls back to Slot B
TRIES=1 SSH_AUTH="-o BatchMode=yes" BOOT=out/boot-612-owrt15-PRIVATE.img bash upgrade/slotA-trial-mac.sh out/telstra-owrt612-19-PRIVATE.img live
# after /tmp/bootguard.ok:
SSH_AUTH="-o BatchMode=yes" bash upgrade/slotA-trial-mac.sh out/telstra-owrt612-19-PRIVATE.img commit
```

---

## Documentation

* [docs/FINDINGS.md](docs/FINDINGS.md): boot chain, signing keys, hidden start check, slots, modem/MIPC/AT, antenna switch, stability notes. **Read first.**
* [KERNEL_PORT.md](KERNEL_PORT.md) & [kernel-port/STATUS.md](kernel-port/STATUS.md): full Linux 6.12 port log, current status, and open items.
* [openwrt612/README.md](openwrt612/README.md): details of the 6.12 OpenWrt 25.12.6 image and overlay scripts.
* [docs/BUILD.md](docs/BUILD.md): building the 4.19 image from your own firmware dump.
* [docs/INSTALL.md](docs/INSTALL.md): first install from stock firmware, upgrades, risks and safety rules.
* [kernel.md](kernel.md): closed vs open components across the device.
* [docs/TESTING.md](docs/TESTING.md): QEMU test suite coverage.
* [docs/STOCK-FIRMWARE.md](docs/STOCK-FIRMWARE.md): audit notes on the third-party stock firmware.

## Contributing & Testing

Issues and PRs are welcome — especially if you own an AW1000 Ultra / Telstra 5G Modem 2 and can help test:

- **2.5G WAN (`eth0` / RTL8221B)** throughput above 1 Gbit/s
- **Other hardware revisions or carrier variants** (board DTB/GPIO differences, newer Fibocom FG360 baseband versions/hashes)
- **5-second RESET button** factory-reset path on real hardware

## Licence

The scripts, patches, and programs in this repository are GPL-2.0-only (see [LICENSE](LICENSE)). OpenWrt and Linux kernel
sources keep their own licences. Vendor userspace binaries/blobs copied from your router are not covered and must not be
redistributed publicly.
