> Historical port notes. For OpenWrt 25.12.7 and Linux 6.12.122 follow the [current build instructions](README.md#building-from-source).

# Kernel and vendor code: to-do towards a fully self-built system

State (December 2026): both boot slots run **Fibocom's own kernel** (FG360 NA, Linux 4.19.190, built 2025-06-14 with OpenWrt
GCC 7.5.0 r11306), combined with the router's own device tree by `kernel/make-boot.py`. No reseller code is left. The
userspace is official OpenWrt 25.12.6. What is still not built by us is listed below, with what it would take.

The Fibocom FG360 SDK (`mp1.V1.0.13`, 2021) has the source for most of it. It is not part of this repository and must not
be redistributed; every step below reads it from the builder's own copy.

## The main risk today

Linux 4.19 stopped receiving security fixes in December 2024 (last release 4.19.325). The running kernel is 4.19.190
(May 2021), so several years of published fixes are missing; the same applies to the old vendor Wi-Fi driver. The
router accepts no connections from the internet (WAN input REJECT, no port forwards), so the exposure is Wi-Fi range and
the LAN.

## Closed: no source anywhere (cannot be rebuilt)

| Component | Role | Notes |
|---|---|---|
| Preloader (`boot0`/`boot1`) + `loader_ext` | first boot stage, A/B slot choice | prebuilt only; never write |
| LK (`lk_a`/`lk_b`) | second boot stage, loads the kernel | prebuilt only |
| SPM firmware (`spmfw`) | sleep/power controller | `spm_firmware.bin` blob |
| SSPM, MCUPM, DPM, `pi_img` | small power/memory microcontrollers | signed images only |
| medhw microcode (in `medmcu`) | network accelerator microcode | rest of `medmcu` (FreeRTOS) has source |
| Modem: `md1img`, `md1dsp`, MCF files | 4G/5G modem (own CPU) | carrier-certified binary |
| Wi-Fi firmware: MT7915 RAM code, WACPU, ROM patch, WED/WOCPU | inside the Wi-Fi chip | mainline Linux (`mt76`) uses the same kind of blobs |
| **`thermal_core`** + `thermal_intf` | cooling/throttling daemon (root) | **the only closed Linux program we run**: replaceable |

Closed but not used here: GPS daemon `mnld`, `1905daemon` library.

## Open in the SDK, still running vendor binaries

* Kernel 4.19.190 with all MediaTek platform code; drivers `mt_wifi`, `hw_nat`, `mtk_warp`/`mtk_warp_proxy`, `conninfra`,
  `gps_drv`, `wifi_md_coex`, `slic_driver`, `fibocom_pin`, `fibocom_rf_set`, `fibocom_pcb_version` (checked: no
  compiled objects without source in the driver packages).
* ATF / TEE (BL31 v1.6, no separate trusted OS). The router's build: "Dec 1 2023, -dirty".
* `ccci_mdinit`, `ccci_fsd`, `mtk_netagent`, `nvram_daemon` + `libnvram` + `libfile_op`, `libccci`, `libmipc_msg`
  (source in `mtk/prebuilt/modem/mt6890/*/mipc.release.tar.gz`), `mipc_wan_cli`, `libdtmf_detect`.
* Caveat: the source is from 2021, the binaries in use are 2023–2025 builds. Rebuilds may lack later fixes (for example
  for the 2024 modem firmware); only testing on the router shows it.

## To do, in order

### 1. Vendor programs and libraries from source (days)
- [ ] Build `ccci_mdinit`, `ccci_fsd`, `mtk_netagent`, `nvram_daemon`, `libnvram`, `libfile_op`, `libccci`, `libmipc_msg`,
      `mipc_wan_cli`, `libdtmf_detect` with the SDK's own OpenWrt 19.07 toolchain (GCC 7.5; container set up from
      `openwrt/` in the SDK: `make tools/install toolchain/install` works once `mtk/` is next to it and the kernel tree is
      writable).
- [ ] Compare each with Fibocom's 2025 binary (symbols, strings, behaviour) and note every difference.
- [ ] Test read-only first (as was done for Fibocom's `mipc_wan_cli`: run from `/tmp`), then in an image; fall back to
      the current files if the modem misbehaves.
- [ ] Replace `thermal_core` with a small script using the kernel's thermal zones and cooling devices (same trip
      points as `thermal.conf`), so no closed program runs in Linux.

### 2. Kernel 4.19.325 + drivers from source (weeks)
- [ ] Build the SDK kernel with the router's configuration (`IKCONFIG` of Fibocom's kernel, minus nothing) and GCC 7.5;
      compare function by function with Fibocom's binary (same compiler, so close matches are expected).
- [ ] Merge the official stable updates 4.19.191 → 4.19.325 into the SDK tree; resolve conflicts with MediaTek's
      changes carefully (network stack, mm, filesystems first).
- [ ] Build `mt_wifi`, `hw_nat`, `mtk_warp`, `conninfra`, `gps_drv`, `wifi_md_coex` and the Fibocom drivers against it.
- [ ] Offline checks before any write: every driver's modversions CRCs match (the checker used for Fibocom's kernel),
      `kernel/make-boot.py` self-tests, signature chain verified.
- [ ] Test with the slot trial: `upgrade/slotA-trial-mac.sh` (`prepare`, `kernel`, `TRIES=3 trial`, checks, `back`);
      slot B stays the fallback. Then `kernel-b` with the proven slot A as fallback.
- [ ] Watch for regressions over days: Wi-Fi, 5G, hardware NAT, temperatures, memory.

### 3. ATF from source (optional)
- [ ] Build BL31 v1.6 for mt6890 from the SDK, compare with the router's `tee_a`/`tee_b`.
- [ ] Only with the same A/B trial and fallback as the kernel (per-slot `tee_a`/`tee_b`). Never touch the preloader or LK.

### 4. Kernel 6.12 (latest OpenWrt): not planned, scope now measured
Blocked by missing platform support, not by closed code: mainline Linux has no MT6890/T750 support (clocks, pinctrl,
PMIC, PCIe, Ethernet, memory protection, power management) and above all no CCCI modem interface, which is large and
tied to 4.19. Wi-Fi alone would be possible (MT7915 is supported by the open `mt76` driver). This would be a port of
MediaTek's whole platform layer. Re-checked December 2026 against the actual source trees: mainline 6.12.118 has zero
MT6890 support; the SDK's `ext_kernel-4.19` has all of it, so the port is limited by porting effort, not closed code.
The per-component assessment and a staged lab plan are in `KERNEL_PORT.md`. **Update Dec 2026: the code-side port has
since been carried out** — a full 6.12.118 `Image` + board DTB with clocks, pinctrl, eMMC, Ethernet, the vendor eCCCI
stack and PCIe all built-in now builds from the SDK sources (still untested on hardware, still not the product):
see `KERNEL_PORT.md` findings and `kernel-port/`.

## Rules for all of the above
- Never write the preloader, LK, `proinfo`, IMEI/calibration, modem partitions or anything outside the steps named here.
- Every kernel or boot-chain change goes through the slot trial with a proven fallback, never straight to the running
  slot.
- Images never contain the owner's settings.
