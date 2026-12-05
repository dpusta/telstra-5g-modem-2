# Linux 6.12 on the Telstra 5G Modem 2 (MT6890): status

Snapshot of 2026-12-05. **Slot A runs the optimized, hardened OpenWrt 25.12.6 on Linux 6.12 permanently** (`owrt13` + `612-18`). The full history is in `../KERNEL_PORT.md`; this file is the summary.

## Where the router is now

| | |
|---|---|
| Slot A (active, permanent) | boot_a = `out/boot-612-owrt13-PRIVATE.img` (`052b7e6a…`); rootfs_a = `out/telstra-owrt612-18-PRIVATE.img` (`7a54a9a3…`) |
| Slot B (fallback) | image 8 (OpenWrt 25.12 on Fibocom 4.19 kernel) with prior settings: untouched |
| misc | `00414230000000000f0201010e020101` (A 15/2/successful, B 14/2/successful) |
| LuCI sysupgrade archive | `out/telstra-owrt612-18-upgrade-PRIVATE.bin` (`2d73b77f…`, format `telstra-meteor2-612-p28-v1`) |

## What works on 6.12.118

| Area | State | How |
|---|---|---|
| Boot | ✅ | signed boot image (stock header + test keys), LK loads it on slot A; `bootslot=a` |
| Clocks / power | ✅ stock values | Vcore DVFS started (ATF VCOREFS SMC + DVFSRC init + level 3): NETSYS clocks right; MD1, PEXTP power domains |
| Ethernet | ✅ | 4 LAN sockets = MT7531 switch (lan0–lan4, one has no socket); **WAN socket = eth0 = RTL8221B 2.5G** (tested at 1G, the Mac's limit); QDMA v2 TX fix |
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
| Crash logs | ✅ | console copy in the stock ramoops zone (readable from slot B after a failed boot) |

## Open items

| # | Item | Notes |
|---|---|---|
| 1 | ~~Ethernet MAC is random each boot~~ | **fixed (full105)**: `net_macs` sets nvcfg `lan_mac` (eth1, lan0–4, br-lan) and `wan_mac` (eth0), down/set/up (the driver refuses live changes); `/chosen` mac0/mac1 are "NULL". The driver's probe-time "random MAC" message remains |
| 2 | ~~pcie2 link-down at boot~~ | **fixed (full104)**: pcie2 + its PHY disabled (empty slot) |
| 3 | ~~`md1_sim1_hot_plug_eint` inside the SPMI node~~ | **fixed (full104)**: moved to the root (the CCCI RPC port finds it by name and gives it to the modem: GPIO_SIM1_HOT_PLUG answered) |
| 4 | "Kernel image misaligned", "KASLR disabled" | cosmetic (LK loads at 0x40080000; no seed) |
| 5 | Stability run | **running** 09:40–12:40 on full105 (scratchpad `stability-*.log` + `-errors.log`: every new kernel warning/error, taint, services, interface errors, daemon log errors) |
| 6 | No CPU frequency scaling / CPU-GPU passive cooling | CPUs stay at LK's frequency; hard limits are in place |
| 7 | PMIC die temperatures | not read (PMIC has its own over-temperature shutdown) |
| 8 | DPMAIF "get null skb" | seen once (2026-12-03), not since; dump code in place |
| 9 | RESET-hold not pressed yet | |
| 10 | Clean OpenWrt 25.12 build on 6.12 | **built, dry-run passed, flash after the stability run** (`openwrt612/`, `out/telstra-owrt612-1-PRIVATE.img` + `out/boot-612-owrt1-PRIVATE.img`, slot script step `owrt`). Request (user, 2026-12-04): only our tools (Cellular page etc.), no settings carried over, flashed to slot A (boot_a + rootfs_a), image 8 kept in B. Needs `root=/dev/mmcblk0p28` on the kernel command line (LK passes none) and a slot-A "commit" step after it proves itself |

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

## 2026-12-05: Optimized & hardened OpenWrt on 6.12 (`owrt13` + `612-18`) committed

* **Running in Slot A (committed):** `boot_a` = `out/boot-612-owrt13-PRIVATE.img`, `rootfs_a` = `out/telstra-owrt612-18-PRIVATE.img` (with user settings restored and post-reboot verified). `misc` `00414230000000000f0201010e020101` (A 15/2/successful, B 14/2/successful).
* **Active features verified:** board model `"Telstra 5G Modem 2 (Arcadyan AW1000 Ultra)"`, `firewall4` + Software Flow Offload (`flowtable ft` on `br-lan`/`ccmni1`/`eth0`), `fq_codel` default qdisc + CAKE/HTB/IFB/BBR, built-in 802.1Q, WireGuard + NEON crypto, `FORTIFY_SOURCE` + `INIT_ON_ALLOC_DEFAULT_ON` + `ZERO_CALL_USED_REGS` + `MODULE_SIG_FORCE` (3 signed `mt76`/`mt7915e` modules loaded) + `vm.mmap_rnd_bits=24` + `procd-ujail`/`procd-seccomp`, `PREEMPT_VOLUNTARY`, 5G IPv4+IPv6, dual-band Wi-Fi APs, bootguard healthy, and Slot-A 6.12 `sysupgrade` (`telstra-meteor2-612-p28-v1`).
* **Slot B (fallback):** image 8 (vendor 4.19) untouched; `slotA-trial-mac.sh <img> back` switches back.
