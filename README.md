# OpenWrt 25.12 for the Telstra 5G Modem 2 (Arcadyan AW1000 Ultra, MediaTek T750 / MT6890)

A clean, reproducible OpenWrt 25.12.6 system for the Telstra 5G Modem 2 ("AW1000 Ultra", board `telstra,meteor2`,
Fibocom FG360-EAU modem). It replaces the router's system partition and, optionally, the reseller's kernel with Fibocom's own
signed kernel (no licence lock, no start check: see FINDINGS §4). Bootloaders and modem firmware stay as they are.

Everything userspace is official OpenWrt 25.12.6 (signature-checked packages) plus small, readable scripts from this
repository. The router's own closed drivers and modem programs (50 kernel modules, 6 programs, 10 libraries) are copied
from **your own router's firmware** at build time; none of them are in this repository.

> **Status (December 2026): tested on one router, over a few days.** Tested on real hardware:
> starts from storage, 5G NSA + LTE carrier aggregation, both Wi-Fi radios, hardware NAT, firmware upgrades with kept
> settings. Read [docs/FINDINGS.md](docs/FINDINGS.md) before you do anything: a mistake can brick the router and
> **there is no proven recovery method** for this model.

## What you get

| Feature | Notes |
|---|---|
| OpenWrt 25.12.6 userspace, LuCI | official packages; one patched package (`ubusd`, for the old 4.19 kernel) |
| Mobile data (5G NSA / LTE) | netifd protocol `telstra`, driving the original MediaTek MIPC modem programs |
| **Cellular page** (Network → Cellular) | operator, 4G/5G bands, RSRP/RSRQ/SINR, signal %, carrier aggregation, neighbour cells, temperatures, antenna in use, network mode switch, reconnect |
| Wi-Fi (MT7915, 2.4 + 5 GHz) | own LuCI page; settings apply after a restart (restarting the vendor driver while running corrupted memory in tests) |
| Status lights | signal green/yellow/red by signal %, 5G light on while on 5G, internet, Wi-Fi |
| Antenna switch | actually works (the stock firmware's switch never did: see FINDINGS) |
| UPnP IGD / PCP / NAT-PMP | official `luci-app-upnp` + `miniupnpd-iptables`, off by default (with carrier-grade NAT it only helps inside your network) |
| Firmware upgrades from LuCI | System → Backup / Flash firmware, "keep settings"; writes only `rootfs_b`, critical window ~8 MiB |
| Start guard + rescue | counts failed starts; after 3, a memory-only rescue system with wired SSH |
| Storage lock | every partition except the system partition is set read-only at start |
| No vendor remote access | no TR-069, no Fibocom management daemons, no third-party tunnels/proxies, no USB debug |

Not included / not working: IPv6 on the mobile side (IPv4 only by design), SQM (bypassed by the hardware NAT, see
FINDINGS), calls/SMS, standalone 5G (not available on the tested network).

## Documentation

* [docs/FINDINGS.md](docs/FINDINGS.md): everything learned about this router: boot chain, signing keys, the kernel's
  hidden start check, slots, the modem, AT commands over MIPC, the antenna switch, stability notes. **Read first.**
* [docs/BUILD.md](docs/BUILD.md): how to build the image from your own firmware dump.
* [docs/INSTALL.md](docs/INSTALL.md): first install from the stock firmware, later upgrades, risks and what to never do.
* [kernel.md](kernel.md): what is still not built from source (kernel, vendor programs, firmware) and the to-do list.
* [docs/TESTING.md](docs/TESTING.md): the QEMU test suite and what each test covers.
* [docs/STOCK-FIRMWARE.md](docs/STOCK-FIRMWARE.md): audit notes on the third-party stock firmware these routers are often sold with.

## Quick start (build)

```sh
# 1. a raw copy of rootfs_b (partition 41) from YOUR router, made while it runs the stock firmware
ssh root@192.168.1.1 'cat /dev/mmcblk0p41' > rootfs_b.img
# 2. once: tools, vendor files, SDK builds, official base system (needs Docker; an arm64 host is recommended)
./build.sh setup rootfs_b.img
# 3. the image and the upgrade file
./build.sh image
```

The outputs (`out/*PRIVATE*`) contain your router's vendor files: keep them private.

## Licence

The scripts and programs in this repository are GPL-2.0-only (see LICENSE). OpenWrt and its packages keep their own
licences. The vendor files copied from your router at build time are not covered and must not be redistributed.
