# Findings: Telstra 5G Modem 2 (Arcadyan AW1000 Ultra, MT6890)

Everything here comes from one router (board `telstra,meteor2`, board_data `hw_ver=01`, 16 GB eMMC), its boot logs,
offline analysis of its own firmware and public projects for the same chip. "Observed" means seen on the hardware or in
its logs; "static" means read from code without running it. Where something is inferred, it says so.

## 1. Hardware and firmware at a glance

| | |
|---|---|
| SoC | MediaTek T750 / MT6890 (4 × Cortex-A55), 1.6 GB RAM usable |
| Storage | 16 GB eMMC (`mmcblk0`), GPT, A/B slots |
| Modem | Fibocom FG360-EAU (PCB01), firmware `81107.7000.00.08.01.27` (2024-03-26), MediaTek base `MOLY.NR15.R3.MD700.MP.V43.P85` |
| Wi-Fi | MT7915 via the vendor `mt_wifi` driver, WED/WHNAT offload (`mtk_warp`) |
| Kernel | vendor 4.19.190 (in `boot_a/b`, signed), ARM64, no module signing, no nftables, no namespaces/seccomp |
| Stock userspace | OpenWrt 19.07.7-based vendor system (Fibocom/Arcadyan), often resold with third-party additions (see STOCK-FIRMWARE.md) |
| Console | UART at 921600 baud (voltage not measured; may be 1.8 V) |

