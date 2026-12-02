# Notes on the stock firmware

These routers are widely resold (often as "unlocked" units) with a modified version of the Fibocom/Arcadyan OpenWrt
19.07.7 system. The notes below describe one such unit's firmware, from an offline audit of its read-only system and
settings. They are not a complete security review: most compiled programs, the drivers, the bootloaders and the modem
firmware were not audited, and nothing here proves a unit clean or compromised.

* **Kernel modification:** the kernel refuses to start unless `/bin/modem_status` exists (FINDINGS §4), and runs an RSA
  activation check against `proinfo` (FINDINGS §5). `modem_status` and three other packed programs (`modem_webapi`,
  `tailscaled`, `xray`) contain the string `HNXYWIFI` where a packer marker would normally be.
* **Open root telnet:** `/etc/init.d/telnetd` is enabled at start and runs `telnetd -F -l /bin/ash`, i.e. a root shell
  **without a password** on TCP port 23 for anyone on the local network.
* **Third-party software in the system:** proxy/tunnel packages (OpenClash, PassWall, PassWall2, SSR-Plus, xray,
  hysteria, kcptun), WireGuard, a Tailscale client with LuCI app (its service comes back after a factory reset because
  it is in the read-only system), `3ginfo-lite` with pages to change the IMEI and send raw AT commands, SMS forwarding,
  `adbd` on USB. Installed does not mean enabled.
* **Remote update hooks:** `/etc/init.d/arc_antenna_switch` contains download settings for a script on a public
  GitHub account (`HNXYWIFI/test4`, `back.sh`, hourly, with a cut-off date); its `start()` did not use them in the
  version audited, and the referenced script only wrote a test file when checked. `dfota`/`fibo_dfota_patch` can run an
  updater from `/data/delta.zip`; `1restore` unpacks `/data/sysupgrade.tgz` over the system if present.
* **Other management:** the Fibocom FWA framework, `modem_watchdog` (reboots after failed
  modem checks), `mtk webcmd` (runs commands from LuCI).
* **Dangerous stock tools:** `/sbin/firstboot_full` zeroes the IMEI/calibration partition; the stock A/B
  `sysupgrade` copies bootloaders, TEE and modem images to the other slot and rewrites `misc`; `S000mount_all` can format
  calibration partitions on errors.
* **Antenna switch:** the stock switch script cannot work on this kernel (FINDINGS §7); stock units listen on the
  external antenna sockets whatever the switch says.

The safest response, and the reason for this project: replace the whole userspace with official OpenWrt plus a small,
readable set of scripts, and run only the handful of vendor programs the modem needs, isolated in `/opt/telstra`.
