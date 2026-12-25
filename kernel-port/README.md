# Linux 6.12.122 for the Telstra 5G Modem 2

Use PROFILE=openwrt and the [paired build instructions](../README.md#building-from-source).
The optional [GNSS modules](gnss/README.md) must use the same build and signing key.

## Earlier bring-up results

**State (2026-12-02, after the second and third (Ethernet) reviews in `../KERNEL_PORT.md`): the full kernel links clean, dtc clean, and a
signed boot image is made offline by `../kernel/make-boot.py --raw`.**
`Image` and `mt6890-meteor2.dtb` are in `out/` with SHA256SUMS. Everything in the staged
plan that can be done without hardware now compiles and links **built-in** (=y):
clocks, pinctrl, MMC, Ethernet (GMAC/SGMII), the complete vendor eCCCI/CCMNI modem
subsystem, and the PCIe host + PHY pair for Wi-Fi. What has *not* happened yet: any boot
on real hardware (that needs a packed boot image + a serial console + your approval; see
"Next" below).

## What this builds

Linux **6.12.122** (official tarball, checksum verified) plus this MT6890's platform glue,
taken from the FG360 SDK source tree (`whirlpool/fg360-sdk-decrypted.tar.gz`,
`release_sdk/mtk/ext_kernel-4.19/`):

| Added to the 6.12 tree | Source | Status |
|---|---|---|
| `drivers/clk/mediatek/clk-mt6890.c` | SDK (unmodified data tables) | compiles |
| `drivers/pinctrl/mediatek/pinctrl-mt6880.c` + `pinctrl-mtk-mt6880.h` | SDK (paris framework — the same one mainline uses) | compiles |
| `include/dt-bindings/clock/mt6890-clk.h`, `.../pinctrl/mt6880-pinfunc.h` | SDK | as-is |
| `arch/arm64/boot/dts/mediatek/mt6890-meteor2.dts` | ours, written from the stock DTB (`scratchpad/meteor2.dts`) | assembles, dtc-clean |
| `drivers/mmc/host/mtk-sd.c`: `mediatek,mt6880-mmc` match | 1-line addition reusing MT8183 host data | compiles, unverified |

The DT covers: 4×A55 + PSCI + GICv3 + arch timer (nodes verbatim from the stock DTB),
the four clock providers (`topckgen`/`infracfg_ao`/`pericfg`/`apmixedsys`), the pin
controller with the board's MMC pin groups, console UART0 (921600, `earlycon` pre-set),
and mmc0 (the eMMC that holds the rootfs).

## Pipeline (all inside Docker, reproducible)

```
# once: a build container with the kernel's build tools, a volume for the trees, this folder mounted at /p
docker volume create kport
docker run -d --name telstra-kp -v kport:/k -v "$PWD":/p debian:trixie-slim sleep infinity
docker exec telstra-kp sh -c 'apt-get update && apt-get -y install build-essential bc bison flex libssl-dev \
  libelf-dev python3 rsync cpio curl xz-utils device-tree-compiler busybox-static'

# every build
docker exec telstra-kp bash /p/scripts/build.sh            # TELNET=1: adds a no-password telnet shell (lab only)
```

`scripts/build.sh` → `prepare.sh`: `pristine.sh` makes sure the official `linux-6.12.122.tar.xz` is unpacked in
`/k/linux-6.12.122` (downloaded from kernel.org if missing and checked against a pinned sha256; never modified),
copies it over `/k/linux`, overlays `backport/`, runs `scripts/apply.py`, then `scripts/config.sh` (arm64 defconfig,
all other arm64 platforms off, `config/meteor2.config` on top, every fragment line checked in the final `.config`).
build.sh then generates the initramfs list (`initramfs/init` + Debian's static busybox) and builds `Image dtbs`.
Results: `out/Image`, `out/mt6890-meteor2.dtb`, `out/config`, `out/SHA256SUMS`; the build fails if `image_size` does
not fit LK's 40 MiB kernel window. Full log: `/k/make.log`.

Boot image (signed like the router's own; nothing is written anywhere):

```
python3 ../kernel/make-boot.py --raw <router boot.img> out/Image out/mt6890-meteor2.dtb <SDK hsm_test_keys> boot-612.img
```

The stock tree for comparison: the router's boot image carries it in an Android dt_table container (magic `d7b7ab1e`,
one entry, the FDT at offset 0x40 of the dtb area); cut it out and run `dtc -I dtb -O dts`.

## Edits made to the vendor sources (complete list)

1. **pinctrl-mt6880.c** — probe wired the mainline way: `.data` in the of-table,
   `mtk_paris_pinctrl_probe` directly, `pm_sleep_ptr()` (6.12 changed the probe signature).
2. **clk-mt6890.c** — removed the vendor debug/bring-up block only (`clkdbg*.h` includes,
   the `set_custom_cmds` command table and the `pll_force_off`/`subsys_force_off` debug
   helpers). No data table touched.
3. **clk-mt6890.c** — `MUX_CLR_SET_UPD` → mapped to mainline's identical 11-argument
   `MUX_GATE_CLR_SET_UPD` via a one-line macro shim.
4. **clk-mt6890.c** — probes updated to the 6.12 clock API: `clk_hw_onecell_data`,
   `mtk_clk_register_gates(dev, node, …)`, muxes/composites take `dev`, provider is
   `of_clk_add_hw_provider(of_clk_hw_onecell_get)`; added `#include "clk-pll.h"`.
5. **clk-mt6890.c PLL macro** — dropped `.iso_mask`, `.pwron_mask`, `.rst_bar_reg`:
   mainline's `clk-pll.c` has no isolation/power-on sequence and drives the reset-bar bit
   at CON0 via `rst_bar_mask` (kept). The PLLs are already locked at boot (all are
   `PLL_AO`); we only reparent/set-rate later, so this is safe for bring-up but is a
   known semantic approximation to revisit before trusting `clk_set_rate` on them.

## Stage 3/4 complete (Dec 2, second+third passes): Ethernet, eCCCI, PCIe — all compile and link

Per the "backport everything first, then test" decision:

* **GMAC/Ethernet — done (with a second pass, see below).** mainline's `mtk_eth_soc` gained an
  `mt6890_data` entry via `scripts/apply.py` (facts lifted from the vendor fork: `ana_rgc3=0x128`, the
  eight `net_sel/med_sel/...` topckgen clock names, SGMII syscons at 10060000/10070000, classic register
  map for the SGMII paths). DT carries `eth@15100000` with the two MAC engines and the MDIO bus with the
  board's PHYs (AQR112C@8, RTL8221B@7, RTL8211FS@3, exact `ethernet-phy-id…` compatibles so
  `realtek`/`aquantia` bind with their SGMII/2.5G quirks). Built into the Image (`NET_MEDIATEK_SOC=y`;
  requires `--disable NET_DSA`).
  **Second pass (after the "why not gmac3/4" question):** the vendor driver proves MT6890 has only
  **two MAC engines** (`MTK_MAC_COUNT=2`, board table `aqr112c→mac0, rtl8221b→mac0, mt7531AE→mac1,
  rtl8211fs→mac1`); the stock `mac@3/@4` nodes are dead config — alternative PHYs for the same two
  MACs, not extra hardware. That question exposed one real bug — `mt6890_data` lacked the `MTK_SGMII`
  cap, so no SGMII PCS was ever created — now fixed via `MTK_GMAC1_SGMII|MTK_GMAC2_SGMII` (LynxI PCS
  on `sgmiisys0/1`), and one real gap: the MT6890 SGMII **analog companion block** (`mediatek,sgmiisys_phy`
  = syscons 11ED0000/11EE0000, "gen1"=1G / "gen2"=2.5G register sequences run at probe). Added
  `drivers/net/ethernet/mediatek/mtk_sgmii_mt6890.c` (sequences verbatim from the vendor `mtk_sgmii.c`)
  with parsing/probe hooks in apply.py §7b, selected by the vendor `mediatek,physpeed` DT property
  (stock uses 2500 on both paths → gen2). `scripts/try-eth.sh` iterates the subtree.
* **eMMC** — verified against the vendor `msdc_reg.h`: MT6890 uses the 12-bit
  CKDIV/CKMOD_EXTRA layout that mainline's `mtk-sd.c` already handles via
  `clk_div_bits=12`; the borrowed host data is correct for the clock engine. DLL tuning
  (vendor `msdc_tune.c`) is not ported, so the DT is deliberately capped at HS52
  (no HS200/HS400/CQE) until tested.
* **eCCCI (modem) — done.** The vendor subsystem extracted intact into
  `backport/drivers/misc/mediatek/{eccci,ccmni,ccci_util,include,pmic}` (its own Kconfig:
  `MTK_ECCCI_CCIF=y`, `MTK_ECCCI_C2K=y`, platform `mt6890`, `MTK_NET_CCMNI=y`,
  `MTK_ECCCI_CLDMA` forced off — mirrors the vendor config). All 46 files compile and the
  whole subsystem links **built-in** into the Image (208 `ccci_*`/`ccif_*` symbols).
  The API drift 4.19→6.12 was handled by a force-included compat header
  (`drivers/misc/mediatek/include/linux/mtk_ccci_compat.h`, via `subdir-ccflags-y
  -include`) plus mechanical source edits in `apply.py` section 8:

  | 6.12 change hit | Fix |
  |---|---|
  | `ioremap_nocache` gone | `ioremap` |
  | `PDE_DATA` gone | `pde_data` |
  | `netif_napi_add(dev, napi, poll)` now 4-arg with weight | wrapper |
  | `netif_rx_ni` renamed/merged | `netif_rx` |
  | `timespec`/`timeval` gone | `timespec64`, `.tv_usec`→`.tv_nsec/1000` (kept `tv_usec` for the 32-bit compat mirror; `compat_timeval` itself was dropped → local struct) |
  | `rtc_time_to_tm` gone | `time64_to_tm` macro shim (param must not be named `tm` — callers have locals named `tm`) |
  | `file_operations` in /proc → `proc_ops` | converted + `.llseek = default_llseek` |
  | `class_create(name)` 1-arg | dropped owner arg |
  | `vm_flags` |= → `vm_flags_set()` | converted |
  | `for_primary_ifa` gone | `in_dev_for_each_ifa_rcu` + explicit `struct in_ifaddr *ifa` |
  | `ndo_tx_timeout(u64 stats)` wait — now `(dev, unsigned int txqueue)` | signature |
  | `ndo_select_queue` 3-arg mandatory | removed the fallback branch |
  | `kobj_type.default_attrs` → `default_groups` | `fix_ktype` helper (lib_sys.c, ccci_modem.c, ccci_fsm_sys.c) |
  | `struct syscore_ops` moved + `register_syscore_ops` gone | header include + 1-slot `register_syscore` shim; `.suspend` must return `int(void*)`, `.resume` is `void` |
  | `atomic_set` returns void now | dropped `return atomic_set(...)` (cldma/dpmaif/ccif hifs) |
  | platform/syscore remove signatures | void/int conversions |
  | mainline `mtk_sip_svc.h` lacks `MTK_SIP_KERNEL_CCCI_*` SMC IDs | grafted 0x206/0x505 (+ PCIe 0x522) from the vendor header |
  | `MTK_SIP`/`bootprof`/PMIC headers | vendor headers copied into the include tree + `-I` flags |
  | `__inval_dcache_area` (arm32 era) | `dma_rmb()` stub (dpmaif is not the active HIF; CCIF is) |
  | `vmd1_pmic_setting_on/off` live in the MT6330 PMIC stack (not ported) | `eccci/mt6890/ccci_pmic_glue.c`: the vendor's own commented-out `__weak` no-op stubs, restored; rail stays as the bootloader left it |

  `scripts/try-misc.sh` iterates just this subtree (46/46 files, 0 errors).
* **PCIe — done (for Wi-Fi Stage 5).** mainline's `pcie-mediatek-gen3` is the mt8192/en7581
  IP; the SDK's version is what matches MT6890 (3 hosts at 11280000/11288000/11290000,
  `mt6890` pre-init: RC phy-mode bit at 0x10005000+0x600, VCOREFS SMC, mtcmos quirk).
  The SDK host driver + `phy-mtk-pcie` (mt6880 PHY: efuse impedance trim, pipe clock) are
  overlaid wholesale and fixed in `apply.py` section 9: 6.12's `devm_pci_alloc_host_bridge`
  parses ranges itself (dropped the manual `pci_parse_request_of_pci_ranges`),
  `PHY_MODE_PCIE_RC` moved into the set_mode submode (`linux/phy/pcie.h`), `remove()`→void,
  provider xlate is `const`. The efuse/`devinfo` provider driver is *not* ported, so PHY
  init warns and keeps boot-default impedance trims instead of failing. DT now has
  pcie0/1/2 + pciephy0/1/2 + PERST pin groups + the efuse node, mirroring the stock DTB
  (ranges, per-port clock IDs 39/41/98/86/113…, IRQs 325/105/106, max-link GEN2/GEN2/GEN3).
  `scripts/try-pcie.sh` iterates the two drivers + dtbs.