Kernel config facts that shape the build (from the kernel's own `IKCFG`, saved as `test-kernel/config-vendor-4.19.190`):
`CONFIG_NF_TABLES` off (so fw3 + iptables-legacy, not fw4), `CONFIG_NAMESPACES`/`SECCOMP` off (no ujail),
`SQUASHFS_XZ`, `EXT4`, `OVERLAY_FS`, `MMC_BLOCK` built in, `NET_SCH_HTB`/`FQ_CODEL` built in, `NET_SCH_CAKE` off,
`GPIO_SYSFS` off (but `/dev/gpiochip0` exists).

## 2. Partitions and slots

Relevant partitions (GPT names): `misc` (p1, slot control at 0x800), `expdb` (p3, rotating boot/crash log), `nvdata`
(p5, IMEI/calibration), `proinfo` (p14, **activation code**), `nvram`, `para`, `boot_para`, `seccfg`, A/B copies of
`md1img`, `md1dsp`, `spmfw`, `pi_img`, `dpm`, `medmcu`, `sspm`, `mcupm`, `lk`, `tee`, `boot`, `rootfs_sig`, `rootfs`
(p28 = `rootfs_a`, p41 = `rootfs_b`, 256 MiB each), `loader_ext_a/b`, `fibo_para`, `board_data` (p47, `hw_ver`), and
the big settings partition p50 (`user_data`, used by the stock system only).

Slot control (`misc` at 0x800): magic, then per slot priority / tries / success / update-type. Observed on the tested
router: A = `0e 02 01 01`, B = `0f 02 01 01`, so **B is the running slot and is marked successful**.

Preloader slot logic (static, both preloaders identical in these functions): the higher priority wins (A on ties).
With `success=1` starts are not counted and **there is no automatic fallback**. With `success=0`, each normal start
decrements `tries`; at 0 the slot gets priority 0 and the other 15, the eMMC boot area is switched and the router
restarts. An "abnormal" start (watchdog/crash data) skips counting. A damaged magic resets the record to A=15/3/0,
B=0/0/0 with no way back to B. **Never write `misc`.**

Slot A on the tested router has never been seen starting; its preloader is a different (older) build. Do not rely on A.

## 3. Boot chain and signatures

Preloader (eMMC boot area; boot1 for slot B) → `loader_ext` (DRAM) → SSPM/MCUPM firmware → LK → ATF (`tee`) → kernel.
LK also loads the modem images (`md1img`, `md1dsp`), `medmcu`, `dpm`, `spmfw` and verifies `rootfs_sig`.

**All signing keys are public.** Every signed image (preloader-loaded parts, LK, kernel, `rootfs_sig`, ATF, modem
firmware) carries two RSA-2048 keys: cert1 is signed (RSA-PSS, SHA-256, salt 32) by a root key whose modulus starts
`9bb73477`, and carries the image key `e6b4fcfd`, which signs cert2 (verified by direct RSA computation). The private
halves of both are MediaTek's default SDK test keys, published in several public copies of MediaTek tools
(for example `keys/` in github.com/TheGammaSqueeze/mtk-lk-tools; public halves compared 2027-01-01). They are not in this
repo. `kernel/make-boot.py` needs `root_pubk.pem`, `img_pubk.pem` and `img_prvk.pem` in one folder (`hsm_test_keys` in
the SDK), and stops if they don't match your router's own boot image. `sbc_en = 0`, so the boot ROM does not enforce secure boot either. Consequences:

* signatures prove nothing about who made any image on these routers, including the modem firmware;
* anyone can sign images this router accepts. This project signs only kernel boot images: `kernel/make-boot.py` re-signs
  `cert2` with the SDK test image key and leaves `cert1` unchanged (§4). A new kernel is tried on one slot first, with
  the other slot as the fallback. Preloaders, LK, ATF, `rootfs_sig` and the modem firmware are never signed or written.

**`rootfs_sig` and the system partition.** `rootfs_sig_b` holds one SHA-256 of the whole stock squashfs (107,885,248
bytes), produced by MediaTek's signing tool for the *download agent* (flash-time check). Evidence that nothing checks
the system contents at boot, all of which was confirmed by actually starting a changed system:

* LK's verifier reads only the two certificates from `rootfs_sig`; `rootfs_sig_hock` only copies five properties
  (`pubk/predata/hashvallist/postdata/sigval`) into the device tree, and nothing in the kernel or the 50 drivers uses them;
* read-speed bound: the preloader reads eMMC at ~10 MB/s within a 1.3 s stage (≤ 13 MB); LK runs eMMC at 48 MHz SDR 8-bit
  (≤ 48 MB/s) and its own profile leaves too little time to read 108 MB;
* the hash list has no per-chunk hashes, so a partial read could not be checked against it;
* the same holds on the ZLT X28 (same chip), whose project started a custom system with the stock `rootfs_sig`.

**Never change `rootfs_sig`**: if the certificate check itself fails, LK asserts and stops.

### Build stamps (tested router)

| Part | Slot A | Slot B |
|---|---|---|
| Preloader / `loader_ext` | 2022-11-11 16:05:32 | 2023-12-01 10:58:57 |
| ATF (`tee`) | 2022-11-11 16:06:38 | 2023-12-01 10:59:46 |
| Modem (`md1img` / `md1dsp`) | 2024-03-26 / 2024-03-20 | identical to A |
| Kernel (`boot`) | identical to B | `lingjp@ubuntu`, OpenWrt 19.07.7 GCC 7.5.0, **2026-04-20** |

Each slot's preloader, `loader_ext` and ATF come from one build run. The kernel in both slots is a 2026 rebuild (the
one with the start check below); slot A is therefore not a clean factory copy either. No public dump of this model was
found to compare against.

## 4. The kernel's hidden start check (`/bin/modem_status`)

The vendor kernel is modified. In `prepare_namespace()`, right after mounting the root filesystem and before running
init, it calls `do_faccessat(AT_FDCWD, "/bin/modem_status", F_OK)`. **If that path does not exist, it calls
`emergency_restart()` and loops**: an endless restart loop *before* any of your code runs, with no fallback (slot B is
marked successful). Only existence is checked (not contents or the exec bit).

This system therefore ships the router's own, unmodified `/bin/modem_status` (30,576 bytes, sha256 `bc58ec4e…`),
mode 0444, never executed. The build, the upgrade check (`platform_check_image` mounts the new squashfs and looks for
it) and `setup/prepare-vendor.sh` all verify it. A VM kernel with the same check (`test-kernel/build-check.sh`)
restarted an image without the file 66 times in 40 s.

With Fibocom's own kernel in **both** boot slots (see "Replacing the kernel" below) the file is not needed, and
`./build.sh image` leaves it out by default (`RESELLER_KERNEL=1` puts it back, for routers that still have the reseller's
kernel). Both write paths refuse an image without the file unless neither `boot_a` nor `boot_b` holds a kernel
containing the string `/bin/modem_status`: the upgrade check (`tu_lockfree` in `full/upgrade/platform.sh`) and the
first-install tool (`flash/telstra-flash`). Known lock-free kernels are recognised by sha256, others are decompressed
and searched.

