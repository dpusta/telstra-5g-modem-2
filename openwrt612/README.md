# Clean OpenWrt 25.12.7 on Linux 6.12 (slot A)

Build a clean slot A rootfs for Linux 6.12.122. Leave the recovery slot intact.

* Kernel: `kernel-port`, `PROFILE=openwrt` (netboot hardware set + squashfs/overlay + `nftables` / Software Flow Offload,
  `fq_codel`/CAKE/HTB/IFB/BBR, built-in 802.1Q, WireGuard + NEON ChaCha20/Poly1305, hardening + `MODULE_SIG_FORCE=y`; no
  built-in bring-up system). The default DT bootargs use `root=/dev/mmcblk0p28`. See the
  [shared boot image option](../README.md#optional-shared-boot-image-for-the-stock-meteor2-emmc-lk)
  for boards with the stock eMMC LK.
* System: `openwrt612/build-mac.sh <image 8 root OR raw telstra-image8-PRIVATE.img> <n>` → `out/telstra-owrt612-<n>-PRIVATE.img` (256 MiB raw for
  rootfs_a) + `out/telstra-owrt612-<n>-upgrade-PRIVATE.bin` (LuCI/sysupgrade archive). Official signed OpenWrt 25.12.7
  packages (`luci` with `luci-app-package-manager`, `urandom-seed`, `firewall4`, `nftables-json`, `miniupnpd-nftables`, `procd-seccomp`, `procd-ujail`, `wireguard-tools`,
  `luci-proto-wireguard`, `tc-tiny`, `wpad`, `wifi-scripts`, `iw`, `iwinfo`, `wireless-regdb`), image 8's finalize/boot
  guard/rescue, image 8's tools with updated SDK helpers (modem programs, Cellular page, telstra-at/-gpio, telstra-data/-modem/-antenna),
  and the 6.12 parts in `openwrt612/files/`:
  * `02_network`: model name (`Telstra 5G Modem 2 (Arcadyan AW1000 Ultra)`), LAN = lan1-lan4, `wanb` = eth0 (WAN socket, DHCP, metric 20); `wan` = 5G (proto telstra, metric 10)
  * `03_meteor2_mac` fills netifd's device defaults after S05 has checked the nvcfg copies. The WAN address goes to eth0 and the LAN address to eth1 and lan1–lan4. `91-telstra-mac` handles br-lan and migration of legacy eth0 entries. Explicit UCI addresses take precedence.
  * `93-telstra-firewall`: keeps Software Flow Offload disabled by default (avoids raw-IP `ccmni1` UDP gaming jitter; toggleable in LuCI)
  * `99-telstra-hardening.conf`: `vm.mmap_rnd_bits=24`, `BBR`, 4 MiB socket buffers, `netdev_max_backlog=4096`
  * `telstra-flow` + `etc/hotplug.d/net/98-telstra-flow` restore a recreated main AP to an existing fw4 hardware flowtable when netifd keeps the LAN bridge up. The helper checks the interface index, bridge membership and fw4's generated device list. It skips pending firewall edits and leaves software-only flowtables alone.
  * `telstra-tune` pins the modem IRQs to CPU 1 and selects CPU 2 for cellular RX. It only replaces the default noqueue or pfifo_fast qdisc. The packet steering platform hook runs OpenWrt's generic policy first. With the image default (`packet_steering=0`), it then assigns AP RX to CPU 2 (PCI domain 0) and CPU 3 (domain 1), including additional BSSes and renamed interfaces. Explicit generic steering modes keep their own masks.
  * `telstra-wifi`: calibration copies to /tmp/telstra-fw, then signed mt7915e; OpenWrt's own Wi-Fi config (LuCI), off on first start
  * `telstra.sh`: IPv6 via a DHCPv6 child (`wan_6`, extendprefix: the /64 goes to the LAN)
  * `telstra-bandsteer` (off by default; switched on the Cellular page, `network.wan.band_steer`): uses the LTE band with the lowest
    measured delay. It looks for the bands with a signal once (and again after 30 days when the connection is quiet), scores them by
    ping time per quarter of the day, and compares each with "all bands". While the connection is in use it changes band only for
    real lag, at most every 20 minutes. With very little traffic (3 minutes, from 2 to 6 at night 1; set the router's time zone, the default is UTC) it changes freely and measures all bands
    in a round, about once a day per part of the day. A change cuts the connection for about 20 s. Falls back to all bands after 3 minutes without internet. Scores are kept in `/etc/telstra-bandsteer`; needs
    `fping`; decisions in `logread -e bandsteer`
  * `telstra-autorate` (off by default; switched on the Cellular page, `network.wan.autorate`): keeps the ping low during downloads.
    It measures the ping 5 times a second (about 1 GB a month) and sets a `cake` limit just below the speed the link has at the moment,
    from 6 Mbit/s to `network.wan.autorate_max` (Mbit/s, default 1000). Downloads only. It does nothing while another tool
    (SQM) redirects the downloads of the mobile interface
  * `telstra-monitor` checks the data path. `telstra-leds` tracks mac80211 and the LIGHT toggle and polls the signal every 45 seconds.
  * The OpenWrt profile builds the signed `gpio-button-hotplug` module from OpenWrt v25.12.7. Its driver and two
    kernel patches are hash-checked and cached in `/k/buttons-25.12.7`. The DTS already supplies the three key codes.
    procd dispatches RESET, LIGHT and WPS to `/etc/rc.button/{reset,lights_toggle,wps}`. On release, RESET held
    for less than a second restarts the router. Holding it for at least 5 seconds resets settings with an active
    overlay. The older released kernels still use the input reader in `legacy-buttons/`. Switch to the new driver
    by updating the kernel and matching rootfs together. The separate bring-up initramfs keeps Linux input events.
  * `telstra-kernel-612.apk` (built by `openwrt612/make-stub-apk.sh`): stand-in for built-in nftables/SQM/WireGuard/802.1Q/PPP/TUN kmods (verified against kernel config)
  * `lib/upgrade/platform.sh`: 6.12 sysupgrade handler (`telstra-meteor2-612-p28-v2`), writes only the system it runs from (`rootfs_a` or `rootfs_b`), verifies kernel ELF notes and exact mt76, mt76-connac-lib, mt7915e and (when modular) nft_flow_offload module matches with the running kernel (kernel updates still go through `slotA-trial-mac.sh`)
* Flash (kernel + rootfs): `upgrade/slotA-trial-mac.sh` from slot B (`kernel`, `prepare`, `TRIES=1 trial`, `commit`), or `owrt` from the 6.12 test system.

## Package management and hardware limits

Use System → Software in LuCI to manage APK packages. The image includes
the standard LuCI collection and generates its own random seed on the device.
The MT6890 kernel is built separately from the official Filogic kernel.
Do not force-install external kernel modules. The built-in FG360 connects
over CCMNI and does not require USB.

## USB host and PPPoE

The OpenWrt profile uses the MT6890 MTU3 controller in host mode, the
MediaTek xHCI driver, two T-PHY ports and a fixed regulator on GPIO 41.
The USB-A socket supplies 5 V. Never connect it to another host using an
A-to-A cable. The kernel includes USB storage, SCSI disks, VFAT, ext4,
ACM, Option serial, CDC Ethernet, NCM, RNDIS, QMI and MBIM drivers. Modem
management and dialer packages for external USB devices are separate.

Check a USB drive without writing to it using `ls /sys/block` and
`cat /sys/bus/usb/devices/1-1/speed` (adjust the USB path for hubs or
SuperSpeed). A high-speed drive was tested at 480 Mbit/s. A registered
SuperSpeed root hub alone does not establish the speed of a device.

For Ethernet PPPoE, open Network → Interfaces → wanb → Edit in LuCI.
Choose PPPoE on the WAN socket, enter the ISP settings and apply over a
wired LAN management connection. Leave the built-in mobile interface
`wan` on Telstra. The default `wanb` configuration remains DHCP.
The package includes pppd and its PPPoE plugin. The test concentrator is
not shipped. A local client/server session over a virtual Ethernet pair
verified negotiation, IPv4 addressing and traffic in both directions.

## MCF journal recovery on Meteor2

Wi-Fi and the modem both wait for `telstra-data` to verify the vendor data.
If an active-slot MCF partition needs ext4 journal recovery, even a read-only
mount can fail because the underlying device is write-protected.

At startup `telstra-data` replays the journal on a verified 8 MiB tmpfs
copy, checks the filesystem and mounts that copy read-only. Clean partitions
follow the usual direct read-only path. The original MCF stays locked, so
recovery can repeat on each boot. If the check fails, both services stay off.
Look for `telstra-data` in `dmesg` before restarting.

## Optional storage on Meteor2

The early storage check sets `/tmp/telstra/storage-ok` after locking the
other onboard partitions and identifying the system slot. Once the nvcfg
copy has been compared and its source unmounted, `nvcfg-ok` allows the
board MAC defaults and Wi-Fi calibration to load. Failure to open a modem
partition such as mcf1_a then leaves Wi-Fi and the optional user directory
available. The modem still requires the complete `/tmp/telstra/OK` check.

The image leaves the stock `user_data` partition locked. An optional
[init script](../integrations/user-data/telstra-user) can expose its
`openwrt-user` directory at `/mnt/user` for root. This is separate from
the overlay and does not increase the space for installed packages.

**Back up p50 first.** Only use this with a trusted, healthy stock filesystem.
It makes the entire partition writable at the block level while running.
Ext4 can replay its journal and update metadata. The two systems share
free space, so leave room for stock updates. Stock resets can erase these
files. Do not combine this with fstab or other automounters for p50.

Use the script matching your system build. Earlier builds lack the storage marker.
For Linux 6.12, copy the script to `/etc/init.d/telstra-user` on the router.
Run these commands as root to try it for this boot:

```sh
chmod 755 /etc/init.d/telstra-user
/etc/init.d/telstra-user start && df -h /mnt/user
```

The service checks the board, the startup storage checks, the known p50
layout and ext4 type. It requires an empty mount point and a root-owned
mode 0700 directory on p50 (created if missing). It never formats p50.
If the checks fail, inspect the layout and mounts before proceeding.

Use `/etc/init.d/telstra-user enable` for subsequent boots. To undo, disable
the service, close files and run `/etc/init.d/telstra-user stop`. Check that
`blockdev --getro /dev/mmcblk0p50` prints 1. Stopping leaves the files intact.

## Mobile interface

In LuCI open Network → Interfaces → wan → Edit. Existing APN and roaming settings
continue to work. The Telstra protocol accepts the following UCI options.

| Option | Default | Values |
| --- | --- | --- |
| probe_target | empty | Optional numeric IPv4 or IPv6 address, checked only on the cellular interface after standard targets fail. Invalid or incompatible targets are ignored. |
| pdptype | ipv4v6 | ipv4, ipv6, ipv4v6 |
| auth | none | none, pap, chap |
| username, password | empty | Both required for PAP and CHAP, 1–63 printable ASCII characters each |

The carrier must support the requested family and authentication. Credentials
are stored in network configuration and passed as arguments to the vendor CLI.
`/etc/init.d/telstra-proc` mounts `/proc` with `hidepid=2` before the network
starts, so only root can see them in process listings. Keep backups private. IPv6 uses a dynamic wan_6 interface.
Check DNS separately on multi-WAN systems where another upstream may filter AAAA.

A repeated setup can reuse an unauthenticated call when the saved profile,
context, device and assigned addresses match and a mobile probe succeeds.
Explicit disconnects still end the call. Before the first successful probe
of a session, two silent checks trigger recovery only with carrier loss or
no usable address. Either family suffices for dual stack. Once a probe
succeeds, two idle checks with no replies trigger recovery even if the local
link stays up. Filtering that starts mid-session can cause one reconnect.
Choose an additional reachable IP in LuCI to avoid this on restricted networks.

Automatic band selection tracks successful probes separately and starts
over after each band switch. Six missed checks after success on preferred
bands restore all bands. An inconclusive preferred-band trial still rolls
back immediately. Three explicit
registration failures trigger recovery independently.
A busy MIPC channel does not count as lost registration.

### LTE carrier aggregation

The Cellular page shows the profile read from the modem. Factory is the
default, including when `network.wan.lte_ca` is absent. Extended skips the
regional combination filter, while keeping RF capability checks enabled.
It cannot guarantee any particular combination or speed. Changing profiles
can interrupt service briefly. Keep another way to reach the router.

Use the page or set `option lte_ca 'extended'` on the Telstra WAN interface
and reload the network. To undo it, choose Factory or remove the option
and reload. Check the actual setting with `telstra-ca` (no arguments).
The dialer applies the setting before dialing. If verification fails it
tries the factory profile and continues connecting. Check `logread` for
warnings. The read-only AT interface is unchanged.

After a crash or lockup, the kernel log of the last start is saved in
`/root/crash-logs` (newest three, readable by root only). Read one with
`zcat /root/crash-logs/1.gz`. After a software reset it is complete. After a
hardware watchdog reset, memory loses some bits and single characters are wrong.
A power cut erases it. Check it for addresses and names before you share it.

Run the offline tests with Python 3, a POSIX shell, a C compiler and Node.js.

```sh
python3 openwrt612/test_telstra.py
python3 integrations/5gmodem/test_radio.py
```

## Third-party add-ons

**luci-app-5gmodem** ([fildunsky/luci-app-5gmodem](https://github.com/fildunsky/luci-app-5gmodem)) has experimental
support for this port since 4.2.14 (Lite version). It is not part of this project and its code is not reviewed here.
The standard image does not include 5gmodem or the optional GNSS stack.
See the [integration notes](../integrations/5gmodem/README.md) for additional
controls. Turn off automatic band steering before manual edits. The add-on:

* adds its own package feed and signing key, so its future updates install from there and run their install scripts
  as root;
* changes the firewall (allows ICMPv6 from `fe80::1` on the mobile side) and dnsmasq (rebind exceptions);
* turns on its own health monitor. Its "healing" leaves the built-in modem's `wan` to this port's `telstra-monitor`, but
  can restart other interfaces (`wanb`, and Wi-Fi if Wi-Fi healing is on), and its failover changes default-route
  metrics;
* looks up the public IP through outside services (Yandex, ip-api) unless that is switched off
  (`uci set 5gmodem.@5gmodem[0].extip_enabled=0`).

`apk del` does not remove all of it: also delete `/etc/apk/keys/5gmodem.pem`, its line in
`/etc/apk/repositories.d/customfeeds.list`, `/etc/config/5gmodem` and `/etc/5gmodem`, and undo the firewall and
dnsmasq changes.

### Sharing a 5 GHz radio between an AP and an uplink

The MT7915 can negotiate a 160 MHz uplink while its local AP uses 80 MHz.
Both interfaces then share a radio running with two spatial streams.
If downloads on the local AP suffer, put `option sta_he80 '1'` in the
5 GHz `wifi-device` section of `/etc/config/wireless` and reboot.
The option is off by default.

At driver load, `telstra-wifi` looks for an enabled AP and station on
the same enabled 5 GHz radio configured for HE80 or VHT80. Only then
does it limit the station's HE capabilities to 80 MHz. AP and mesh
capabilities stay unchanged. This costs the station its 160 MHz HE
uplink in exchange for keeping the local AP on a four-chain radio.
It does not set the regulatory domain or restrict legacy VHT associations.

Check `cat /sys/module/mt7915e/parameters/sta_he80` for `Y` and verify
both channel widths with `iw dev`. Older modules lack this parameter
and keep the previous behavior. Reboot after changing the option, radio
width or combination of roles. A normal Wi-Fi reload keeps the module loaded.

### Flow offloading in LuCI

New kernel builds ship a signed `nft_flow_offload.ko` loaded at boot so the
standard **Network → Firewall** page can detect flow offloading. Loading the
module leaves firewall settings unchanged. Software offloading is disabled by
default because it caused UDP jitter on the cellular interface (`ccmni1`).
Optional [Ethernet PPE](../KERNEL_PORT.md#ethernet-ppe) hardware offloading
covers IPv4 TCP and UDP between the wired WAN and LAN ports. Wi-Fi WED stays off by default.

Published kernels through owrt18 have this feature built in. They can still
be used to build a rootfs, but LuCI may hide the selector. To switch to the
module, install the matching kernel and rootfs together as described below.

### Upgrading from a different kernel

The v2 archive requires the running kernel's ELF notes (including its build ID)
to match both the manifest and the new root filesystem. Keep `kernel.notes`
beside the Image and configuration from the same kernel build. An identical
Wi-Fi module alone cannot establish that built-in PPPoE and USB support match.
Older v1 systems reject v2 archives. Use the paired slot trial for the first
migration or any kernel change. Do not force a rootfs-only upgrade.

### Check a raw image pair before a slot A trial

Run from the repository root with Python 3 and `unsquashfs`. Use the original
single-digest `.sha256` files from the build. For a manually packed boot image,
save the SHA-256 printed by `make-boot.py` in the adjacent `.sha256` file.
Keep the kernel output directory with its matching `Image` and `modules/`.

```sh
python3 openwrt612/check-pair.py "$BOOT" "$ROOTFS" kernel-port/out/openwrt/kernel.notes
```

Use the raw 256 MiB image for `ROOTFS`. The upgrade archive has a separate
validation path. This offline check detects mixed builds even when both kernels
have the same version. It cannot authenticate the images or identify a connected
router. Verify the running slot from boot arguments, partition layout and recovery
image on the actual unit before writing. Slot priorities alone only describe
what the bootloader should try next.

## Boot messages with the stock LK loader

* Check `dmesg | grep KASLR` for `KASLR enabled`. The OpenWrt profile
  keeps the standard arm64 seed sources and honors `nokaslr`. On Meteor2,
  if neither the loader nor the CPU supplies a seed, the kernel calls the
  same secure firmware RNG as the MediaTek driver during early boot.
  It discards the first sample and rejects errors and repeated values.
  If this fails, Linux reports `KASLR disabled due to lack of seed`.
  OpenWrt's saved seed is loaded too late for this step.
* For the 6.12 OpenWrt build, use `make-boot.py --raw-aligned`.
  LK still decompresses to `0x40080000`. A single AArch64 branch skips
  1.5 MiB of padding to run the unchanged Image at `0x40200000`.
  The padding compresses with the kernel. This leaves 38.5 MiB for
  the kernel including BSS before pstore at `0x42880000`.
  The older `--raw` layout can still produce the arm64 warning
  `Kernel image misaligned at boot`. Switching layouts requires updating
  boot_a. A rootfs-only upgrade cannot change the entry point.

### Manual FG360 power control

After bootguard reports a successful boot, use `telstra-power status` (raw
CCCI state 4 means ready, 1 means gated). From a local LAN connection run
`telstra-power restart`, or use `telstra-power off` and later `telstra-power on`.
These commands interrupt mobile data. They ask the stock CCCI monitor to
transition the modem and leave the cooling service running. They do not
force voltages, change the boot configuration or guarantee electrical isolation.
The setting lasts until the next boot. Readiness is separate from network
registration. Check `ifstatus wan` after reconnection.

Use only with the matching kernel containing the DPMAIF MMIO dump fix.
Do not copy the commands to older firmware. Stopping the modem on an older
kernel can reboot the router.

### Ethernet port names on Meteor2

The four sockets labelled LAN 1 through LAN 4 are MT7531 ports 0 through 3.
Port 4 has no socket. Port 6 remains the CPU link to eth1. The separate
2.5 GbE socket is eth0. Upgrade the kernel/DTB and root filesystem together.
The previous five-port default bridge is migrated automatically. For custom
VLANs, bridge membership or per-port rules, translate the old lan0 through
lan3 to lan1 through lan4 respectively before switching over. The old lan4
was unused.