## Known approximations / open items (in priority order)

- **"gmac3/gmac4"**: settled — MT6890 has exactly two MAC engines; the stock DT's extra nodes are dead
  config (duplicate reg ids — the vendor driver, `MTK_MAC_COUNT=2`, skips them too). RTL8221B (2.5G) /
  RTL8211FS (GE) are alternative PHYs for mac0/mac1 and are usable by repointing a `phy-handle`
  (plus `mediatek,physpeed = "1000"` on the relevant sgmiisys node for the RTL8211FS → vendor "gen1"
  analog sequence). The SGMII path itself is now fully ported: LynxI PCS (via the `MTK_SGMII` cap that
  was missing before — real bug) + the analog companion sequences in `mtk_sgmii_mt6890.c`.
- **Ethernet (second review)**: both SerDes now run `2500base-x` (LynxI PCS without in-band AN, which is what the
  vendor's forced `SGMII_MODE 0x31120009` amounts to); the MT7531 is a DSA switch on MDIO 0x1f; the AQR112C has a
  driver entry (apply.py §10); the DT gives the three interrupts mainline needs.
- **Ethernet (third review, see `../KERNEL_PORT.md`)**: SGMII power domains (mainline `mtk-pm-domains` + MT6890
  table, apply.py §11), `MTK_QDMA` + SYSCFG0 mux cap, vendor interrupt grouping (RX would otherwise raise SPI 404),
  analog init moved after the PCS (`mtk_mac_finish`), vendor-only PPE reset, PPSC/MDC left at default, vendor PSE
  thresholds, LynxI ID check non-fatal (§13), `clk_ignore_unused`/`pd_ignore_unused` built in (§12). The vendor's
  per-link-event speed rewrite and SYSCFG0 bit-8 toggle only matter for its gen1 (1G SerDes) mode, unused here.
- **PCIe**: efuse impedance trims skipped (no devinfo driver); PHY keeps boot defaults. The SDK host's
  VCOREFS/mtcmos SMC quirks are compiled in and match the stock ATF IDs (0x522 grafted).
- **eMMC (mmc0)**: resolved above — host data matches MT6890's clock engine
  (12-bit CKDIV/CKMOD_EXTRA via `clk_div_bits=12`); only the vendor DLL tuning remains.
- **Clocks**: apmixed PLL power/isolation sequence not ported (see edit 5).
- The stock DT has `power-domains` on mmc/pcie/gps (vendor `scpsys`); only the four SGMII domains are ported
  (mainline `mtk-pm-domains`); the rest are omitted (on at boot) and never touched.
- **Modem PMIC**: `vmd1_pmic_setting_on/off` are no-op stubs pending an MT6330 PMIC stack port.
- `earlycon=uart8250,mmio32,0x11002000` is a guess at the register width; if it garbles,
  drop it and rely on the real driver.

## Next (requires your approval; nothing has been written to the router)

1. `make-boot.py --raw` → a signed boot image (see Pipeline).
2. Slot trial, slot B stays the fallback (`../upgrade/slotA-trial-mac.sh`, with `SSH_AUTH` set now that the router has
   a password): `kernel` (BOOT=`../out/boot-612-netboot-PRIVATE.img`, the network-first profile: `PROFILE=netboot
   scripts/build.sh`; writes boot_a only), `TRIES=1 trial`. The bring-up system runs from RAM,
   never mounts the eMMC, serves DHCP (192.168.1.200-219, no gateway) and a read-only status page on
   http://192.168.1.1/ on the switch's LAN ports (use one of those, not the 2.5G port), and restarts itself
   after 10 minutes (or 10 s after a panic); the preloader then starts slot B again. If nothing comes back after
   20 minutes, power-cycle (up to 3 times, 3 minutes apart).
3. `pstore`: copies the 6.12 kernel log from LK's ramoops region (it survives the warm restart), then `back` and
   `kernel-restore` (boot_a = boot_b again).
4. Go/no-go: console log present, clocks/pinctrl/eMMC probed (partition table read), Ethernet probed and linked,
   switch ports up, eCCCI/PCIe probe messages. A serial console (921600) is still the way to see a hang before the
   console driver starts.

### Optional read-only MT6330 clock

Set `MT6330_RTC=1` alongside `PROFILE=openwrt` for the kernel build to
register the calendar on the existing Meteor2 SPMI PMIC device. The
default build is unchanged. Check `cat /sys/class/rtc/rtc0/time` and
`hwclock -r -u -f /dev/rtc0`. The driver derives the weekday from the
date because the hardware weekday was inconsistent on a hw_ver=01 board.

No alarm, PMIC writes or kernel time synchronization are enabled.
OpenWrt's sysfixtime can still load the clock at startup and attempt a
write at shutdown. The driver cannot save time. Clock retention without
external power has not been established.