A function-by-function comparison of the vendor kernel with upstream 4.19.190 built with the same configuration
(`test-kernel/build-ref.sh`) found exactly four functions with added sensitive calls: `kernel_init` (activation),
`prepare_namespace` (this check), `printk_late_init` and `sysrq_handle_crash`. No added code creates kernel sockets,
registers packet hooks, runs user programs or changes credentials (direct calls; function pointers not covered).

### Compared with Fibocom's own FG360 packages

Fibocom FG360 SP-Flash packages (EAU-00 and NA variants, modem builds from 2021) circulate on forums. Compared offline:

* every image in them is signed with the same public MediaTek test keys: this is how the platform ships, not tampering;
* their modem firmware is older than this router's (2021 vs 2024): they offer no modem update;
* Fibocom's kernels (built 2025-06-14) contain **neither the `/bin/modem_status` check nor the activation lock**. The
  router's kernel (rebuilt 2026-04-20 from the same SDK tree) adds exactly: the RSA licence lock bound to the chip
  serial number, `/proc/ccci_id|res|ver|time`, the start check, two exported UDP lookup functions (used by transparent
  proxy modules) and PCI USB host drivers. No added network code;
* 60 of the 69 vendor files this system runs are byte-identical to Fibocom's NA package; 5 more are the same source
  rebuilt elsewhere (only build paths differ); `mipc_wan_cli` and `libmipc_msg` have small feature additions; two are
  plain OpenWrt 19.07 libraries.

### Checked against Fibocom's FG360 SDK

A copy of Fibocom's FG360 SDK (`mp1.V1.0.13`, 2021) also circulates. Its kernel source has **no** `/bin/modem_status`
check, **no** licence lock and **no** `/proc/ccci_*` status files, so those were added on top of Fibocom's SDK. The SDK has
source for nearly every vendor program and driver this system runs (`ccci_mdinit`, `ccci_fsd`, `nvram_daemon`/`libnvram`,
`mtk_netagent`, `libccci`, `mipc_wan_cli`, `hw_nat`, `mt_wifi`, `conninfra`, the Fibocom drivers). A read-only review of
those sources found no outbound network connections or downloads: shell commands are only used for debug logs and for
routes/MTU on the mobile interface, `netagent` reserves local ports for the modem's own services, and `mipc_wan_cli`'s TCP
connection is a local AT socket on 127.0.0.1. MediaTek's official MIPC headers confirm the AT-over-MIPC constants used by
`full/at/telstra-at.c` (request 3, text TLV 0x8100, result TLV 0). Caveat: the binaries in use are 2025 builds; the source
is from 2021. The SDK itself is not redistributed here.

### Kernel compared with Fibocom's source

Building the SDK's kernel source (4.19.190) with the router kernel's own configuration (1,769 of its 1,773 settings
apply; the odd one out besides build/debug details is `CONFIG_MTK_CUSTOM_VERIFY`) and comparing functions and direct
calls with the router's kernel leaves exactly these additions: 15 functions that exist nowhere in Fibocom's source,
all belonging to the licence lock and its `/proc/ccci_*` status files and a `chipid` attribute, hooked in at three
places (`kernel_init`, `prepare_namespace` for the `/bin/modem_status` check, `mtk_devinfo_probe`). No other function
was added and no other new call appears in about 47,800 shared functions. Limit: changes inside a function that add no
call, and data changes, cannot be seen this way (the router kernel was built with GCC 7.5, the reference with GCC 11).

### Replacing the kernel with Fibocom's own (tested 2026-12-02)

* **A/B try-start works.** `misc` at 0x800: magic `\0AB0`, 4 bytes, then per slot (A at +8, B at +12) priority, tries,
  success, one unused byte (preloader code; both preloaders identical). Success 0: each normal start uses one try; at 0
  tries the slot gets priority 0, the other 15, and the preloader switches. Proven on the router: A with 1 try ran once,
  the next plain restart returned to B by itself. Crash restarts do not count; power cycles do. Preloader A (2022) works.
* **The fallback from B to A works too** (2027-01-02, `slotA-trial-mac.sh b-test`): B with 1 try ran once with preloader B (2023),
  the next plain restart returned to A (record A `0f 02 01 01`, B `00 00 00 00`).
