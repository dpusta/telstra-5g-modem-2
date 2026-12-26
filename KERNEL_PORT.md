> Historical port notes. For OpenWrt 25.12.7 and Linux 6.12.122 follow the [current build instructions](README.md#building-from-source).

# Porting the whole stack to kernel 6.12 — scope assessment (December 2026)

> Current summary: [kernel-port/STATUS.md](kernel-port/STATUS.md) (what works, open items, how to build and flash).

This examines the idea from `kernel.md` §4 ("kernel 6.12, not planned") properly: what a real port would
touch, component by component, and what source exists for each. Nothing here was written to the router;
the router still runs the current, working system.

Two checks were run against real source trees, not guesses:

* **mainline 6.12.118** (downloaded, checked directly) — what already exists for MediaTek;
* **the FG360 SDK** (`whirlpool/fg360-sdk-decrypted.tar.gz`, 4.4 GB) — what exists for *this* SoC.

## The two facts that decide everything

**1. Mainline 6.12 has nothing for this SoC.** Checked directly: zero hits for `mt6890`/`mt6880`/`t750`
in `drivers/`, `arch/arm64`, or the DT bindings. The clock drivers stop at mt27xx/mt67xx/mt76xx/mt8xxx,
pinctrl the same. `mtk_eth_soc` knows mt2701/mt762x/mt798x — not MT6890. There is no CCCI/eCCCI
anywhere in mainline. So nothing can be enabled by config; everything platform-specific must be ported.

**2. The SDK has the full kernel source, including this SoC's glue.** `mtk/ext_kernel-4.19/` is a complete
Linux 4.19 tree (Makefile, arch/, ~93k files) with the vendor driver set, and it contains exactly the
MT6890 pieces mainline lacks:

| SDK file | What it is |
|---|---|
| `drivers/clk/mediatek/clk-mt6890.c`, `clk-mt6880.c` | MT6890 clock drivers |
| `drivers/pinctrl/mediatek/pinctrl-mt6880.c` + `dws/mt6890/evb6890v1_64_cpe_6000.dws` | pin controller + this board's pinmux table |
| `drivers/net/ethernet/mediatek/mtk_eth_soc.c`, `mtk_edma.c`, `mtk_sgmii.c` | the GMAC driver — the stock DTB's `compatible = "mediatek,mt6890-eth"` is its binding |
| `drivers/misc/mediatek/eccci/mt6890/` (`ccci_platform.c`, `md_sys1_platform.c`, reg bases) | the eCCCI modem-interface platform layer **for MT6890**, plus 240+ files of common eCCCI code |
| `drivers/misc/mediatek/pmic/` (81 files), `iommu/mtk_iommu_v2.c`, `mmc/host/mediatek/msdc*`, `phy/mediatek/phy-mtk-pcie.c` | PMIC, IOMMU, SD/eMMC host, PCIe PHY |
| `mt_wifi` (~900 files), `hw_nat`, `mtk_warp`, `conninfra`, `wifi_md_coex`, `slic` | the vendor network drivers we run as .ko today |

The stock DTB also confirms: PCIe hosts (`mediatek,mt6880-pcie` + `-phy`), ethsys
(`mediatek,leopard-ethsys`), and the MT7531 switch (`gsw@0`, `mediatek,mt753x`, MDIO address 0x1f, reset on GPIO66,
CPU port 6 at 2.5G). *Correction (second review, 2026-12-02):* an earlier version of this file said the switch is "not
a kernel driver at all"; it is: the 4.19 kernel has `CONFIG_MT753X_GSW=y` (`drivers/net/phy/mtk/mt753x`), and the
saved 4.19 logs show `mt753x gsw@0` running. The userspace `switch` tool only talks to that driver. On 6.12 the
mainline DSA `mt7530` driver (which supports the MT7531) takes its place.

**What "port to 6.12" really means, therefore, is not binary reverse-engineering.** There are no kernel
binaries without source — the running kernel itself matches this source family. It means: take the SDK's
MT6890 platform layer and drivers and backport them onto 6.12's changed APIs, plus write a correct MT6890
device tree. It is a large but fully open job.

## Component-by-component

| # | Component | Path to 6.12 | Effort | Risk |
|---|---|---|---|---|
| 1 | Boot chain (preloader, LK, ATF) | No change to them, but the boot image must suit LK (measured from LK's own log, see "What LK does with a boot image" below): gzip kernel, ≤ 40 MiB `image_size`, dt_table-wrapped tree with `/reserved-memory` | done (`kernel/make-boot.py --raw`) | low |
| 2 | Device tree | Write `mt6890-meteor2.dts` from the stock tree (decompiled from the router's own boot image) | days | medium — must get every node right |
| 3 | Clocks | Backport `clk-mt6890.c`/`clk-mt6880.c` to 6.12's clk API | days | medium |
| 4 | Pinctrl | Backport `pinctrl-mt6880.c` + regenerate from the `.dws` board file | days | medium |
| 5 | UART, eMMC, IOMMU, PCIe host | Vendor msdc/phy code vs mainline `8250_mtk`, `mtk-sd`, `pcie-mediatek-gen3`, `mtk_iommu` — add MT6890 SoC data | days–1 wk | medium; QEMU can't test real HW, but a working console+MMC is the first bring-up milestone |
| 6 | Ethernet (GMAC + SGMII + ethsys) | No mainline binding for `mt6890-eth`; backport the vendor `mtk_eth_soc`/`mtk_edma`/ethsys or graft MT6890 data onto mainline's newer version | 1–2 wks | high — this is the hard blocker for a usable router |
| 7 | MT7531 switch | mainline DSA `mt7530` (supports MT7531) replaces the vendor `mt753x` GSW driver; DT node + options | done (code) | medium |
| 8 | Wi-Fi MT7915 (PCIe) | Mainline `mt76`/`mt7915` exists in 6.12 and uses the same firmware blobs — this part is genuinely easy | days once 3–5 work | low–medium (vendor features warp/hw_nat/wifi_md_coex would be dropped) |
| 9 | **eCCCI modem interface + ccmni** | The whole `eccci/` tree (4.19-era) + `mt6890/` platform glue + DPMAIF/vlynq must compile against 6.12 APIs. No mainline equivalent exists at all | **weeks** | **highest** — this is where the port stands or falls |
| 10 | Modem userspace (ccci_fsd, ccci_mdinit, mipc, atcid…) | Already ported to current userspace and validated | done | low |
| 11 | hw_nat, mtk_warp, slic, thermal | Optional accelerators; drop or backport later | weeks | can be left out; things just get slower |

Truly closed, in every future, unchanged by any of this: preloader, LK, SPM/SSPM/MCUPM/DPM firmware,
modem firmware (`md1img`/`md1dsp`/MCF), Wi-Fi firmware blobs, medhw microcode. That list is correct as
written in `kernel.md` and is not what blocks 6.12.

## Honest verdict

* Everything needed **exists as source**. The 6.12 port is limited by **porting effort and risk**, not by
  closed code. `kernel.md` §4's reasoning still holds; only its size is now measured.
* The single make-or-break item is **eCCCI on 6.12** (row 9). Ethernet (row 6) is the second blocker:
  without both, the device boots but has no WAN and no 5G — a brick of a different kind, though a safe one.
* Precedent for row 9 exists: newer MediaTek modem SDKs (MT6893/T820 family) moved eCCCI to 5.4+ kernels,
  so the driver can live on newer APIs — but nobody has published that MT6890 adaptation; we would write it.

## Recommended path (staged, reversible, no router writes until the end)

Keep the running system and the `kernel.md` plan (§1–3, 4.19.325) as the **product**. Treat 6.12 as a
**lab track**, staged so every stage has a go/no-go:

1. **QEMU bring-up** (already partly done): 6.12 boots on the lab machine with an initramfs. Done.
2. **Real-board text mode**: port items 2–5 (DT + clocks + pinctrl + UART/eMMC), boot it on the board from
   the inactive slot. Success = serial console, MMC, rootfs on 6.12. Failure = boot back, zero loss.
   **Status 2026-12-02: the code part is done** — MT6890 clock driver, MT6880 paris pinctrl and our
   board DTS from the stock DTB now build a complete 6.12.118 `Image` + `mt6890-meteor2.dtb` with zero
   errors (pipeline and notes: `kernel-port/`). The board part is pending: boot-image packing, a serial
   console, and your approval for the inactive-slot write.
3. **Ethernet**: port item 6. Success = LAN/WAN ports work on 6.12. This is the honest go/no-go for the
   port continuing.
   **Status 2026-12-02: code done** — mainline `mtk_eth_soc` carries an MT6890 data entry, the LynxI SGMII
   PCS on both paths, and the MT6890 SGMII analog companion init; the board's two MACs + MDIO PHYs are in
   the DT. Compiles and links built-in. (Details of the gmac3/gmac4 question: see "The second Ethernet
   question, settled" below.)
4. **Modem**: backport eCCCI (item 9) with the already-ported userspace stack. This is the research
   project; expect weeks of iteration, testable only on the board.
   **Status 2026-12-02: code done** — the full vendor eCCCI/CCMNI subsystem (46 files) compiles against
   6.12 and links into the Image with the vendor's own config shape (CCIF+CCMNI, platform mt6890). The
   4.19→6.12 API drift was absorbed by one force-included compat header plus mechanical edits
   (catalog: `kernel-port/README.md`).
5. **Wi-Fi** last (item 8) — easy once the rest works.
   **Status 2026-12-02: host side done** — the SDK's MT6890-era PCIe host + PHY drivers are overlaid and
   compile; DT has all three hosts, all three PHYs, PERST pin groups. MT7915 itself needs no port
   (mainline `mt7915e` in 6.12, same firmware blobs).

Each stage goes through the same slot-trial rules as everything else in this project: inactive slot first,
fallback proven, nothing else touched.

## Port run findings (December 2026) — what the backport actually needed

The whole pass finished without any hardware write: `Linux 6.12.118` now builds a complete bootable pair
(`Image` + `mt6890-meteor2.dtb`) with clocks, pinctrl, UART, eMMC, Ethernet, the complete eCCCI modem
interface and the PCIe host+PHY stack all **built-in** (=y), so the lab Image needs no modules tree.

Strategy that worked, component by component:

* **Graft onto mainline** where a newer equivalent exists and the IP is the same generation:
  `mtk_eth_soc` (added `mt6890_data`), `mtk-sd` (match line + MT8183 host data — verified against
  `msdc_reg.h`), `pinctrl-mt6880` (SDK file against the same paris framework mainline uses).
* **Overlay the SDK file wholesale** where mainline's version is a different IP generation: the PCIe host
  (`pcie-mediatek-gen3` mainline = mt8192/en7581; SDK = the MT6890 line with `mt6890` pre-init, VCOREFS
  SMC calls, mtcmos quirk) and the PCIe PHY. eCCCI has no mainline equivalent at all, so the vendor tree
  is carried intact with its own Kconfig/Makefiles.
* **One compat header, not scattered patches**: eCCCI is force-included via
  `-include linux/mtk_ccci_compat.h` (`subdir-ccflags-y`) which shims the removed APIs; everything else is
  mechanical regex edits in one idempotent script (`kernel-port/scripts/apply.py`), re-applied on every
  build against a pristine 6.12 tree.

API drift actually hit, 4.19 → 6.12 (full table in `kernel-port/README.md`): `proc_ops` for /proc,
`class_create` 1-arg, `kobj_type.default_groups`, syscore `.suspend` must return `int` while `.resume` is
`void`, `register_syscore_ops` gone, `ndo_tx_timeout(dev, txqueue)`, `netif_napi_add` 4-arg,
`timespec64`/`time64_to_tm`, `compat_timeval` deleted, `PHY_MODE_PCIE_RC` moved to the set_mode *submode*
argument, `pci_parse_request_of_pci_ranges` now automatic inside `devm_pci_alloc_host_bridge`, provider
xlate takes `const`, platform `remove()` returns void, and `-Wincompatible-pointer-types` is now a build
error (which usefully surfaced every signature we missed). Kconfig trap worth remembering:
`scripts/config --disable X` does not stick when the symbol has `default y` — the Kconfig default must be
patched (done for `MTK_ECCCI_CLDMA`).

Deliberate approximations, all flagged in the sources:

| Item | What we do instead | Why it's safe for bring-up |
|---|---|---|
| APMIXEDSYS PLL iso/power-on sequence | mainline `clk-pll` (reset-bar only) | all PLLs are `PLL_AO`, locked at boot; don't `clk_set_rate` them yet |
| eMMC DLL tuning (`msdc_tune.c`) | Initial HS52 limit lifted in 25.12.7 | See [eMMC timing](#emmc-timing) for Linux tuning and validation |
| MT6330 PMIC stack (`vmd1_pmic_setting_on/off`) | the vendor's own `__weak` no-op stubs (`eccci/mt6890/ccci_pmic_glue.c`) | the modem rail is already powered by LK/SCP at boot |
| efuse/devinfo driver (PCIe PHY impedance trim) | PHY init warns and keeps boot defaults | impedance trims are signal-quality tuning, not enablement |
| genpd/power-domains | omitted from DT everywhere | bootloader leaves the subsys powered; add the SPM stack if runtime power-off is ever needed |
| the stock DT's "gmac3/gmac4" nodes | not reproduced — they are not extra MACs (see “The second Ethernet question, settled” below); the RTL8221B/RTL8211FS they reference are alternative PHYs for the two real MAC engines and are usable by repointing a `phy-handle` | MT6890 has exactly two MAC engines; the vendor driver's own `MTK_MAC_COUNT` is 2 and it never registers those nodes either |

## The second Ethernet question, settled (same day, after the gmac3/gmac4 challenge)

The original claim — "gmac3/gmac4 can't bind, second MAC class" — was wrong, and chasing it found a real
bug plus a genuine gap, both now fixed:

* **What the stock setup actually is:** MT6890 has **exactly two MAC engines** (the vendor driver's own
  `MTK_MAC_COUNT = 2`; its header even hardcodes a board table with `mac_number 0/1`). The stock DT's
  `mac@3`/`mac@4` nodes reuse `reg` 0/1 — the vendor driver *also* rejects them (duplicate ids); they are
  dead config describing **alternative PHYs on the same two MACs**: a board table in the vendor driver
  names them — `aqr112c→mac0`, `rtl8221b→mac0`, `mt7531AE→mac1(gen0)`, `rtl8211fs→mac1(gen1)`, selected
  at runtime by MDIO scan. So there were never four ports; there are two MACs and four candidate PHYs.
* **Real bug found:** the grafted `mt6890_data` lacked the `MTK_SGMII` capability — mainline never
  created the SGMII PCS, so `sgmii_pcs[]` stayed NULL and no link could ever come up. Fixed: caps now use
  mainline's `MTK_GMAC1_SGMII|MTK_GMAC2_SGMII`, which brings up the LynxI PCS on the `sgmiisys0/1`
  syscons (same digital SGMSYS register IP the vendor driver pokes — link timer, AN, power-up, speed
  selection via `ana_rgc3`; pcs-lynxi also supports 2500BASE-X).
* **Genuine gap now ported:** every MT6890 SGMII path has a companion *analog* block
  (`mediatek,sgmiisys_phy`, the `sgmiiphy@11ED0000/11EE0000` syscons in the stock DT) that needs one of
  two long vendor register sequences — "gen1" for 1G PHYs, "gen2" for 2.5G PHYs — run at probe time.
  mainline knows nothing about it. Added `drivers/net/ethernet/mediatek/mtk_sgmii_mt6890.c` (the gen1/gen2
  sequences verbatim from the SDK's `mtk_sgmii.c`, minus the SGMSYS writes pcs-lynxi already does), wired
  via `mtk_sgmii_init` parsing + a probe hook in `apply.py` section 7b, selected by the vendor DT property
  `mediatek,physpeed` on each `sgmiisys` node (stock uses "2500" for both → gen2, matching stock).
* **DT now matches the real topology:** sgmiisys syscons with `mediatek,physpeed`, the two analog
  companion syscons, and the MDIO PHYs with exact ID compatibles (`ethernet-phy-id001c.c849` RTL8221B,
  `id001c.c916` RTL8211FS, `id03a1.b792` AQR112C) so mainline's `realtek`/`aquantia` drivers bind with
  their SGMII/2.5G quirks. Default wiring stays stock-primary (mac0→AQR112C, mac1→MT7531 fixed-link);
  trying the direct 2.5G/GE ports is now a one-line `phy-handle` change plus `physpeed "1000"` for the
  RTL8211FS (which selects the gen1 analog sequence).
* **What stays open for board test:** the vendor *forces* SGMII mode off for 2.5G (`SGMII_MODE
  0x31120009`, AN disabled) and rewrites speed bits per link event, and toggles `ETHSYS_SYSCFG0` bit 8
  around setup on the gen1 path — our port uses mainline's normal in-band-AN/phylink flow instead. If the
  RTL8221B refuses to train 2.5G that way, those two vendor behaviors are the fallback plan, now
  fully mapped. `scripts/try-eth.sh` iterates this subtree.

Not ported (not needed for the staged goals): IOMMU/M4U, USB xHCI, display/GPU, audio, sensors, thermal,
hw_nat/warp/slic (Stage-6 optional), the full PMIC/regulators, C2K modem support is ON to match the vendor
config but the DPMAIF HIF is dead code on this board (CCIF is the transport; CLDMA forced off).

## Output files of the port work

Build pipeline (all reproducible from a pristine 6.12.118 tree — the Docker pattern is in `kernel-port/README.md`):

* `kernel-port/scripts/apply.py` — idempotent patcher: driver registration + every API-drift edit
  (sections 1–10; §7b = SGMII analog wiring, §8 = eCCCI, §9 = PCIe, §10 = AQR112C PHY entry)
* `kernel-port/config/meteor2.config` — every kernel option we depend on; `scripts/config.sh` merges it over
  defconfig with all other arm64 platforms off and checks each line in the final `.config`
* `kernel-port/initramfs/init` — the read-only bring-up system built into the Image
* `kernel-port/scripts/build.sh` (full build), `prepare.sh` (pristine tree + overlay + apply + config),
  `pristine.sh` (fetches and checks the official tarball), `try-misc.sh`/`try-pcie.sh`/`try-eth.sh` (fast
  per-subtree compiles on the same tree and config)
* `kernel-port/backport/` — the overlay: `clk-mt6890.c`, `pinctrl-mt6880.*`,
  dt-binding headers, `mt6890-meteor2.dts`, `drivers/misc/mediatek/{eccci,ccmni,ccci_util,include,pmic}`
  (vendor eCCCI intact + our Kconfig/Makefile trims + `ccci_pmic_glue.c` + `mtk_ccci_compat.h`),
  `drivers/pci/controller/pcie-mediatek-gen3.c`, `drivers/phy/mediatek/phy-mtk-pcie.c`,
  `drivers/net/ethernet/mediatek/mtk_sgmii_mt6890.c` (SGMII analog init after the PCS, MT6890 interrupt grouping and
  PSE thresholds), `drivers/pmdomain/mediatek/mt6890-pm-domains.h` (SGMII power domains),
  `include/dt-bindings/power/mt6890-power.h`
* `kernel-port/sdk-src/` — the exact SDK sources the overlay came from (extraction commands in README)

Artifacts (built 2026-12-02 after the sixth Ethernet pass, current; private, not in git):

* `kernel-port/out/Image` — sha256 `de5f0fd5…`, `image_size` 22.8 MiB (was 38.3 MiB with full defconfig), all
  drivers and the bring-up initramfs built in
* `kernel-port/out/mt6890-meteor2.dtb` — sha256 `a8114db2…`
* `kernel-port/out/config`, `kernel-port/out/SHA256SUMS`
* `out/boot-612-netboot-PRIVATE.img` — the signed **test** image (netboot profile: no modem stack, PCIe or eMMC host),
  sha256 `b17b228d…` (Image `87efd5e4…`); `out/boot-612-PRIVATE.img` — the full build, sha256 `54774e70…`; neither
  written anywhere
* `kernel-port/out/netboot/` — the netboot `Image`, dtb, config, SHA256SUMS

Docs:

* `kernel-port/README.md` — pipeline, complete edit list, eCCCI API-drift table, approximations
* `KERNEL_PORT.md` (this file) — scope assessment + these findings
* unchanged and still true: `kernel.md` §1–3 (the product track; image 8 with Fibocom's kernel is what runs)

Next hardware step (needs your approval; see "Second review" below for the exact procedure): pack `out/Image` +
`mt6890-meteor2.dtb` with `kernel/make-boot.py --raw` into **boot_a** only, start it once with the slot trial
(`TRIES=1`), let the bring-up initramfs restart itself, and read its log from slot B (`pstore` step). A serial console
(921600) helps but is no longer required for a first look.

## Second review (2026-12-02): checked against LK's real behaviour; what was fixed

LK's own log (kept in the expdb partition, saved in the dumps next to this repository) and its strings show what it
does with a boot image: it decompresses the gzip kernel into a fixed allocation at `0x40080000` of `0x2800000` bytes
(`mb_kernel`), which ends exactly where its `pstore` reservation starts (`0x42880000`; ATF follows at `0x42c00000`);
it copies the tree to `0x42f00000` (the header's tags address), grows it to 512 KiB, and appends its own reserved
regions (ATF, SSPM, MCUPM, modem `md1rom`/`md_smem`, pstore, ...) to `/reserved-memory`, failing with
"couldn't find /reserved-memory" if that node is absent; it puts `ramoops.mem_address=0x42880000 mem_size=0xe0000
console_size=0x40000 pmsg_size=0x10000` on the command line.

Found and fixed (code side; still nothing tested on hardware):

| Problem | Effect it would have had | Fix |
|---|---|---|
| No `/reserved-memory` node in the DT | LK cannot add the ATF/modem reservations: Linux would use that memory | node added with the stock fixed/dynamic children (same names; LK looks some up by path) |
| Full arm64 defconfig, `image_size` 38.3 MiB of 40 | no room for an initramfs; 1.8 MiB from LK's pstore/ATF reservations | `config/meteor2.config`: other platforms, ACPI, EFI, DRM, sound, USB, ... off → 22.8 MiB incl. initramfs |
| Fragment options not checked | `SERIAL_8250_MTK` (doesn't exist; the symbol is `SERIAL_8250_MT6577`) and IPv6=m capping bridge/DSA/Ethernet at =m went unnoticed | `config.sh` checks every line in the final `.config` |
| Ethernet node had 1 interrupt | mainline `mtk_eth_soc` probe fails: "no IRQ1 resource found" | SPI 393/394/402 = vendor irq[0..2] = mainline's legacy order |
| MT7531 assumed to need no kernel driver | no switch setup at all (4.19 runs `mt753x` GSW: reset via GPIO66, CPU port 6 at 2.5G) | DSA `mt7531` on MDIO 0x1f, reset GPIO66, port 6 ↔ gmac1 at `2500base-x` |
| gmac1 `sgmii` fixed-link 1000 | mismatch with the switch's 2.5G CPU port and the vendor's "2500" SerDes setting | `2500base-x`, fixed-link 2500 |
| AQR112C (`0x03a1b792`) has no mainline driver | generic C45 fallback, no proper link handling on mac0 | apply.py §10: AQR112C entry with the AQR112's operations; its firmware runs from the PHY's own SPI flash (the vendor `aqrd` keeps it programmed), so nothing is loaded |
| gmac0 `sgmii` | the vendor runs this SerDes at 2.5G, forced (`SGMII_MODE=0x31120009`) | `2500base-x` (LynxI without in-band AN; the AQR uses pause rate matching for lower speeds) |
| RTL8221B/RTL8211FS nodes with fixed IDs | alternative board variants; the Realtek driver would bind to whatever answers at 3/7 | `status = "disabled"` |
| No MDIO pin setup | relies on LK's pin defaults | `eth_mdio_pins` (GPIO61/62 function 1, as stock) |
| `ARPHRD_PUREIP` shim = `0xFFFFFFFF` | ccmni devices got type `0xFFFF` (ARPHRD_VOID); comparisons never matched | 520, the vendor value |
| `PSTORE_RAM=m`, no watchdog node | no log after a failed start without serial; a running watchdog would never be fed | `PSTORE_RAM=y` (+console/pmsg; LK passes the region); `mediatek,mt6589-wdt` node, `MEDIATEK_WATCHDOG=y` |
| No root, no initramfs | panic at "VFS: Unable to mount root" with nothing to see | read-only bring-up initramfs (`initramfs/init`, busybox): logs to the kernel log, status page on 192.168.1.1, restarts itself after 10 min; `rdinit=/init panic=10` |
| `make-boot.py` took only Fibocom boot images; bare FDT | no way to pack this kernel; LK expects the dt_table container | `--raw` mode: gzip Image, window check, dt_table built like the router's (self-test: reproduces the router's byte for byte), required-node check |
| `build.sh` needed a `/src` mount that no longer existed; `seed.sh` missing | builds not reproducible from scratch | `pristine.sh`: official tarball, sha256 pinned (`08308460…`) |
| SDK sources and builds not ignored by git | one `git add -A` from committing SDK code | `.gitignore`: `kernel-port/{sdk-src,backport,out}/` |

Inherited vendor bugs, left as they are (unused here): Fibocom's `power_on_pcie()`/`power_off_pcie()` in the PCIe host
driver copy only `sizeof(pointer)` bytes of the port; nothing in this build calls them.

Still open, only the board can answer: whether LK accepts a 6.x kernel as is; which switch port is which socket; the
PLL/eMMC-tuning approximations listed above; eCCCI behaviour with the PMIC stubs. (The SGMII power domains and the
SerDes setup: see the third review.)

## Third review (2026-12-02): Ethernet, line by line against the vendor driver

Goal: at least one network path that works with high confidence on the first boot. The path chosen is the MT7531
switch (LAN ports → MT7531 port 6 → 2.5G SerDes → gmac1): both ends of that link are now mainline drivers in a
topology mainline already runs (MT7622-class GMAC + MT7531 over 2500base-x). Wi-Fi was not chosen: it needs the
vendor PCIe port (untested), mt7915e with firmware and hostapd, many more unknowns. Every Ethernet register write of
the vendor 4.19 driver (`mtk_eth_soc.c`, `mtk_eth_path.c`, `mtk_sgmii.c`, `mtk_sgmii_pwr.c`, `mtk-scpsys.c`) was
compared with what mainline 6.12 does for `mt6890_data`. Found and fixed:

| Problem | Effect it would have had | Fix |
|---|---|---|
| No SGMII power domains (vendor: four `sgmii-bring-up` nodes, scpsys domains 13-16) | the SGMII blocks stay powered off; the first access at probe hangs the bus (hard hang, watchdog reset) | mainline `mtk-pm-domains` + `mt6890-pm-domains.h` (the vendor table: ctl 0x358/0x35c/0x360/0x364, status bits 8/10/17/18 in 0x16c/0x170, PHY parent of TOP), DT power controller, eth node `power-domains` so it probes after it; ALWAYS_ON. Only these four domains are described, nothing else is touched |
| `mt6890_data` without `MTK_QDMA` | mainline takes its MT7628-only PDMA transmit path: wrong descriptor port field, nothing sent | `MTK_QDMA` (vendor: QDMA TX on irq[1], PDMA RX on irq[2], as MT7622) |
| No SYSCFG0 mux cap | nothing sets ETHSYS_SYSCFG0 bits 9/8: GMACs never connected to their SerDes | `MTK_MUX_GMAC12_TO_GEPHY_SGMII` (sets bit 9 for GMAC1, bit 8 for GMAC2; the vendor ends with exactly `0x3 << 8`) |
| PDMA interrupt grouping (mainline puts RX-done in group 2, 0xa54) | on this SoC group 2 is SPI 404 (the vendor's RSS ring 2), nobody listens: no RX interrupt, nothing received | vendor grouping for MT6890: 0xa50/0xa54/0xa2c = 0, QDMA group 1 = TX done, FE_INT_GRP = 0x01000000 |
| SerDes analog init at probe | ran before the PCS was configured and its PHYA powered (vendor order is the reverse) | moved to `mtk_mac_finish()`: after the PCS config, before SYSCFG0 connects the GMAC; includes the vendor's SGMSYS `0x24 = 0x1000fa`; gen2 for 2500base-x, gen1 otherwise (the sequences were re-diffed against the vendor: identical) |
| Mainline resets FE + bit 23 (`RSTCTRL_ETH`) at init | the vendor deliberately resets only the PPE on this SoC (FE reset commented out); bit 23 is unknown here | MT6890: PPE reset only |
| Mainline reprograms the MDC divider (PPSC) with MT7622 assumptions | the vendor never writes PPSC; a wrong MDC rate breaks MDIO (switch + PHY) | MT6890: PPSC left at its hardware default |
| PSE/GDM/CDM thresholds | vendor writes them on this SoC; mainline only for NETSYS v2+ | same values written for MT6890 (same offsets as mainline's v2 macros) |
| LynxI PCS ID check | if MT6890's SGMSYS does not report "MTIP"/version 1 (never read), mainline silently creates no PCS: SerDes never set up | warn and use it as LynxI (the vendor drives it with the same register layout) |
| Clocks/domains with no consumer | `clk_disable_unused` would gate the bus/modem clocks the vendor keeps on (`clk-bring-up`: infra 133M/66M bus clocks...), possibly hanging the bus | `clk_ignore_unused`/`pd_ignore_unused` built in (apply.py §12) and in bootargs (LK keeps the DT bootargs and appends its own: seen in its log) |
| `panic=10` only on the command line | | also `CONFIG_PANIC_TIMEOUT=10` |
| Bring-up init bridged the DSA conduit (eth1) | the bridge would take the tagged frames before DSA: LAN ports dead | conduit kept out of `br-lan` |
| No DHCP in the bring-up system | a laptop may not get an address on 192.168.1.x | `udhcpd` 192.168.1.200-219, 2-min leases, no gateway/DNS |
| Vendor `clk-bring-up` node (9 infra clocks: 133M/66M MCLK, peri bus, CLDMA, DPMAIF, debugsys, AES) | `clk_ignore_unused` keeps clocks on but does not switch on any the bootloader left off | same node + a 30-line driver that enables its clocks (`drivers/clk/mediatek/clk-bringup-mt6890.c`); IDs identical to the stock node |
| Failure would leave little to go on | | init logs genpd state, SPM status, SYSCFG0, MAC MCR/MSR, PPSC and the SGMSYS registers (read only when their domain reports on) to the kernel log → pstore |

Checked and found consistent (no change): register map (vendor offsets = mainline `mtk_reg_map`), descriptor format
(v1), IRQ order, MAC MCR for 2.5G (MAC at "1000" over a 3.125G SerDes, as the vendor's `0x0104e33b`), `ana_rgc3`
0x128, clock IDs (stock `0xca..0xd8` = `CLK_TOP_NETSYS_SEL..SGMII_SBUS_SEL`), MT7531 reset polarity (mainline drives
the line low then high; the vendor drives GPIO66 high = running), MT7531 PHY addresses 0-4 (switch at 0x1f), pin
mux (GPIO61/62 function 1; GPIO66 is put in GPIO mode by the pinctrl driver on request), core voltage (the vendor
raises Vcore through DVFSRC for 2.5G; without the `mtk-dvfsrc-start` SMC call DVFSRC stays at the bootloader's
level, so nothing lowers it).

Second pass, also checked and consistent: `mt6890_data` now equals mainline's `mt7629_data` field for field apart from
the MT7629-only GE-PHY muxes (the stock ethsys is "leopard-ethsys", i.e. MT7629-derived); the stock interrupt parent
is the GIC itself (no sysirq inversion, level-high is right); the ported pin controller is the vendor's file unchanged
(mode table, pin header, the nine register bases and names); the vendor's switch driver (mt753x) uses SMI address
0x1f, drives GPIO66 low then high, and forces port 6 to 2.5G with AN off, exactly what mainline does on both ends with
the same LynxI code; mainline's probe path for `mt6890_data` has no step that needs anything the DT lacks; with
eth0 (no DSA) and eth1 (DSA) both open, mainline turns hardware switch-tag offload off and tags in software, a mode
it supports on MT7622/MT7629.

Third pass (boot path, because a kernel that stops early never reaches Ethernet):

| Problem | Effect it would have had | Fix |
|---|---|---|
| PLL enable bit: mainline sets and tests `BIT(pll_en_bit)` (default bit 0) of CON0 and the vendor `en_mask` on top; MT6890's enable is bit 9 (`en_mask 0x0200`, all 15 PLLs) and the vendor kernel never touches bit 0 | an unknown bit written into every PLL it prepares — the always-on ones (mainpll = bus, armpll, ccipll, mpll) right at clock registration | `pll_en_bit = 9`, `en_mask = 0`: mainline now writes exactly the vendor's bit. The rest of the PLL path matches the vendor (power bit 0 / isolation bit 1 of CON4; reset-bar is in CON0 for the three PLLs that have one) |
| Modem stack, PCIe and eMMC host probe in the first boot | eCCCI init calls run without any DT node (they parse LK's modem data and map shared memory, written for the stock tree); PCIe sits in PEXTP power domains this port does not switch on (first access hangs the chip); the eMMC host uses MT8183 data | `PROFILE=netboot` (`config/netboot.config`): same kernel without eCCCI/CCMNI, PCIe host/PHY and the eMMC host. The test image is built from it (`out/boot-612-netboot-PRIVATE.img`); the full build is unchanged |
| ETHSYS 0x408 (`DMA_AG_MAP`) | mainline writes it (coherency on MT7622/MT7986); the vendor never does on MT6890, meaning unknown | skipped on MT6890 |
| Switch ports can appear after `/init` starts (DSA waits for its conduit) | lan ports missing from the bridge | init waits up to 30 s for `lan0` and re-adds new ports every 30 s |

Fourth pass (the DMA engines, compared word by word with the vendor's transmit/receive code):

| Problem | Effect it would have had | Fix |
|---|---|---|
| MT6890's QDMA is the NETSYS **v2** QDMA at the v1 base (0x1800): the vendor uses an 8-word TX descriptor with length `<< 8` (16 bits), forward port `<< 8` and SWC bit 30 in txd4, TSO bit 31 / checksum `0x7 << 28` in txd5 — mainline's `mtk_tx_set_dma_desc_v2` layout; mainline v1 would write a 4-word descriptor with length `<< 16`, port `<< 25` | every transmitted frame with a wrong length/port: nothing sent | soc flag `qdma_v2` (apply.py §14): v2 TX descriptor, v2 TX sizes (`mtk_tx_dma_v2`, 0xffff, offset 8), v2 queue-scheduler bits (bits 31:30 are the scheduler select there, not "leaky bucket enable"), second rate register |
| Scheduler rate register | vendor has it at 0x1b98/0x1b9c (v2: QDMA base + 0x398); mainline v1 writes 0x1a14, unknown on this SoC | own register map `mt6890_reg_map` (= `mtk_reg_map` with `tx_sch_rate` 0x1b98) |
| QDMA_GLO_CFG | mainline v1 value puts RX_BT_32DWORDS into bits 11-12 (v2: leaky bucket / multi-count fields) and sets TX_WB_DDONE | the vendor's exact `0x95404535` |
| QDMA flow-control threshold | mainline `0x00174444` (MT7622 random early drop) | the vendor's `0x01014444` |
| QDMA queue page | vendor pages through 64 queues with QDMA_SEL and leaves it at 0 | QDMA_SEL = 0 written at init |
| Switch-tag handling in the FE (CDM special-tag parsing, GDM special-tag bit, RX VLAN untagging, TX checksum/TSO on tagged frames) | mainline relies on MT7622/MT7629 FE features the vendor never uses on MT6890 (it leaves `MTK_CDMQ_STAG_EN` off and `CDMP_EG_CTRL` = 0) | the FE runs as the vendor runs it, a plain pipe: all of those off, the MTK tag added/removed in software by `tag_mtk`, RX checksum still from hardware |

Unchanged and checked: the RX side is v1 on this SoC (4-word descriptor; length `<< 16`; source port in rxd4 bits 19+;
L4-valid bit 24) — mainline's v1 RX path reads exactly those fields; PDMA_GLO_CFG equals the vendor's; free-queue
setup (head/tail/count/`PAGE_SIZE << 16`) equals the vendor's; the queue-ID field (`0x3f << 16` in txd4) matches.

Audit of the netboot device tree: of its 46 compatibles, built-in drivers match only the intended ones (timer, GIC,
PSCI, the four clock providers, pin controller, UART, watchdog, clk-bring-up, SGMII power controller, Ethernet,
MT7531, PHYs); the rest (reserved memory, sgmiisys/ethsys syscons, PCIe, eMMC, efuse) bind nothing. The ported pin
controller and clock driver were diffed against the vendor files: identical tables, only mainline API changes (and
the PLL fix above). Core nodes equal the stock tree: 4 CPUs (MPIDR 0x000-0x300) via PSCI/SMC, GICv3 at
0x0c000000/0x0c040000, arch timer PPIs 13/14/11/10 at 13 MHz.

Fifth pass (interrupt plumbing, error recovery and the PSE, against the vendor's NAPI/open/init code):

| Problem | Effect it would have had | Fix |
|---|---|---|
| RX interrupt registers: the vendor masks, polls and acks RX ring 0 only through PDMA group 0's own pair, `INT_STATUS0` 0xa90 / `INT_MASK0` 0xa94, and never touches the MT7622-style 0xa20/0xa28 that mainline v1 uses (stock RX is PDMA ring 0 in group 0: no EDMA, no RSS in the stock build) | if 0xa28 does not open the group-0 line (SPI 402), RX never interrupts: nothing received | `mt6890_reg_map` takes the vendor's pair (apply.py §15) |
| DMA hang monitor: mainline polls WDMA/QDMA/ADMA state registers (meanings from other SoCs) every second and does a full FE reset after three trips; the vendor has no such path (its `pending_work` is not even initialised) | a false trip would reset Ethernet in a loop | not started on MT6890; the TX-timeout path stays |
| PSE reset/enable: the vendor follows every GDMA forwarding change with "Reset and enable PSE" (`MTK_RST_GL` bit 0 set, then 0); mainline 6.12 never writes it | if the PSE comes out of reset held, nothing is forwarded | `mtk_open` does the vendor's sequence at the vendor's point |

Checked and unchanged: MDIO/MDC pinmux (GPIO61/62 func 1; the vendor selects the same states by hand); the delay
interrupt layout (`0x8f0f8f0f` vs mainline's DIM values, same fields; RX/TX done = the delayed bits 30/28 in both);
QDMA interrupt registers 0x1a18/0x1a1c/0x1a20; PDMA_GLO_CFG; the unused QDMA RX ring (both allocate it); GDMA
forwarding to PDMA (no PPE offload on mt6890; vendor default also 0x0); MAC capabilities include 2500FD; the MCR equals
the vendor's `0x0104f33b` except bit 16 (part of mainline's IPG setting on every SoC, MT7622+MT7531 boards included).
The bring-up log now also records the PDMA/QDMA interrupt registers, `RST_GL` and `/proc/interrupts`.

Sixth pass (the switch side, against the vendor's own mt753x driver, and queue shaping):

| Problem | Effect it would have had | Fix |
|---|---|---|
| QDMA queue shaping: the vendor writes every queue's `QTX_SCH` as scheduler-select only (no min/max rate) and never writes the scheduler rate registers 0x1b98/0x1b9c; mainline sets a 10 Mbit/s minimum per queue, a per-link maximum at every link-up and MAX_WFQ, in rate units of other SoCs' QDMA clocks | with a different clock unit: throttled or starved transmit queues (each switch port has its own queue) | `QTX_SCH` = 0, no per-link rates, rate registers left at reset (apply.py §17) |
| MT7531 SerDes spread spectrum: the vendor clears SSC (ANA_CKBG 0x100 bit 21, ANA_DA_FORCE_MODE1 0x110 bit 30) on port 6 since the stock port has no `mediatek,ssc-on`; mainline never touches it | a spread-spectrum clock on the CPU link the SoC side was never run against | cleared after the switch reset (§16) |
| MT7531 init: the vendor enables the MDC input Schmitt trigger (0x7f04 bit 5) after the soft reset, sets "no AFIFO reset for extra short IPG" (DBG_CNT bit 31, all ports) and the collision pool (CPGC 0xb0); mainline does none | MDIO clock integrity on this board's traces; possible drops on the short-IPG 2.5G link | all three as the vendor (§18) |

Checked and unchanged: Vcore — the preloader leaves 750 mV and nothing lowers it before Linux, above the vendor's
650 mV for 2.5G SGMII; MDIO indirect-access encoding (0x10004) identical; the MT7531 core PLL is skipped on the
dual-SGMII AE variant by both drivers; the vendor's MT7531 port-6 force-mode steps equal mainline's LynxI sequence
(speed select, AN off, PHYA power-up); the kernel config has DSA, the MTK tag, MT7530 MDIO, LynxI, the GE PHY driver and the
bridge built in. Not ported: the vendor's analog tuning of the five copper PHYs (line-driver currents, 100M MLT3
waveform, GbE slave timing recovery); mainline does the functional part (downshift, DSP ready time, power saving, TX
pair delay, EEE off), as on mainline MT7531 boards. Possible effect: weaker margin on long or poor cables, so use a short
cable for the test.

Residual risks (cannot be settled offline): the SGMSYS ID value (now non-fatal); the SoC↔MT7531 link runs BASE-X
coding without AN on both ends (mainline on both sides, as on MT7622 boards) where the vendor used SGMII-forced
coding — equivalent on the wire without AN; the AQR112C path (secondary: its host-side mode comes from its own
flash). Use a LAN port of the switch for the test.

## First hardware trial (2026-12-02 23:26, slot A, TRIES=1, netboot image `b17b228d…`)

Result: **the 6.12 kernel hung very early; the automatic fallback worked.** The router left slot B at 23:26:42 and
answered again on slot B at 23:28:29 (107 s, about 40 s more than a plain restart). The slot record afterwards was
`A 00 00 00 00 / B 0f 02 01 01`: slot A's one try was used and the preloader switched to B. No 6.12 status page ever
appeared on the LAN.

Evidence: pstore after the fallback still held the 4.19 kernel's log, ending at the restart into slot A. 6.12 has
PSTORE_RAM built in and LK passes the ramoops region on the command line, so 6.12 never got as far as ramoops
(postcore initcalls). Slot B's LK restored a new crash record from expdb: `wdt_status 0x5, fiq_step 0x0,
exp_type 0x1`, which is a hardware watchdog timeout. Earlier LK logs (`ex.txt`) have no expdb record, and the timing
fits one watchdog period (~32 s). Most likely: LK started the kernel, it hung (no panic: a panic reboots by software
in 10 s), and the watchdog LK left running reset the board. It is not yet known whether the kernel produced any
output: earlycon goes to the UART only.

Afterwards: boot_a = boot_b again (Fibocom kernel, verified), original record `0e020101 / 0f020101` written back,
slot B healthy (52 drivers, internet). Logs: `out/slotA-results-20261202-232959/` (pstore, current preloader/LK log).

## Trials 2-4 (2026-12-02 23:40 to 2026-12-03 00:06): the kernel never starts

* Trial 2 (23:40, `meteor2-ramlog`, apply.py 19: console copied into the ramoops console zone from the first early
  param): no result possible. LK restores the expdb crash dump left by trial 1 into the pstore region on EVERY boot
  (shown by a plain B restart: identical snapshot, `kedump: mboot_params_should_restore`), so pstore can't carry
  anything until that dump is cleared.
* Trial 3 (23:53, STAGE_MARKERS=1, apply.py 20: watchdog countdown 22 s at kernel entry (MMU off), 12 s after the FDT,
  2 s + stop after the early params; LK's own is ~32 s): down to SSH 105 s at 1 s resolution, the same as trials 1-2.
  An entered kernel would have come back >= 10 s sooner, so the kernel most likely never ran its first instruction.
* Trial 4 (00:03, same kernel, header `text_offset` patched to 0x80000 like the stock 4.19 Image, gzip OS byte 3:
  `STOCK_TEXT_OFFSET=1 make-boot.py --raw`): 102 s. Not the cause.
* Router restored after each (boot_a = boot_b, original record, slot B healthy).

Remaining differences from the stock boot image that LK sees: compressed kernel 0x9a1632 bytes (stock 0x746fc8;
a fixed-size buffer in LK would overflow), uncompressed 0x159e008 (stock 0x16f0008), the device tree. Next: read
LK's boot_linux_fdt (lk_a from backup-2026-11-30, base 0x84000000 per the LK B trace) for buffer sizes and the jump,
or a serial console.

## Trials 5-15 (2026-12-03 00:15 to 07:17): 6.12 boots; NETSYS power; the switch comes up

* Kernel entry (trial 8): LK's `set_fdt` hooks fail before the jump unless the kernel tree carries the stock root
  nodes they patch (`/emicen@10219000`, `/emimpu@10226000`, `/emiisu`, `/mrdump_ext_rst`, plus `/dramc`, `/mddriver`,
  `/medmcu`, ...). Stubs without stock phandles are enough. Then `/soc` needed `compatible = "simple-bus"`.
* Log transport: `meteor2_ramlog=` copies printk into the ramoops console zone; LK saves that zone into expdb only after
  a **hardware** watchdog reset (crash record `wdt_status` 5), so the bring-up init ends by letting `/dev/watchdog`
  expire, and the bootargs use `panic=0` (a panic then hangs until the watchdog fires; with `panic=10` the software
  reset, `g_rgu_status` 2, loses the log).
* Trial 11: every driver bound, but every NETSYS register (0x15000000-0x1511ffff) read 0, the MT7531 MDIO probe timed
  out and TX queues timed out. NETSYS was unpowered.
* Trial 12: the vendor "eth" domain (SPM 0x33c, status bit 15) is the unused Synopsys GMAC (`snps_eth_*` clocks); it is
  off under the stock kernel too (0x33c = 0x111e). Powering it timed out (-110) and aborted the whole pm-domain probe.
* The real domain is **NETSYS: SPM `NETSYS_PWR_CON` 0x34c, PWR_STATUS bit 19** (vendor `clk-mt6890.c` `pwr_names[19]`,
  ATF `mt_spm_reg.h`). The vendor DT comments out `power-domains = <&scpsys MT6890_POWER_DOMAIN_NETSYS>` ("modify by
  CLK SW") and the 4.19 kernel never powers it; with the stock kernel it reads 0x0d (on). Added as id 21 in our binding
  header and `mt6890-pm-domains.h`: SRAM bit 8 / ack bit 12, infracfg_ao bus protection bits 4|17 (0xba4/0xba8/0xbb0,
  released without waiting for the ack, as the vendor table has clear-ack 0), NETSYS clock muxes, always on.
* Trial 14: oops in `scpsys_bus_protect_clear` (NULL regmap): mainline reads `mediatek,infracfg` from each domain node,
  not the controller node. Moved.
* Trial 15 (full7): NETSYS on (0x34c = 0x0d), MDIO works, **MT7531 probed, DSA tree up, lan0-lan4 created, lan2 (the
  Mac) Link Up 1 Gbps, forwarding**, no TX timeouts. The Mac got no DHCP lease. PDMA `INT_STATUS0` showed raw RX done
  (bit 16) but never the delayed RX interrupt (bit 30, the only one unmasked, as in the vendor driver); the RX IRQ
  fired 4 times early and then stopped. Trial 16 logs the RX ring, GDM/CDM config, MIB counters and `/proc/net/dev`
  over time, with a packet capture on the Mac.
* eth0 (AQR112C 2.5G PHY) still fails `could not attach PHY: -22` (phy-mode validation); secondary.

## Trials 16-30 (2026-12-03 07:19 to 09:00): the GMAC2 <-> MT7531 data path

State after trial 15: NETSYS on, MT7531 bound, DSA lan0-4, lan2 (the Mac) link up; no frame gets through.

Measured (sysfs + GDM2 MIB at 0x15102440, read before anything else clears it):
* RX: GDM2 receives frames from the switch; most are counted as **runts** (MIB +0x18 rx_short), CRC errors ~0; the
  larger ones pass (eth1 rx_packets), but DSA hands none to lan2. RX DMA/interrupts are fine (ring indices advance).
* TX: QDMA consumes every descriptor; GDM2 counts each frame as **TX skip** (+0x28), tx_packets (+0x38) stays 0;
  the Mac's capture shows nothing from the router. Untagged frames sent straight out of eth1 are skipped too.

Ruled out, each by an in-RAM experiment or a register diff against the running stock system (busybox devmem):
* SGMII mode (stock SGMII_MODE 0x31120009 forced SGMII vs mainline 2500base-x) and the line rate (1000base-x too)
* Vcore: DVFSRC is not running under 6.12, but SPM's DVFS level equals stock's (OPP0, 0.75 V); a 0.75 V request
  changed nothing
* NETSYS clock muxes and PLLs (identical to stock; only ARMPLL/CCIPLL differ: no cpufreq)
* GMAC2 MCR (stock value written), ETHSYS SYSCFG0 mux bits (0x300 written), FE/PSE words that differ from stock
* DSA special tag handling (mainline's CDM/GDM tag bits restored, apply.py 14 comment; no change)
* QDMA queue id (apply.py 21: queue 0 as the vendor), GMAC1 shut off, flow control off
Register dumps kept in the scratchpad: live-fe-full.txt, live-sgmii1-dump.txt, live-clk-dump.txt (stock).

Stock facts learned: the stock kernel's LAN netdev is "eth0" = DT mac@6 (reg 1 = GMAC2/GDM2, SGMII path 1,
fixed-link 1000, SerDes gen2 = HSGMII); its MT7531 driver is the vendor mt753x (not DSA, no tags), port 6 sgmii
2500 forced. Build note: sign only when build.sh succeeds (one trial ran a stale Image after a failed apply.py).

## Trials 31-37 (2026-12-03 09:01 to 09:45): the switch's view; everything readable now matches stock

* apply.py 22 adds /sys/kernel/debug/meteor2-mt7531 (MT7531 registers and port MIB over MDIO). The switch's own
  counters locate the fault: port 2 receives the Mac's frames cleanly; port 6 sends them to the CPU cleanly (sizes
  65-1024+, tagged); but what port 6 RECEIVES from GMAC2 is only fragments (RxFragErr, ~5 bytes each, one per TX
  attempt). So GMAC2 starts each transmission and aborts it after a few bytes (= GDM2 "TX skip"), and it truncates
  frames it receives (= GDM2 "runts"), although both PCS ends are up, in the same mode, with clean CRC.
* MT7531 port 6 PCS (regmap debugfs port6): 1000base-x, link up, AN off -- consistent with the MT6890 side.
* apply.py 23: NETSYS SRAM power. SPM NETSYS_S_SRAM_CON (0x378) has its own SRAM power-down bits 17:16 / acks 25:24
  (ATF mt_spm_reg.h); stock 0x00001012 (on), 6.12 had 0x03031012 (off). Now cleared at NETSYS power-on (verified
  0x1012) -- correct, but the symptoms did not change.
* Also ruled out: ETHSYS 0xa0/0xd0 and SYSCFG0 written to stock values; SGMSYS1 +0x50 (read-only status); PCS soft
  reset + PSE reset + GMAC2 off/on with the link up; GDM2 +0x20 (stock 0x00808080, 0 here) reads as a status word and
  ignores writes; the Fibocom kernel has no code that builds 0x00808080.
* Every FE (0x15100000-0x15101fff), GMAC, ETHSYS, SGMII path 1, NETSYS clock/PLL register now matches the stock
  system except status/counter words and that GDM2 +0x20 status. Remaining suspects: state outside the compared
  ranges (SGMII PHY 0x000-0x6fc/0xd00+, NETSYS 0x15102000+ beyond the MIB, other GMAC/GDM glue), or the bring-up
  order (stock: NETSYS already powered when its kernel starts).

## Files this assessment was built from

* mainline check: `linux-6.12.118` (official tarball, checksum verified)
* SDK inventory: `whirlpool/fg360-sdk-decrypted.tar.gz` → `release_sdk/mtk/ext_kernel-4.19/`
* hardware inventory: the stock DTB (decompiled from the router's boot image; command in `kernel-port/README.md`) and
  the 4.19 kernel's own configuration (`IKCONFIG`); both are private copies outside the repository
  (`../scratchpad/meteor2.dts`, `../scratchpad/vendor_kernel_config.txt` next to this repository)
* prior porting work: `MODEM_PORT.md`, `ECCCI_RE.md`, `exp-a/README.md`, `exp-b/` (lab DT groundwork)

## Trials 38-69 (2026-12-03 09:50 to 13:56): NETSYS clocks, then working Ethernet

**Result: Ethernet works under 6.12 (trial 69, boot-612-full60).** The Mac on lan2 got a DHCP lease (192.168.1.204) from the
6.12 system, answered pings, and fetched the bring-up page about 100 times. eth1 counted 2825 TX / 1657 RX frames, no errors.

What was wrong: the NETSYS clock muxes (netsys, medsys, netsys_med_mcu, netsys_wed_mcu, netsys_2x) ran from the 26 MHz crystal
instead of 356-800 MHz (topckgen frequency meter, IDs 38/39/48/49/50; checked against stock). That decimated RX (length errors)
and starved TX (every frame aborted). The topckgen mux and PLL registers were identical to stock and the muxes ignored software
reselection.

- In-kernel frequency-meter logs (trial 64): the muxes are already at 26 MHz when the kernel starts; our clock drivers don't cause it.
- The stuck muxes all select parent 4. On stock the SPM holds a copy (SPM 0x54 NETSYS_CLK_MUX_SEL = 0x924, 0x60 NETSYS_CKSEL_EN = 1).
  Writing those two registers by hand does nothing (trials 65-66).
- Full SPM diff (trial 67): the SPM firmware runs in both, but under 6.12 in ATF's boot mode (SPM_SW_FLAG_0 0x418: Vcore DVS/DFS
  disabled); stock 0x502. Stock DVFSRC is enabled (BASIC_CONTROL 0x4290054B, level 1, SW_REQ 0x20); 6.12 had it off.
- The vendor kernel starts Vcore DVFS: `mtk-dvfsrc` probe calls ATF SMC 0xC2000506 (VCOREFS_CONTROL) cmd 0 (INIT), then
  `dvfsrc_init_mt6880` (80 register writes; the stock DVFSRC block matches them), and `mtk-dvfsrc-start` calls cmd 1 at
  late_initcall_sync. Only then does the SPM firmware take over the NETSYS muxes.
- Trial 68: INIT + DVFSRC programme + START → muxes at 156/273/364 MHz (SPM mux_sel 0x492): RX clean, TX still aborted.
- Trial 69: plus DVFSRC_SW_REQ = 0x20 (Vcore level 2, as stock) → 242/546/437 MHz (mux_sel 0x6db): **TX and RX work.**

Current code is a test hack in `backport/drivers/clk/mediatek/clk-bringup-mt6890.c` (`m2_dvfs_*`, `m2_fmeter_log`).
Still to do: a proper DVFSRC driver/DT node instead; reach stock's level (stock mux_sel 0x924 = 356/800/760 MHz, DVFSRC level 1);
drop the diagnostic code from init; the eth0/AQR112C PHY (-22).

### Trials 70-71 (14:01-14:12): proper driver, stock clocks, gigabit throughput

- The DVFS start moved out of the clock bring-up test hack into `backport/drivers/soc/mediatek/mtk-dvfsrc-mt6890.c`
  (`obj-y`, apply.py) with a `dvfsrc@10012000` DT node (`compatible = "mediatek,mt6890-dvfsrc"`, `mediatek,vcore-level`).
  The in-kernel frequency-meter diagnostics were removed. Trial 70 (level 2): same working result as trial 69.
- DVFSRC diff against stock: the vendor Ethernet driver asks the dvfsrc-vcore regulator for 650 mV (= level 2). Stock
  ends up at the top level because of other requesters (modem, `DVFSRC_SW_REQ7 = 0x10`), and runs at 750 mV.
- Trial 71 (`mediatek,vcore-level = <3>`, 750 mV as stock runs): NETSYS clocks exactly stock (netsys/medsys 356.6,
  med_mcu 580, wed_mcu 760, netsys_2x 800 MHz; SPM mux_sel 0x924). A 32 MiB HTTP download from the 6.12 system to the
  Mac on lan2: about 109 MB/s (~870 Mbit/s, three runs), i.e. gigabit line rate; 72k TX frames, no errors.

### Trials 72-75 (14:14-14:37): clean init, eth0 PHY

- Trial 72: init rewritten without the experiments and dumps (SPM/DVFSRC dumps, MEDMCU start, frame capture, unused dump
  functions, the arping to a fixed address). Same result: DHCP, stock clocks, 108-111 MB/s. The MEDMCU start is not needed.
- eth0 (gmac0, the 2.5G port): the stock DT names its PHY "aqr112c" (MDIO 8), but this board has an **RTL8221B-VB-CG at
  MDIO 7** (stock vendor phy_regs "phy=0" and stock sysfs mdio-bus:07 both read ID 0x001cc849; nothing usable at 8).
  Its reset is GPIO64 (stock "phy2reset-gpios", driven high on stock, left low by LK). The DT now has the reset on the
  mdio-bus node (`reset-gpios`, `reset-post-delay-us`) so it is released before phylib reads the PHY IDs, gmac0 uses
  phy7 (2500base-x), and the AQR node is disabled. A per-PHY reset (trial 73) is too late: the bus scan reads the
  IDs first. Trial 75: `eth0: PHY [mdio-bus:07] driver [RTL8221B-VB-CG 2.5Gbps PHY (C22)]`, no attach error.
  Link not tested: nothing is plugged into that socket (stock shows no link there either).

## Trials 76-91 (2026-12-03 14:46-18:04): 5G modem on 6.12

**Where it stands:** the vendor eCCCI stack runs on 6.12; the modem boots to READY (state 4) in ~3.5 s, the radio turns on
and the SIM reads COMPLETE_READY, using image 8's own modem programs and its RAM-only data design. Within 2-4 s of
radio-on (once after 3.5 min) the modem firmware asserts: `mcu/driver/devdrv/digrf_platform/src/digrf_mipi.c` line 968
(para0 0x10000, para2 0x1d), i.e. its link to the RF transceiver. No network registration yet.

Fixes that got it this far (all in the netboot profile, RAM-only trials, slot B untouched, protected data unchanged):
- eCCCI + CCMNI enabled; stock DT nodes the driver looks up by vendor compatibles (topckgen/infracfg_ao/apmixed/sleep as
  extra compatibles; infracfg_ao_mem, security_ao, md_ccif4 x2, dpmaif with clocks, gpio_usage_mapping; mddriver clocks).
- LK loads and starts the modem in our boot exactly as stock (LK log read from RAM via /chosen/log_store, which LK
  writes little-endian). The kernel could not map LK's info buffer: `ccci_map_phy_addr` used pfn_valid() (true for all
  RAM on 6.12) and a stub `vmap_reserved_mem`; now pfn_is_map_memory() + a real vmap (ccci_util_lib_fo.c).
- `CONFIG_MTK_MD1_SUPPORT=24` (vendor value; 0 = "kernel dis, but lk en").
- eMMC (needed to read the modem's data, read-only): mtk-sd needs a vmmc regulator (fixed 3.3 V) or rejects the card.
- Compat shim bug: rtc_time_to_tm cast struct rtc_time to struct tm (4 bytes larger) -> stack-protector panic in
  ccci_event_log. Now converts via a local struct tm.
- MD1 power domain (apply.py 24): the driver power-cycles the modem when ccci_mdinit starts it; vendor MD sequence
  (ext buck iso 0x398, RST_B before PWR_ON, bus protection 0x2a0/0xb84/0xba4). Without it the boot handshake timed out.
- Unaligned memcpy from device memory in ccci_util_mem_dump (alignment fault after a modem exception) -> readb.
- CONFIG_PM_WAKELOCKS, log_buf_len=4M; daemon logs to /tmp, published with dmesg by the status page.
- initramfs/modem.sh: image 8's telstra-data (all block devices setro, ro copies, checksums), telstra-modem, and the
  netifd "telstra" connect sequence; ubusd needs /etc/passwd.

Ruled out for the DigRF assert: DRDI RF set (index 5 reaches the modem via md_attr_node RPC), pin modes 136-151
(BPI_BUS neighbours), GPIO outputs that differ (front-panel LEDs), DVFSRC level (forced level 0 = stock; debug status
then matched stock), NETSYS clock DVFS, PLLs (modem-side identical), AUXADC clock (ungated), PMIC vosel restore (the
vendor only records on the first boot), clock-buffer driver (only disables unused buffers).

Next suspect: the MT6330 PMIC. Stock's RF supplies (vrf09/vrf13/vrf18/vrfck/vbbck/vsram_rfdig) show "disabled" in
software = hardware-controlled by the modem's srclken; that binding is PMIC configuration, and 6.12 has no SPMI/PMIC
driver. Needs: SPMI (PMIF) access on 6.12, a PMIC register comparison with stock, then the vendor's LP settings.

Separate issue: eth1 TX stalls (NETDEV watchdog, queue 5) starting during the eMMC data copy (~19.5 s), before the modem
is started; not seen in the Ethernet-only trials.

### Trial 92 (18:12): the DigRF assert was the PMIC -- modem registers on the network under 6.12

The MT6330 PMIC had 10 of the stock system's 60 RF/modem power-control registers different: the hardware-control
bindings (OP_EN/OP_CFG) of vsram_rfdig, vxo22 and the modem bucks vmd11, vsram_md, vrfdig to the modem's SRCLKEN
signals were 0 (LK does not set them; the stock kernel's PMIC_LP_INIT_SETTING does). Fix: SPMI on 6.12 (mainline
spmi-mtk-pmif with the mt8195 compatible: the PMIF register table is identical to the vendor's mt6880 one; AP software
channel 2 as the vendor's ap_swinf_no) and backport/drivers/soc/mediatek/m2-mt6330-lp.c, which logs and sets the stock
values (read from the running stock router one register at a time through pmic_access; enable-control bits only).
Result: no assert; modem READY, radio on, SIM ready, `MIPC_NW_REGISTER_STATE_HOME` after 11 s; the data call opened
ccmni1, but the script's JSON parsing came back empty (trial 93: raw answer saved, fallback parser).

### Trials 93-96 (18:20-19:25): 5G data, live debugging, Ethernet TX stall fixed

- Trial 94: data call result 0 on ccmni1 (IPv4 /29), default route, **ping 1.1.1.1 over 5G: 5/5, 0% loss** (the
  initramfs jsonfilter does not run; modem.sh falls back to a plain parser and trims whitespace).
- Live debugging (user's go-ahead): the test system runs dropbear with the user's public key only (-s -g, host key
  generated in RAM), 20-minute hold; `touch /tmp/stay` extends, `touch /tmp/restart` ends (watchdog reset, log kept).
- Ethernet TX watchdog (lan2 = tx queue 5, every trial since Ethernet first worked): measured live, QDMA DRX_PTR was
  always one descriptor (0x20) ahead of CRX_PTR and tx-5 BQL inflight never drained. Mainline's reclaim loop checks
  the owner bit on the NEXT descriptor; the vendor (and this QDMA v2) on the CURRENT one -> apply.py 25. Trial 96:
  pointers level, inflight 0, no watchdog, 110-112 MB/s, and 5G connected in the same boot.

Next: NAT so LAN clients use the 5G link (CONFIG_NETFILTER + nftables), Wi-Fi (PCIe + mt7915e), eth0 link test.

### Trials 97-100 (2026-12-03 19:27 - 2026-12-04 07:30): NAT, live flashing, LAN internet over 5G

- NAT for LAN clients: netfilter + iptables-legacy (image 8's xtables-legacy-multi and libiptext from the router).
  After the data call /modem.sh sets MASQUERADE out of ccmniN, MSS clamping, drops unsolicited traffic from the
  carrier network to the system and the LAN, DHCP gateway 192.168.1.1 + carrier DNS, and DNATs DNS on 192.168.1.1 to
  the carrier's server (clients that kept the stock lease).
- Trial 100 (full90): Mac (DHCP from the 6.12 system) ping 8.8.8.8 4/4, HTTPS 204, 100 MB download at 5.0-6.3 MB/s,
  DNS through 192.168.1.1. The 6.12 system now gives the LAN internet over 5G.
- One earlier session (2026-12-03 21:02) lost the data path: AP DPMAIF RX found a PIT entry pointing at an empty BAT
  slot ("get null skb ... from skb table", rx ERR_STOP -7), forced a modem assert (dpcopro lhif_dev.c 1996). Not seen
  in the three sessions since; a raw PIT/ring dump (m2-dpmaif) now logs it if it recurs.
- upgrade/slotA-trial-mac.sh `live` step (user's request): flash the next boot_a image from the running 6.12 system
  (same checks; whole disk made writable only for the boot_a and misc writes; boot_b verified unchanged), set one
  slot-A try, restart. Not used yet.

### Trials 101-103 (2026-12-04 07:45-07:53, flashed live from 6.12): PCIe and the two Wi-Fi radios

- First use of the `live` step (flash from the running 6.12 system): works; boot_b verified unchanged each time.
- PCIe: the vendor's PEXTP power domains (3 MAC with SRAM bits, 4 PHY) added to the MT6890 table; hosts and PHYs wired
  as the stock tree; PCI/PCI_MSI/PCIe host+PHY enabled in netboot; efuse bound to mainline mtk-efuse (read only:
  the PHYs waited forever for its calibration cell); `device_type = "pci"` on the hosts (else the memory window is
  parsed as "err" and BARs stay unassigned). Result: both links up, **two MT7915 (14c3:7915)** on pcie0 and pcie1,
  BARs at 0x30000000 / 0xc0000000.
- Wi-Fi calibration: stock (image 8 telstra-wifi) uses nvcfg/e2p-2g and e2p-5g, 128 KiB each, from the checked RAM
  copies that /modem.sh already makes. Image 8's /lib/firmware has only the vendor patch file.

### Trial 104 (2026-12-04 08:06): Wi-Fi works on 6.12

- mainline mt7915e (modules mt76, mt76-connac-lib, mt7915e; built with `make Image modules`, only these three kept),
  cfg80211/mac80211 built in (RFKILL=y, else they are capped at m), firmware mt7915_{rom_patch,wm,wa}.bin from
  linux-firmware, regulatory.db + .p7s from wireless-regdb (signed by wens; 6.12 has that key built in).
- apply.py 26: the board EEPROM per PCI domain (mediatek/meteor2-eeprom-<domain>.bin = copies of nvcfg e2p-5g / e2p-2g,
  made by wifi_load in modem.sh from the checked RAM copies). Both chips: "EEPROM from ...", 4x4, phy0/phy1 -> wlan0/wlan1.
- config.sh did not handle `=m` lines (fixed: --module).
- hostapd 2.10 + iw 6.9 (Debian, glibc libs in /lib/aarch64-linux-gnu) in the initramfs; the test APs are started over
  SSH with a RAM-only config (country set at runtime, not in the image): wlan0 5 GHz ch 36/80 MHz HE, 23 dBm;
  wlan1 2.4 GHz ch 6, 20 dBm; both bridged into br-lan. 5G + NAT unaffected.
- Mainline reads band capability from the EEPROM; both vendor EEPROMs advertise dual band (the vendor driver takes the
  band from its profile), so hostapd pins pcie0 = 5 GHz and pcie1 = 2.4 GHz.
- Port map (2026-12-04, cable test): the case's **WAN socket = eth0 = RTL8221B 2.5G** (gmac0, MDIO 7); the user's Mac
  moved from lan2 to WAN: eth0 link 1 Gbps (the Mac's adapter limit), bridged in br-lan, 0 loss, 300 MB over SSH in
  10.8 s (dropbear-limited), 0 rx/tx errors. The 4 LAN sockets are MT7531 ports (lan2 confirmed); one of lan0-lan4 has
  no socket. 2.5G rate itself still untested (needs a 2.5G peer).

### Trials 105-112 (2026-12-04 08:26-09:02): temperature protection, 5G reconnect, IPv6, lights and buttons

- **Temperature**: vendor LVTS driver (v5, 3 controllers, 11 sensors) ported (backport/drivers/thermal/mediatek/m2_*):
  12 zones as stock (soc_max polled 100 ms, critical 115 C; per-sensor zones), hardware reset armed at 117 C.
  Calibration: the efuse block reads as zeros from Linux; LK passes its contents in /chosen/atag,devinfo, so the
  vendor mtk-devinfo nvmem driver was ported (needs add_legacy_fixed_of_cells on 6.12) and the efuse node bound to it
  (also gives the PCIe PHYs their real segment cell = 2). golden_temp 60, counts ~35400. Board NTCs (vendor
  board_temp.c ported): 5 zones (soc_dram, nrpa, ltepa, rf, crystal; 1 s, critical 100 C), from the AP's TIA
  registers (sampled below Linux), pull-up calibration from 3 PMIC efuse bytes over SPMI. Idle: SoC 34-36 C, board 32-33 C.
  At this stage the port still lacked CPU/GPU passive cooling, the PA NTCs' 82/90 C modem TX-duty coolers (vendor
  md_cooling), PMIC die temperatures (PMIC has its own over-temperature shutdown).
- **5G reconnect** (modem.sh modem_keep/modem_watch/modem_down): watch as image 8's telstra-monitor + a data-path check
  (rx counter, else ping 1.1.1.1/8.8.8.8); 90 s without internet -> tear down, reconnect (10 s doubling to 5 min).
  Firewall/NAT rules live in own chains (m2_*), so reconnects replace them. Tested by ending the call: detected after
  ~2 min, reconnected on ccmni2, LAN IPv4 + IPv6 back.
- **IPv6**: the call (ip_type 3) gives the router a /64; ccmni had type 520 (Android ARPHRD_PUREIP), unknown to
  mainline addrconf (no link-local, no RA): now ARPHRD_RAWIP (519). The first call may return a global address, a
  later one only link-local (the /64 then comes in the network's RA: accept_ra 2, addr_gen_mode random). The /64 goes
  to br-lan (::1, route metric 1 over the RA's on-link route on ccmni), radvd announces it (SLAAC + carrier RDNSS),
  ip6tables: only replies + needed ICMPv6 in. Busybox ip has no "nodad" (silently failed before). Mac: SLAAC address,
  ping6 + HTTPS over IPv6 OK.
- **Lights / buttons**: gpio-leds (10) and gpio-keys (RESET 7, LIGHT 20, WPS 10) as stock; modem.sh runs image 8's
  telstra-leds logic (signal via telstra-at AT+COPS?/AT+ECSQ) and reads the buttons (RESET held 5 s ends the session,
  LIGHT toggles the lights, WPS logs). Button presses not yet tested physically.
- Buttons (follow-up): the first reader got nothing (hexdump on the event device buffers a whole block); now one
  24-byte event per read() via dd from an fd kept open. Tested live with real presses: LIGHT off/on, WPS logged.
  RESET (hold 5 s = end session) not pressed yet.

### Trial 113 (2026-12-04 09:14): 5G transmitter cooling, the user's Wi-Fi, 3-hour stability run

- **Modem coolers**: vendor md_cooling + md_cooling_mutt ported as one file (backport/drivers/thermal/mediatek/
  m2_md_cooling.c; CCCI ID_THROTTLING_CFG = 3, ID_GET_MD_STATE = 2). DT as stock: mutt (mt6297, max_lv 9) with
  mutt-pa1/-no-ims (LTE, id 0) and mutt-pa2/-no-ims (NR, id 1); nrpa_ntc -> PA2, ltepa_ntc -> PA1: 82 C passive
  (step-wise TX duty-cycle limit, levels 1-8), 90 C passive (mobile data off), 100 C critical. Tested by hand
  (cur_state 1 then 0): the modem accepted 0x1000003 and 0x103; ping 104 ms avg while throttled, 30 ms after.
  The vendor's child-node loop dropped a reference per cooler (fixed).
- **The user's Wi-Fi** (their request "add my wifi config for now", then "you can bake it into the image for now"):
  image 8's telstra_wifi copied read-only from slot B's settings area (ext4 after the squashfs in p41, mounted
  ro,noload on a read-only loop device; busybox hexdump cannot read 8-byte integers: the squashfs size is read as
  4 bytes) to kernel-port/out/wifi-telstra_wifi-PRIVATE, built into the test initramfs (0600). wifi_start checks it
  as image 8 does and runs hostapd (CZ, the radios' own MACs from nvcfg, 80 MHz on 5 GHz). Not for the clean OpenWrt
  build (the user configures that from scratch).
- 3-hour stability log started 09:15 (scratchpad stability-*.log; the error counter's baseline is 6 harmless matches).

### Trials 114-118 (2026-12-04 09:14-09:39): boot-time fixes before the stability run

- full102: the boot RAM log's early_ioremap mapping is replaced by a normal ioremap at arch_initcall (the kernel had
  tainted itself with "early ioremap leak" at every boot). full103: init's PATH lacked /usr/sbin, so hostapd/iw never
  started at boot (every earlier Wi-Fi start had been by hand over SSH).
- full104: pcie2 + PHY disabled (empty slot); md1_sim1_hot_plug_eint moved from the SPMI node to the root (the CCCI
  RPC port looks it up by name for the modem; removing it would have changed SIM handling).
- full105: Ethernet MACs from nvcfg (lan_mac: eth1, lan0-4, br-lan; wan_mac: eth0); mtk_eth refuses address changes
  while up (EBUSY): down/set/up. Unplugged DSA ports show operstate "lowerlayerdown" in 6.12 (normal).
- Status summary: kernel-port/STATUS.md.

### OpenWrt 25.12 on 6.12 in slot A (2026-12-04 12:05-17:17): what it took

Clean OpenWrt (openwrt612/, image 612-12, kernel owrt10) runs from slot A since 17:10; image 8 stays in slot B. The
first starts failed silently; the causes, in the order found:
1. `init=/etc/preinit` is needed (OpenWrt kernels start /etc/preinit by a patch; mainline starts procd, and image 8's
   guard then steps aside: no start counter, no health deadline).
2. The board's randomness: the kernel's generator is ready only at ~28 s here, and an early blocking request
   (dropbearkey/ubusd) froze the board. The stock SMC hwrng ("mediatek,mt67xx-rng", MTK_SIP_KERNEL_GET_RND) is ported
   (m2-mt67xx-rng.c, apply.py 29): "crng init done" at 0.6 s.
3. The 3 s watchdog of the bring-up stage markers ended up in the OpenWrt kernel through a stale object:
   prepare.sh's `rsync -a` put files back to pristine with their old times, so make reused objects of patched code.
   Now `rsync -rlD --checksum` (rewritten files get the current time). OpenWrt kernels are built without STAGE_MARKERS.
4. telstra-data (image 8) locked the whole disk: on 6.12 a read-only whole disk makes every partition read-only
   (4.19 kept them apart), so OpenWrt's settings area went read-only seconds after mount_root. The 6.12 version keeps
   the disk holding the system partition writable as a whole device and locks every other partition.
5. The LAN transmit path died whenever the DSA conduit eth1 was stopped and started again (QDMA queue 5 never
   completed; also on the test system once its MAC change did that). apply.py 30: on MT6890 the conduit, once up,
   only stops/starts its queues; the link and SerDes stay up. (The SGMII analog init also runs once per path now.)
6. IPv6: the carrier's RA on the point-to-point link gives the /64 but no default router; telstra.sh adds the IPv6
   default route over ccmni (proto_add_ipv6_route :: 0). The /64 reaches the LAN through the wan_6 DHCPv6 child
   (extendprefix).
Debugging aids that found these: a per-second boot log the guard writes into the last MiB of rootfs_a (fsync, one
open per write: busybox dd's seek= counts from the descriptor's offset), ramoops console after watchdog resets (LK
restores an old snapshot after any other reset), and a debug mode with SSH from a RAM copy (port 2222).
Verified 17:10-17:17: LuCI over the cable, 5G up, IPv4 (20 MB at 3.6 MB/s) and IPv6 to the Mac, reconnect restores
both, no TX timeouts, guard "start marked as successful", both Wi-Fi radios present (OpenWrt's Wi-Fi is off until set
up). Packet steering is off by default (uci-defaults 92) - it was not the cause and can be tried again.
Slot A is still a one-try trial until committed (a restart before that returns to image 8).
- Wi-Fi on OpenWrt (2026-12-04 17:32): the kernel only accepts a signed regulatory.db, OpenWrt's wireless-regdb package
  builds an unsigned one (no .p7s exists for it), so the country stayed 00 and 5 GHz was NO-IR ("Frequency 5180 not
  allowed for AP mode"). Fixed live (the official signed regulatory.db + .p7s, wens, copied to /lib/firmware; country
  CZ; radio1 = 2.4 GHz) and in image 612-14 (staged signed pair). Also: both MT7915 reported dual band (the board
  EEPROMs leave band-select unset), so OpenWrt put both on 5 GHz; apply.py 26 now sets band-select in the RAM copy:
  pcie0 = 5 GHz, pcie1 = 2.4 GHz (module mt7915e, in the rootfs). 612-14 is built, not installed (it would wipe the
  user's fresh settings); the running 612-13 has the signed regdb in its settings area (lost on a factory reset).
- 2026-12-04 18:00: image 612-15 + kernel owrt11 installed and COMMITTED in slot A (misc ...0f0201010e020101). 612-14:
  each chip's band from the EEPROM loader (pcie0 5 GHz, pcie1 2.4 GHz) + signed regdb in the image; 612-15: telstra-wifi
  runs `iw reg reload` at S06 (cfg80211 tried regulatory.db at 1.96 s, before the switch to the real root, and never
  retried). Found then: OpenWrt 25.12's generated wireless config ENABLES both radios as an open "OpenWrt" network;
  switched off live on the router; 612-16 (built, not installed) switches them off on a first start / after a reset.
- 2026-12-04 evening: hardened OpenWrt kernel owrt12 (no /dev/mem, /dev/port, debugfs, kexec, netconsole; usercopy and
  slab hardening, kstack randomization, dmesg restricted; no ignore_loglevel/ramlog bootargs; resolved config diffed
  against owrt11: only those changes). Image 612-17: image 8's guard again (no boot logger/debug mode), normal layout,
  Wi-Fi off on first start, telstra-at without usleep (missing in OpenWrt 25.12 busybox; it busy-looped). Modules in 612-17
  match owrt12 (owrt12 + an older image would lose Wi-Fi: the old modules call debugfs). Both built, NOT installed yet.
  (Mishap: writing a file through the container with `cat > /p/x < x` truncated config/openwrt.config - same file on
  both sides; restored from this session's content and verified by diffing the resolved .config against owrt11. Copy
  into the container only with docker cp from a separate copy.)
- 2026-12-05: hardened kernel owrt12 + image 612-17 flashed via slot B round-trip, verified live (tainted=0,
  dmesg_restrict=1, no /dev/mem, no debugfs, bootguard.ok, 5G IPv4+IPv6, signed regdb CZ, Wi-Fi radios off on first
  boot, storage locks verified), and COMMITTED on slot A (misc 00414230000000000f0201010e020101).
- 2026-12-05: built, flashed via slot B round-trip, verified live (with 612-17 settings restored and post-reboot checked),
  and COMMITTED on slot A (misc `00414230000000000f0201010e020101`): optimized/hardened kernel owrt13
  (`out/boot-612-owrt13-PRIVATE.img`, sha256 `052b7e6a…`, 18.2 MiB uncompressed / 7.59 MB gzip) + image 612-18
  (`out/telstra-owrt612-18-PRIVATE.img`, sha256 `7a54a9a3…`, plus LuCI sysupgrade
  `out/telstra-owrt612-18-upgrade-PRIVATE.bin`, sha256 `2d73b77f…`):
  * DTS + `02_network`: board model name `"Telstra 5G Modem 2 (Arcadyan AW1000 Ultra)"` (fixes `?` in LuCI).
  * `firewall4` (`nftables`) + Software Flow Offload (enabled by default in `93-telstra-firewall`) + `miniupnpd-nftables`.
  * SQM / bufferbloat / TCP: `fq_codel` (default qdisc), `CAKE`, `HTB`, `IFB`, `tc` classifiers/actions, `BBR`, `tc-tiny`.
  * Networking: `CONFIG_VLAN_8021Q=y` (was orphan `=m`), `CONFIG_WIREGUARD=y` + NEON ChaCha20/Poly1305/AES +
    `wireguard-tools` + `luci-proto-wireguard`.
  * Hardening: `FORTIFY_SOURCE=y`, `INIT_ON_ALLOC_DEFAULT_ON=y`, `ZERO_CALL_USED_REGS=y`, `MODULE_SIG_FORCE=y` (build.sh
    signs the 3 stripped mt76 modules with SHA256), `THERMAL_EMULATION` off, `vm.mmap_rnd_bits=24` (`99-telstra-hardening.conf`),
    `procd-seccomp` + `procd-ujail`.
  * Throughput & trim: `PREEMPT_VOLUNTARY=y`, dropped BFQ/Kyber/SMT/unused `=m` modules. (`CPU_IDLE`/`CPU_FREQ` left off:
    stock DTB uses vendor `mediatek,idle-state`/SPM & MCUPM cpufreq rather than standard mainline PSCI/cpufreq.)
  * Slot-A 6.12 `sysupgrade` (`openwrt612/files/lib/upgrade/platform.sh`, format `telstra-meteor2-612-p28-v1`): writes only
    `rootfs_a` (`mmcblk0p28`), preserves settings via `/upper/sysupgrade.tgz`, and requires exact `mt7915e.ko` SHA256 match
    with the running kernel so rootfs-only upgrades never break signed Wi-Fi modules.
- 2026-12-05: polished kernel owrt14 (`out/boot-612-owrt14-PRIVATE.img`, sha256 `649c6f1b…`, 18.3 MiB) + image 612-19
  (`out/telstra-owrt612-19-PRIVATE.img`, sha256 `31baa8e4…`, plus `out/telstra-owrt612-19-upgrade-PRIVATE.bin`, sha256
  `3d48c284…`) flashed via slot B round-trip (with pre-injected `/upper/sysupgrade.tgz` settings backup over Wi-Fi),
  verified live, and COMMITTED on slot A (`misc 00414230000000000f0201010e020101`, verified with `iflag=direct`):
  * **`tainted=0`, `0` kernel warnings** with `FORTIFY_SOURCE=y`: converted legacy `[0]` trailing arrays in
    `ccci_fsm_internal.h` and `port_rpc.h` to C99 `[]`.
  * **Accurate idle load average (`0.05–0.15`):** switched `ccci_poll1` idle sleep to `msleep_interruptible` (`SW`).
  * **Quiet `dmesg`:** demoted noisy per-open `ttyCMIPC6` (`port_proxy.c`) and 20 s `ccmni` stats (`ccmni.c`) to debug;
    reduced `telstra-leds` AT signal poll from 15 s to 45 s.
  * **4-core IRQ/RPS + `CAKE` + buffers:** `telstra-tune` + `99-telstra-tune` hotplug (`add`/`move`) pins 5G `DPMAIF_AP`
    and `CCIF_AP_DATA` IRQs to CPU 1, spreads RX RPS across CPUs 2–3 (`ccmni1=c`, `phy0-ap0=4`, `phy1-ap0=8`, `eth1=0`),
    attaches `CAKE` (`diffserv4 dual-srchost nat ack-filter unlimited`) on `ccmni1`; `99-telstra-hardening.conf` sets
    `BBR`, 4 MiB socket buffers, and `netdev_max_backlog=4096`.
  * **5 GHz Wi-Fi measurement:** tested `HE160` on MT7915 (`phy0`) — confirmed 160 MHz drops MT7915 from 4×4 to 2×2
    (chains 2 & 3 off, ~40× more TX failures, rate drop from 1,134 to 68 MBit/s). Reverted to `HE80` (4×4 active,
    1,134 MBit/s TX / 1,020 MBit/s RX, `0` TX failures, instant startup without 60 s DFS scan).
  * **Dropped `CPU_FREQ`/`CPU_IDLE`/`mtk_ppe`:** temps stay 36–42 °C without idle/cpufreq, avoiding vendor SPM/MCUPM
    wake-latency/hang risk; `mtk_ppe` does not accelerate 5G (`ccmni1`).
  * Published pure GPL-2.0 `owrt14` kernel release (`v25.12.6-6.12-owrt14`) on public GitHub repo.
- Baseband provenance: the router's modem (FG360-EAU, 81107.7000.00.08.01.27, built 2024-03-26) comes from Fibocom's
  build tree (same project paths as their 2021 EAU/NA packages, Telstra code); its key certificates (cert1md/cert1) are
  identical to Fibocom's official ones - and contain MediaTek's public SDK test key (all SDK keys are that one pair), so
  signatures prove nothing. No official copy of the 2024 build is public (Telstra updates over the air). Read-only
  check: one PDN defined (CID 0, IPv4v6, "internet"), only ccmni1 has ever carried traffic.

### MT6890 CPU scaling in the 25.12.7 OpenWrt profile

The four Cortex-A55 cores share one clock. LK boots at 1 GHz on the test
unit. The port verifies the 16-entry firmware table and its terminator
before sending DVFS_INIT on MCUPM mailbox 1. Only bit 1 is acknowledged.
The table in CSRAM lists the highest rate first, but the firmware takes
ascending indices at offset `0x37c`. Index 0 selects 500 MHz and 15 selects
2 GHz. The initial 1 GHz rate has no exact entry, so the driver requests
937 MHz before handing control to `schedutil`. The microcontroller chooses
voltages and changes the PLL. Linux checks the resulting rate against
ARMPLL_LL_CON2 and restores the previous request on timeout.

Check `cpuinfo_cur_freq` (measured from the PLL), `scaling_available_frequencies`
and `stats/time_in_state` under `/sys/devices/system/cpu/cpufreq/policy0/`.
Rates are in kHz. A missing policy warrants checking the kernel log for
`mt6890-mcupm` before assuming the CPU is running at any particular rate.
The LVTS maximum zone uses step-wise CPU cooling at 95 °C with 2 °C hysteresis.
The 115 °C critical trip remains unchanged. The vendor GPU governor is
not enabled. Netboot keeps CPUFreq and CPUIdle disabled.

### Per-core idle in the 25.12.7 OpenWrt profile

The Linux PSCI idle driver and the menu governor choose between WFI and
`cpu-sleep` independently on each Cortex-A55. The latter uses the MT6890
CPU-level suspend request (`0x00010001`). The stock device tree specifies
50 µs entry, 100 µs exit and 1600 µs minimum residency. The local timer
stops, so Linux must arrange a broadcast wakeup. Cluster and system suspend
are omitted because those paths require additional platform coordination.

After boot, run this twice with a quiet interval in between. Check that
`usage` and `time` (microseconds) increase on each core and inspect
`rejected` for failed transitions. The counters describe Linux idle
transitions, not measured power consumption.

```sh
cd /sys/devices/system/cpu
cat cpuidle/current_driver cpuidle/current_governor_ro
for s in cpu?/cpuidle/state1; do
    echo "$s"
    cat "$s/name" "$s/usage" "$s/time" "$s/rejected"
done
```

### eMMC timing

The non-removable 8-bit eMMC advertises HS200 and HS400 at 1.8 V in the
board DT, with a 200 MHz clock ceiling. The board supplies an initial
`hs400-ds-delay` of `0x12814`. Linux 6.12's `mtk-sd` runs the HS200
tuning sequence and scans the HS400 data strobe using EXT_CSD reads.
Do not replace the board value with the final delay from one device.

Check `dmesg | grep -E 'PAD_DS_TUNE|mmc0:'` after boot. Two trial boots
on one unit reported HS400 and a final delay of `0x14814`. Direct sequential
reads of 128 MiB improved from about 40 MiB/s to 210–233 MiB/s. These are
measurements on that unit, not a guarantee for other eMMC revisions.

A second unit (eMMC `4X6KMB`) reached HS400 with the same final delay on
2026-12-22: about 250 MiB/s, 46 partitions read three times with hashes equal
to those taken at 52 MHz, and three 100 MB write and compare passes without
errors. That was a test of minutes, not of heat, ageing or many restarts.

For validation, compare repeated direct reads of a known immutable image
against its build checksum. Test writes only in a disposable file on the
writable filesystem. Sync, reread without the page cache and compare against
the original, then repeat after reboot. Check for CRC errors, timeouts,
retuning and filesystem errors before committing a trial slot. If a board
cannot tune reliably, build the boot image with `mt6890-meteor2-safe-emmc.dtb`.
The kernel build exports it next to the normal DTB: 52 MHz, without HS200, HS400
and the DS delay.

### Ethernet PPE

In LuCI, select hardware flow offloading under Network → Firewall → General
Settings. This requires both `flow_offloading` and `flow_offloading_hw` in
the firewall defaults. The build leaves existing firewall settings alone.
Keep offloading disabled if traffic must traverse software queues, policy
rules or additional packet inspection on every packet.

The supported path is routed IPv4 TCP/UDP between the external RTL8221B
and an MT7531 user port, including NAT. Wi-Fi, the cellular CCCI interface,
IPv6, bridge switching and tagged or PPPoE paths are outside this hardware
path. Software flow offload can still apply. The flowtable registration
change corresponds to OpenWrt generic pending patch 701. Unsupported devices
in a mixed table do not prevent Ethernet registration. Other errors still
fail setup.

The host uses PPE0 at FE + 0xc00, PSE port 3. Its table combines four-way
hashing and 96-byte records with the earlier header layout and 14-bit
timestamps. The board keeps its existing DMA and DSA tag settings.
Attaching a hardware flowtable selects PPE delivery. Detaching a member
flushes the shared rules to avoid stale NAT mappings. Detaching the last
member restores direct PDMA delivery. The build checks the six input file
hashes after the board overlay and before applying the zero-context patch.
Review the offsets and refresh this manifest when updating the kernel.

For a live check, run a bidirectional transfer between hosts on the two
wired networks. Compare the number of packets reaching ingress counters
placed before the flowtable hook against the number received by the hosts.
A forward-chain counter alone cannot distinguish software from hardware
offload. On the test board, Linux received 31 packets per direction during
a 4300-request UDP echo test. All replies matched, both hardware entries
bound, and both were removed when the table was deleted. TCP transfers
also passed byte comparison. The test did not establish a higher peak
throughput or validate operation at 2.5 Gbit/s.

### Optional MT6890 cellular offload experiment

The default build follows the wired and WED paths described below. To try the
additional MED transport, pass `-e MT6890_MED=1` alongside `-e PROFILE=openwrt`
to the kernel build container. This changes the DT, kernel and modules together.
Use a matched set. The switch is build-time because it changes how DPMAIF
shares buffers with MED even if flow offload is disabled. To revert the
transport, boot a kernel built without this option and its matching modules.

The experiment uses the MED firmware staged by the board's loader and the
existing WO firmware extraction procedure. It adds no firmware files.
Test with a wired management connection and a known working fallback.
Enable hardware flow offloading in fw4 and use the one-boot WED RX option
described below. Check `nft list flowtable inet fw4 ft` after association.
The AP and ccmni1 must both be present. If an AP was missing during a radio
restart, wait for association and reload the firewall before starting a new flow.

For untagged routed IPv4 traffic, WDMA0 feeds PPE0 and WDMA1 feeds PPE1.
The cellular egress is MDMA port 10 on CCMNI channel 1. Modem ingress uses
PPE1. Other cellular channels, VLAN, PPPoE, IPv6 and bridged traffic are
outside this test. Hardware forwarding can bypass CAKE and software counters.

The WO processors need device and BSS updates as well as STA_REC. Without
those updates, the RTQM R2H counter followed every frame even with translated
headers. With the updates, R2Q and Q2N grew on both radios and the PPE
bound flows to MDMA. This profile enables RX header translation in WED RX
mode and retains host reorder processing. Check for duplicate delivery and
loss under retries before enabling this in production.

Run `python3 -m unittest discover -s openwrt612 -p 'test_med.py'` to test
the mailbox layout, descriptor decoding and WO command gate on the host.

### Wi-Fi offload (WED), experimental and off by default

`mt6890-wed.patch` lets the PPE send routed IPv4 TCP/UDP from a wired port
straight to an MT7915 client. The two WED units have the MT7986 register
layout, so mainline's version 2 code drives them. PPE entries are a mix: port
bit 3 is bit 14, the ring index bits 16:15, and the station goes into the
separate `winfo` word. By default WED is off. TX-only mode needs no
firmware. The experimental RX option also runs both WO processors for
receive DMA and reorder feedback. The host still checks sequence numbers,
decapsulates frames and handles the Wi-Fi to Ethernet IP path. There is no
direct Wi-Fi to PPE RX forwarding or cellular offload in this patch.

Only routed traffic from a wired port to Wi-Fi uses the PPE shortcut.
Bridged traffic does not benefit. Offloaded traffic skips CAKE and
mac80211 airtime fairness. Keep wired management available during tests.

MT6890 uses the local WDMA interrupt source for both WEDs. Selecting the
other source on WED1 can stall a transfer until WED0 has activity.
Keep the receive headers and host block-ack reorder checks even when
WO runs, since retries can otherwise be delivered more than once.
The ordinary receive path is unchanged with WED off.

For **one boot**, leave the persistent settings unset, create just one marker,
run `sync` and reboot. The loader consumes the marker before loading mt7915e.

* TX only — `touch /etc/telstra-wed-once`
* TX and experimental RX — `touch /etc/telstra-wed-rx-once`

RX requires a matching pair from your own uncompressed stock module.
The images are not distributed here. On the build host run

```sh
python3 kernel-port/scripts/mt6890-wo.py /path/to/mtk_warp.ko ./wo-pair
```

Copy both `mt6890_wo0.bin` and `mt6890_wo1.bin` from the new directory
to `/lib/firmware/mediatek/` on the router. Both processors share SRAM.
The loader checks both hashes and keeps TX only if either file is missing
or different. Check the requested modes and both ready messages with

```sh
cat /sys/module/mt7915e/parameters/wed_enable
cat /sys/module/mtk_eth/parameters/mt6890_wo
dmesg | grep 'MT6890 WO'
```

For persistent testing set `network.globals.wed=1` with UCI and optionally
`network.globals.wed_rx=1`, commit network and reboot. To revert, delete
both options and any remaining markers, commit network and reboot.
A module flag alone does not prove forwarding.

RX mode can be started again without a reboot since `mt6890-wo-restart.patch`.
Before it (owrt16), the second start in one boot could lock up the whole SoC
until a watchdog reset or a power cycle. The two WO processors must not be reset
one at a time: resetting one while the other ran locked up in 5 of 5 stress runs,
after 1 to 5 good reloads. Now each WO goes idle before its WED is reset, and
both are reset together once the last one stopped. If one does not start or
stop, the driver stays in TX-only mode until a reboot.

Then a flowtable with `flags offload` has to include the wired port and the AP
interface (hardware flow offloading in LuCI should add both).

In short TX+RX tests both radios forwarded TCP and no duplicate UDP
packets reached the test endpoints. Some UDP packets went missing on
5 GHz with a concurrent station and immediately after a client rejoined.

One cause is fixed by `mt76-rx-amsdu.patch`: with WED on, frames arrive in
802.11 format, and mac80211 dropped the later parts of a retransmitted A-MSDU as
duplicates. On a 2.4 GHz client, 8 uploads of 60,000 UDP packets lost 89-129
packets each before the fix and none after it (TX-only mode). In a 4-stream
download to it, single connections waited up to 0.9 s with offloaded flows (0.2 s
without), while total traffic never paused for more than 0.22 s: the PPE path
skips fair queueing.
Keep RX experimental.

Earlier TX-only measurements on one unit, 1 GbE port routed to a 2x2 5 GHz client:

| | Software | WED |
| --- | --- | --- |
| UDP | 796 Mbit/s, 32% CPU | 927 Mbit/s, 5% CPU |
| TCP, 4 streams | 775-783 Mbit/s, 30% CPU | 727-825 Mbit/s, 8% CPU |

Average ping to other 5 GHz clients during a 4-stream TCP download, five runs:

| | Software | WED |
| --- | --- | --- |
| Wi-Fi 6 client | 12-24 ms | 22-24 ms |
| Wi-Fi 5, one-stream client | 97-143 ms | 331-515 ms |

So the added delay depends on the client. The slow one is already slow without
WED, and the cause is not known. The chip's own airtime fairness (VOW) gave
227-412 ms there, which overlaps plain WED. Adding a 1536-packet limit gave
309-344 ms. A 512-packet limit stopped all offloaded traffic.

Three minutes of TCP (17 GB) arrived with matching checksums. Not tested:
roaming, chip resets, both radios under load, long runs.
