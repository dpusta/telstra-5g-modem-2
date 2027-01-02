> Historical port notes. For OpenWrt 25.12.7 and Linux 6.12.122 follow the [current build instructions](../README.md#building-from-source).

# Linux 6.12 on the Telstra 5G Modem 2 (MT6890): status

Updated 2026-12-23. The current system is OpenWrt 25.12.7 on Linux 6.12.122, running permanently in slot A of the
test router. The rest of this file is the summary of the first port to 6.12.118 in early December. The full history is in
`../KERNEL_PORT.md`.

## Where the test router is now

| | |
|---|---|
| Slot A (active, permanent) | OpenWrt 25.12.7, Linux 6.12.122, image `612-32` |
| Slot B (fallback) | image 8 (OpenWrt 25.12 on the Fibocom 4.19 kernel), with the newer connection monitor |
| misc | `00414230000000000f0201010e020101` (A 15/2/successful, B 14/2/successful) |

Added since that first port: CPU frequency scaling, per-core idle, KASLR, HS400 storage with a 52 MHz variant, USB
host, PPPoE, Ethernet hardware offload and experimental Wi-Fi offload (WED).

## What works on 6.12.118

| Area | State | How |
|---|---|---|
| Boot | ✅ | signed boot image (stock header + test keys), LK loads it on slot A; `bootslot=a` |
| Clocks / power | ✅ stock values | Vcore DVFS started (ATF VCOREFS SMC + DVFSRC init + level 3): NETSYS clocks right; MD1, PEXTP power domains |
| Ethernet | ✅ | 4 LAN sockets = MT7531 switch (lan1–lan4, switch ports 0–3); **WAN socket = eth0 = RTL8221B 2.5G** (tested at 1G, the Mac's limit); QDMA v2 TX fix |
| 5G | ✅ | vendor CCCI/CCMNI/DPMAIF backport, LK-started modem, image 8's modem programs from RAM copies (all storage read-only), data call, NAT |
| 5G reconnect | ✅ tested | `modem_keep`/`modem_watch` (as image 8's telstra-monitor + data-path check): drop → detected ≈2 min → reconnect (10 s → 5 min backoff) |
| IPv6 | ✅ tested | ccmni = ARPHRD_RAWIP; /64 from the call or the network's RA; radvd on the LAN (SLAAC + carrier DNS); ip6tables (replies + needed ICMPv6 only) |
| Wi-Fi | ✅ | two MT7915 on PCIe (pcie0 = 5 GHz cal, pcie1 = 2.4 GHz cal), mainline mt7915e + board EEPROM from nvcfg (apply.py 26), linux-firmware + signed regdb; hostapd; country CZ |
| User's Wi-Fi | ✅ | their image 8 settings baked into the **test** image "for now" (`out/wifi-telstra_wifi-PRIVATE`); starts by itself at boot (~30 s) |
| Temperature | ✅ | LVTS (vendor driver ported, efuse cells via mtk-devinfo from LK's atag): 12 zones, critical 115 °C, HW reset 117 °C; board NTCs (5 zones, critical 100 °C) |
| 5G PA cooling | ✅ tested | MUTT coolers over CCCI: PA NTC 82 °C → TX duty-cycle limit (step-wise), 90 °C → mobile data off |
| Lights | ✅ | 10 gpio-leds; status / internet / Wi-Fi / signal (green/yellow/red) / 5G as image 8 |
| Buttons | ✅ (LIGHT, WPS tested) | gpio-keys; LIGHT = lights off/on, WPS = logged, RESET held 5 s = end the session (untested) |
| Kernel health | ✅ | untainted (the early-ioremap leak of the boot RAM log was fixed in full102); 11 harmless boot warnings |
| Ethernet MACs | ✅ | the router's own (nvcfg lan_mac / wan_mac) |
| Crash logs | ✅ | full kernel log in the stock ramoops zone, saved to `/root/crash-logs` after an unclean restart |
| Restart | ✅ | the watchdog keeps running (31 s) while the drivers shut down, so a hang there ends in a reset (`mtk-wdt-restart.patch`; tested with a deliberate hang: back online after 90 s, a normal restart takes 55 s) |

## Open items

| # | Item | Notes |
|---|---|---|
| 1 | ~~Ethernet MAC is random each boot~~ | **fixed (full105)**: `net_macs` sets nvcfg `lan_mac` (eth1, lan1–4, br-lan) and `wan_mac` (eth0), down/set/up (the driver refuses live changes); `/chosen` mac0/mac1 are "NULL". The driver's probe-time "random MAC" message remains |
| 2 | ~~pcie2 link-down at boot~~ | **fixed (full104)**: pcie2 + its PHY disabled (empty slot) |
| 3 | ~~`md1_sim1_hot_plug_eint` inside the SPMI node~~ | **fixed (full104)**: moved to the root (the CCCI RPC port finds it by name and gives it to the modem: GPIO_SIM1_HOT_PLUG answered) |
| 4 | "Kernel image misaligned", "KASLR disabled" | Resolved in the 25.12.7 build with an aligned entry stub and early KASLR seed. LK is unchanged. |
| 5 | ~~Stability run~~ | **done** (2026-12-04/05) |
| 6 | ~~CPU frequency scaling / CPU idle / `mtk_ppe`~~ | **done in the 25.12.7 build** (first dropped, then added in #6). `mtk_ppe` still does not accelerate 5G (`ccmni1`) |
| 7 | PMIC die temperatures | not read (PMIC has its own over-temperature shutdown) |
| 8 | DPMAIF "get null skb" | seen once (2026-12-03), not since; dump code in place |
| 9 | RESET-hold not pressed yet | |
| 10 | ~~Clean OpenWrt 25.12 build on 6.12~~ | **done & committed on Slot A** (`owrt14` + `612-19`, `firewall4` + Flow Offload, `CAKE`, `BBR`, `HE160`, 4-core IRQ/RPS tuning, `tainted=0`, Slot-A `sysupgrade`) |
| 11 | Inbound TCP stalls on 5G (issue #2) | **fixed (apply.py 31, owrt15, flashed + committed 2026-12-12)**: the vendor ccmni hands TCP to GRO outside a NAPI poll; since 5.4 GRO only delivers `napi->rx_list` at `gro_normal_batch` (8), so TCP waited for 8 packets from any flow (0.02–0.9 s connects on a quiet link, seconds on others; ICMP/UDP fine). The driver now calls `gro_normal_list()` after each flush; `openwrt612/files/etc/sysctl.d/98-ccmni-gro.conf` (`gro_normal_batch=1`) is the backstop for older kernels. Verified on owrt15 with `gro_normal_batch=8`: 15 connects to 1.1.1.1 in 20–40 ms (612-19: 0.02–0.86 s). Kernel-only update: the rootfs and its modules stay valid (same signing key, byte-identical `.ko`); `slotA-trial-mac.sh live` now also accepts the committed slot-A record and restarts OpenWrt with `reboot` |

## Build, sign, flash (from the Mac)

```sh
# build (container telstra-kp; gate on rc=0 and "apply: all edits present")
docker exec -e PROFILE=netboot -e STAGE_MARKERS=1 telstra-kp sh -c /p/scripts/build.sh
# sign
K=$SP/sdk/release_sdk/mtk/tools/common/security/tool/hsm_test_keys
STOCK_TEXT_OFFSET=1 python3 kernel/make-boot.py --raw out/boot-reseller-ORIGINAL-PRIVATE.img \
  kernel-port/out/netboot/Image kernel-port/out/netboot/mt6890-meteor2.dtb "$K" out/boot-612-fullN-PRIVATE.img
# flash from a running 6.12 test system (boot_a only, misc = one slot-A try, boot_b checked unchanged)
SSH_AUTH="-i ~/.ssh/router_key -o IdentitiesOnly=yes -o BatchMode=yes" TRIES=1 \
  BOOT=out/boot-612-fullN-PRIVATE.img bash upgrade/slotA-trial-mac.sh out/telstra-image8-PRIVATE.img live
```

## Kernel pieces added for this board (kernel-port/backport, scripts/apply.py)

- SoC: MT6890 clocks, power domains (incl. MD1, PEXTP), Vcore DVFSRC (`mtk-dvfsrc-mt6890.c`), MT6330 LP settings over SPMI
- Network: mtk_eth QDMA v2 fixes, RTL8221B on eth0, MT7531 DSA
- Modem: vendor eCCCI / CCMNI / DPMAIF / ccci_util backport (ccmni as ARPHRD_RAWIP)
- Thermal: `m2_soc_temp_lvts.c` + `m2_lvts_v5.c`, `m2_board_temp.c`, `m2_md_cooling.c`; nvmem `m2-mtk-devinfo.c`
- Wi-Fi: mt7915e board EEPROM per PCI domain (apply.py 26)
- Debug: `meteor2-ramlog.c` (console copy into the stock ramoops zone)

## Safety rules in force

Never write proinfo/p14, IMEI or calibration, bootloaders, TEE or modem firmware; misc only through the slot script;
explicit approval for flashing (the user approved the trial/flash loop); the test system sets every block device
read-only; never print the user's Wi-Fi name or password; no settings in images except the Wi-Fi exception above
(test images only).

## 2026-12-05: Polished & hardened OpenWrt on 6.12 (`owrt14` + `612-19`) committed

* **Running in Slot A (committed):** `boot_a` = `out/boot-612-owrt14-PRIVATE.img`, `rootfs_a` = `out/telstra-owrt612-19-PRIVATE.img` (user settings preserved via `/upper/sysupgrade.tgz`). `misc` `00414230000000000f0201010e020101` (A 15/2/successful, B 14/2/successful, verified `iflag=direct`).
* **Active features verified:** `tainted=0`, `0` kernel warnings, idle load `~0.05–0.15`, silent `dmesg`, board model `"Telstra 5G Modem 2 (Arcadyan AW1000 Ultra)"`, `antenna=internal`, `firewall4` (Software Flow Offload off by default to avoid raw-IP `ccmni1` UDP gaming jitter, toggleable in LuCI), 4-core IRQ/RPS balancing (`telstra-tune` + `99-telstra-tune` hotplug, single-CPU RPS on `ccmni1`), `fq_codel` on `ccmni1` + default (`CAKE` built in for optional shaped SQM) + `BBR` + 4 MiB socket buffers, built-in 802.1Q + WireGuard + NEON crypto, `FORTIFY_SOURCE` + `INIT_ON_ALLOC_DEFAULT_ON` + `ZERO_CALL_USED_REGS` + `MODULE_SIG_FORCE` + `vm.mmap_rnd_bits=24` + `procd-ujail`/`procd-seccomp`, 5 GHz `HE80` (4×4, 1.1+ Gbps, 0 TX failures) + 2.4 GHz `HE20`, 5G IPv4+IPv6, cool thermals (36–42 °C), bootguard healthy, and Slot-A 6.12 `sysupgrade`.
* **Slot B (fallback):** image 8 (vendor 4.19) untouched; `slotA-trial-mac.sh <img> back` switches back.