* **LK picks the system partition by the root placeholder.** The stock device tree says `root=/dev/mmcblk0p32`, and LK replaces exactly
  that text with p28 (slot A) or p41 (slot B). Replaying the eMMC command-line routine with a 6.12 tree gave the same result
  on two backups with identical LK code. The optional `LK_SLOT_ROOT=1` export uses this placeholder. The default 6.12
  tree says p28, which LK leaves alone, so a fixed 6.12 boot image for slot B needs
  `root=/dev/mmcblk0p41` (`make-boot.py --slot-b`). Tested on the router the same day: 6.12 started from slot B (preloader, LK
  and ATF of 2023) with 5G, Wi-Fi and the modem data in order, was marked successful, and `b-back` returned to slot A.
* **Fibocom's NA kernel** (`boot-verified.img`, built 2025-06-14 with the same OpenWrt GCC 7.5.0 r11306) matches all 52
  drivers' modversions checksums (1,819 checks; the EAU kernel matches none). Its configuration differs from the
  reseller kernel only by the reseller's additions (lock/RSA, TPROXY, NFS/NTFS/USB storage, PCI USB).
* `kernel/make-boot.py` combines it with the router's own header and device tree and signs `cert2` like the SDK's
  `sign.py` (image hash = bytes after the 2 KiB header page, header hash = that page; RSASSA-PSS SHA-256, salt 32, SDK
  test image key; `cert1` unchanged). It rebuilds the original images byte for byte and verifies the whole chain.
* Tried on slot A first (3 tries, slot B as fallback), then written to `boot_b` with slot A (same kernel, proven) as the
  fallback (`upgrade/slotA-trial-mac.sh kernel`, `kernel-b`). Both slots now run it: 52 drivers, 5G NSA, Wi-Fi.
  The kernel warning flag (taint 4608) is the same on the reseller kernel.

## 5. Activation lock (`proinfo`)

