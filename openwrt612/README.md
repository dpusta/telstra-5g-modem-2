# Clean OpenWrt 25.12.6 on Linux 6.12 (slot A)

The user's request (2026-12-04): a clean OpenWrt with only our own tools (Cellular page etc.), no settings carried over
(configured from scratch), flashed to slot A; image 8 stays in slot B.

* Kernel: `kernel-port`, `PROFILE=openwrt` (netboot hardware set + squashfs/overlay + `nftables` / Software Flow Offload,
  `fq_codel`/CAKE/HTB/IFB/BBR, built-in 802.1Q, WireGuard + NEON ChaCha20/Poly1305, hardening + `MODULE_SIG_FORCE=y`; no
  built-in bring-up system; `root=/dev/mmcblk0p28` via the DT bootargs). Signed like the test images.
* System: `openwrt612/build-mac.sh <image 8 root OR raw telstra-image8-PRIVATE.img> <n>` → `out/telstra-owrt612-<n>-PRIVATE.img` (256 MiB raw for
  rootfs_a) + `out/telstra-owrt612-<n>-upgrade-PRIVATE.bin` (LuCI/sysupgrade archive). Official signed OpenWrt 25.12.6
  packages (`firewall4`, `nftables-json`, `miniupnpd-nftables`, `procd-seccomp`, `procd-ujail`, `wireguard-tools`,
  `luci-proto-wireguard`, `tc-tiny`, `wpad`, `wifi-scripts`, `iw`, `iwinfo`, `wireless-regdb`), image 8's finalize/boot
  guard/rescue, image 8's tools as shipped (modem programs, Cellular page, telstra-at/-gpio, telstra-data/-modem/-antenna),
  and the 6.12 parts in `openwrt612/files/`:
  * `02_network`: model name (`Telstra 5G Modem 2 (Arcadyan AW1000 Ultra)`), LAN = lan0-lan4, `wanb` = eth0 (WAN socket, DHCP, metric 20); `wan` = 5G (proto telstra, metric 10)
  * `91-telstra-mac`: the router's own MACs (nvcfg lan_mac → br-lan, wan_mac → eth0)
  * `93-telstra-firewall`: keeps Software Flow Offload disabled by default (avoids raw-IP `ccmni1` UDP gaming jitter; toggleable in LuCI)
  * `99-telstra-hardening.conf`: `vm.mmap_rnd_bits=24`, `BBR`, 4 MiB socket buffers, `netdev_max_backlog=4096`
  * `telstra-tune` + `etc/hotplug.d/net/99-telstra-tune`: pins 5G `DPMAIF_AP`/`CCIF_AP_DATA` IRQs to CPU 1, sets RPS (`ccmni1` → CPU 2 single-core to avoid UDP reordering, `phy0-ap0` → CPU 2, `phy1-ap0` → CPU 3, `eth1` left on CPU 0), and attaches `fq_codel` on `ccmni1` (`CAKE` + `tc-tiny` stay built in for optional bandwidth-capped SQM)
  * `telstra-wifi`: calibration copies to /tmp/telstra-fw, then signed mt7915e; OpenWrt's own Wi-Fi config (LuCI), off on first start
  * `telstra.sh`: IPv6 via a DHCPv6 child (`wan_6`, extendprefix: the /64 goes to the LAN)
  * `telstra-bandsteer` (off by default; switched on the Cellular page, `network.wan.band_steer`): prefers the LTE bands above 1 GHz
    (evening congestion on B8/B20/B28 shows up as lag spikes even on an idle link), falls back to all bands after 3 minutes
    without internet or 3 laggy checks (never for lag while the connection is in use), retries the preferred bands every
    30 minutes when the connection is quiet; needs `fping`; decisions in `logread -e bandsteer`
  * `telstra-monitor`: + data-path check; `telstra-leds`: mac80211 + LIGHT toggle (45 s AT signal poll); `telstra-buttons`: gpio-keys →
    /etc/rc.button (reset: short = restart, 5 s = factory reset; lights; wps)
  * `telstra-kernel-612.apk` (built by `openwrt612/make-stub-apk.sh`): stand-in for built-in nftables/SQM/WireGuard/802.1Q kmods (verified against kernel config)
  * `lib/upgrade/platform.sh`: 6.12 slot-A sysupgrade handler (`telstra-meteor2-612-p28-v1`), writes only `rootfs_a`, verifies exact `mt7915e.ko` match with the running kernel (kernel updates still go through `slotA-trial-mac.sh`)
* Flash (kernel + rootfs): `upgrade/slotA-trial-mac.sh` from slot B (`kernel`, `prepare`, `TRIES=1 trial`, `commit`), or `owrt` from the 6.12 test system.

## Third-party add-ons

**luci-app-5gmodem** ([fildunsky/luci-app-5gmodem](https://github.com/fildunsky/luci-app-5gmodem)) has experimental
support for this port since 4.2.14 (Lite version). It is not part of this project and its code is not reviewed here.
Tested with 4.2.14 on a 6.12 router: detection, the dashboard and reconnect work. SMS, USSD and GPS do not (the port
does not expose them), and the LTE band list is read-only while band steering is on. Before installing, know that it:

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