`kernel_init` runs an RSA check of an activation code read raw from `proinfo` (p14; `mtdpath=/dev/mmcblk0p14` on the
command line). If it fails, a work item restarts the router after about 5 minutes. A working router shows
`/proc/ccci_res` = `success`. It does not depend on the system partition. **Never write, erase or copy `proinfo`**
(another router's copy will not work). This project does not analyse or touch it.

## 6. The modem

* Modem firmware: `md1img` (main 32.5 MB + DRDI 17.2 MB) and `md1dsp`, identical in both slots, Telstra-specific
  settings (`SBP_TELSTRA_*`, `TelstraMobile`). No newer or public copy was found. Because the signing keys are public, its
  integrity cannot be proven by signature.
* AP side: the CCCI driver (built into the kernel) and the original programs `ccci_mdinit` (the kernel only accepts
  modem start requests from a process with this name), `ccci_fsd`, `nvram_daemon`, `mtk_netagent`, `mipc_wan_cli`, plus
  `thermal_core` (power-amplifier temperature limits 82/90/100 °C: never leave it out). These run unmodified from
  `/opt/telstra` with their own libraries. So does `aqrd`, for the 2.5G socket (§9).
* Data path: `ccmni1`. The netifd protocol `telstra` drives the data call with `mipc_wan_cli` (IPv4, APN default
  `internet`, roaming off by default).

### AT commands without the vendor AT daemon

`mipc_wan_cli --at_cmd` does not talk to the modem: it sends the command to a local socket served by the stock
`ql_ril_service`/`atcid` (left out: SIM-lock and IMEI/NVRAM-writing code). `/dev/ttyC2` is the GPS channel. The modem
itself accepts AT commands inside MIPC messages (static analysis of `ql_ril_service`): `mipc_init(name)`,
`mipc_msg_init(3 /* SYS_AT_REQ */, 0x10)`, `mipc_msg_add_tlv(msg, 0x8100, len, "AT…")`, `mipc_msg_sync_timeout`, reply
text in TLV 0x8100, result code in TLV 0. `full/at/telstra-at.c` does exactly that through the router's own
`libmipc_msg.so`, with a read-only allowlist, under the same lock as `telstra-cli`.

Useful read-only commands on this modem:

| Command | Meaning |
|---|---|
| `AT+CGMR` | firmware version |
| `AT+COPS?` | operator; access technology 13 = E-UTRA–NR dual connectivity (5G NSA) |
| `AT+ERAT?` | `<current>,<gprs>,<mode>,…`; mode 21 = 3G/4G/5G |
| `AT+ECSQ` | one line per RAT: field 3 RSSI, 6 RSRQ, 7 RSRP (quarter-dB), 8 Act (4096 LTE, 32768 NR), 9 SINR (quarter-dB, assumed), 10 band |
| `AT+ECELL` | count, then 15 fields per cell: rat (13 LTE, 11 NR), cell id, TAC, MCC, MNC, PCI, 2 levels, RSRP, RSRQ (quarter-dB), 4 more, (E)ARFCN |
| `AT+ECAINFO?` | carrier aggregation: count, then bandwidths in 100 kHz |
| `AT+EPBSE?` / `AT+EPBSEH?` | enabled band masks (for future band locking) |
| `AT+CEREG?`, `AT+C5GREG?`, `AT+CESQ`, `AT+CPIN?`, `AT+CFUN?` | standard |

Not supported: `AT+GTCCINFO?` (Fibocom, CME 100; implemented by the stock `atcid`), `AT+EDMFAPP?` (CME 50).
`telstra-cli --show_register_detail` (read-only) reports `endc`, `dcnr_restricted`, `nr_available`.

Network mode values for `telstra-cli --nw_set_rat N` (from `mipc_wan_cli`'s own display code): 3 = 4G only,
15 = 5G only (SA), 19 = 4G + 5G, 21 = 3G + 4G + 5G (default).

## 7. Antenna switch

* Switch: GPIO 17 (input). On `hw_ver=01` boards, 1 = external, 0 = internal. Antenna select: GPIO 19, low = external,
  high = internal (vendor comment in the stock `/sbin/arc-antenna-switch.sh`; GPIO 11 only matters on `hw_ver=00`).
* **The stock switch never worked:** the stock script writes the vendor `mt_gpio` sysfs file, which this kernel declares
  read-only (mode 0444, store handler unused), so every write fails silently. Both pins stay as the bootloader leaves
  them: GPIO 17 output-high and GPIO 19 low, i.e. **external antennas selected regardless of the switch**.
* Fix: `full/gpio/telstra-gpio.c` uses `/dev/gpiochip0` (GPIO uAPI v1; line offsets = pin numbers). Observed: the
  switch then reads correctly, and moving to internal antennas improved the 5G RSRP by about 5 dB at once.
* The vendor pin tool counts from 0; Linux GPIO numbers start at 12 (pin 17 = gpio 29). Linux gpio 17 is the Wi-Fi LED.

## 8. LEDs

`/sys/class/leds`: `status:green/red`, `signal:green/red` (both on = yellow), `internet:single`, `wifi:green/red`,
`5g:signal`, `phone:green/red`, `led9515:green:cellular-radio`. GPIO 41 is USB VBUS: never touched.

## 9. Networking, offload and SQM

* **Ports:** the 4 LAN sockets are the MT7531 switch (`eth1`). The separate 2.5G WAN socket is `eth0`, with its own
  RTL8221B PHY at MDIO 7; the original system bridges both into the home network. The bootloader leaves that PHY's reset
  line (GPIO 64) low. Only the original `aqrd` (started as `S00aqrd`) releases it: it makes the vendor `mt_gpio` file
  writable (`chmod 777`), pulses GPIO 64 low then high (200 ms each), and sets the PHY up through `/dev/mdio_ops` (built
  into the Ethernet driver). Without it that socket has no link (seen in a cold start on a tester's router, 2026-12-17);
  the LAN sockets don't need it. Our system runs the same file, unmodified, from `etc/init.d/telstra-phy` (tested on
  a router after the install, 2026-12-18: link and internet through the 2.5G socket).
* Hardware NAT (`hw_nat`, the PPE) is required in practice: turning its hooks off at run time froze mobile receive in one
  test; a system that never loads it was not tested.
* **SQM does not work with hardware NAT:** established flows bypass the kernel's queues (about 900 packets went through
  fq_codel during ~70 MB of traffic, and the download exceeded the shaping limit). Measured bufferbloat: download adds
  ~30–200 ms, upload adds about **1 s**. `ifb.ko` exists in the stock module set and HTB/fq_codel are built in, so SQM
  would be possible without hardware NAT.
* **A way to get SQM anyway (tested in memory, not built):** keep `hw_nat` loaded but raise its binding threshold
  (`hwnat -N 65535`, the stock tool; default 30 packets/s) so flows stay in the kernel, spread receive work over CPUs
  1–3 with RPS (`echo e > /sys/class/net/{ccmni1,eth0,eth1,ra0}/queues/rx-0/rps_cpus`; by default the mobile link's
  receive work all lands on CPU 0, which capped the software path at ~21 Mbit/s), and shape upload only (HTB +
  fq_codel on `ccmni1`). Measured: download 86–90 Mbit/s (same as hardware NAT), ping during upload avg 29 ms instead of
  0.5–1.1 s. The uplink varies a lot (2.5–19 Mbit/s observed), so a fixed limit wastes capacity; an adaptive limit
  (cake-autorate style, with HTB) would be the next step, plus a soak test of the software path under load.
* Wi-Fi: restarting the vendor Wi-Fi driver while running (radio down/up after traffic) produced `Bad page state` errors
  in tests, so Wi-Fi settings are applied once per start. `WHNAT=0` made things worse (stalls).

## 10. Stability notes (observed during memory-only tests, before the final system)

* One kernel BUG in `mtk_mbox_isr` after an SCP/MEDMCU watchdog event during sustained load (`scp_A_wdt_handler`,
  `SCP_DELAY_RESET_WQ`); "MEDMCU reset timeout, still reset scp" appears at every modem stop, on the stock system too.
* One stock-firmware crash in IPv6 forwarding (`kfree_skb_list`).
* The final system ran a ~1 GB download soak without errors; long-term stability is not yet established.

## 11. Things that are dangerous on this router

* Never write: `proinfo` (activation), `nvdata`/`nvram`/`para`/`fibo_para`/`board_data` (IMEI, calibration, IDs),
  preloaders/`lk`/`tee`/`rootfs_sig`/modem images. `misc` (slots) and `boot` only through `upgrade/slotA-trial-mac.sh`,
  which tries a new kernel on one slot with the other as the fallback, verifies every write and can restore the original.
* Never run the stock `sysupgrade`/`do_upgrade_ab` (copies bootloaders and modem to the other slot and rewrites `misc`),
  `/sbin/firstboot_full` (zeroes `nvdata` = IMEI/calibration), or copy the stock `S000mount_all` (it can format
  calibration partitions).
* Never run OpenWrt's `init`, `procd`, `preinit` or `mount_root` on a live stock router (they ignore `--version`).
* Never connect a USB-A to USB-A cable: the port is a host port that supplies 5 V (GPIO 41 turns VBUS on after ~20 s).
* Restoring settings on the stock system and losing power during it has bricked at least one of these routers
  (public report, mtkclient issue #88).

## 12. Recovery: not proven

* The preloader tries a USB tool connection at each start ("Tool connection is unlocked", then "PMIC not detect usb
  cable"), so a USB download path probably exists, but it needs cable detection (5 V) and no safe cable arrangement is
  known for this USB-A port. Public reports (mtkclient #88/#302) show *reading* an AW1000 Ultra 2 over USB, but no
  successful write or recovery on this model. Some public eMMC download agents exist; their safety was not assessed and
  they also contain e-fuse commands.
* LK's fastboot only offers getvar/reboot/continue: it is not a recovery route.
* Treat any install as potentially permanent. The safest setup still has a second router at hand.

## 13. Public projects for the same chip or model

* ZLT X28 (MT6890, NAND): github.com/mralinp/zlt-x28-openwrt — custom system started with the stock `rootfs_sig`.
* D-Link DWR-2000M (MT6890, NAND): github.com/Mr-JoE1/openwrt-mt6890.
* AW1000 Ultra: shaker-code/Aw1000-Ultra-openwrt (had the MediaTek SDK security tools and test keys; gone since
  the end of 2026), dotywrt (device trees, Wi-Fi calibration examples — never use another router's calibration),
  WoobZ-WRT, disclosurez.
* mtkclient issues #88 and #302 (USB/BROM experiences on T750 eMMC boards).
