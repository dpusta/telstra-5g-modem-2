# Experimental Meteor2 GNSS build

This is an opt-in laboratory build. The standard image does not start GNSS.
Use a disposable kernel tree prepared with the OpenWrt profile and a fresh
copy of the FG360 SDK. Run build.sh from the prepared 6.12.122 tree with
SDK_MTK pointing to release_sdk/mtk and OUTPUT pointing outside the source
tree. Both input trees are patched in place. TRACE=1 enables power-stage
diagnostics. Use the same kernel build and signing key for all modules.
Never unload conninfra or gps_drv. Reboot before trying a new module pair.

The files directory contains the service and loader only. The receiver
requires the matching factory mnld, libgnsshal and runtime libraries. These
are not redistributed. The receiver service manages vcn18 on demand.
Stop the receiver before releasing its supplies. Do not autoload it.

The GPS startup sequence must wait for a valid CONN hardware version
before the first BGF enable write. Earlier accesses can return 0xdeadfeed.
A readable CONN version and two BGF acknowledgements are necessary but
do not establish a fix. Check for fresh NMEA output and satellite status.
Do not include raw locations in test logs.

## Record the chip link

`TAP=1` adds a recorder to `gps_drv`. `/dev/gpstap` (root only, one reader at
a time) then returns every byte that crosses `/dev/gpsdl0` and `/dev/gpsdl1`,
in both directions, with time and sequence number. Start it before the
receiver to include the chip start:

```sh
cat /dev/gpstap > /tmp/gps.tap     # on the router, Ctrl-C stops
kernel-port/gnss/tapdecode.py --raw --hex gps.tap
```

Recordings contain the position of the router and vendor code. Do not
publish them. Do not use `TAP=1` for normal images.

## Build a matched image pair

Use absolute paths to private directories outside this checkout. From the
prepared Linux tree, run `bash "$REPO/kernel-port/gnss/build.sh"` with
`SDK_MTK` and `OUTPUT` exported. Set `REPO` to this repository.
The output includes the OpenWrt DTB, Image, kernel.notes, signed Wi-Fi
and GNSS modules and both SHA-256 manifests. Keep them together.

Set `RUNTIME` to a private directory containing executable `mnld` plus
`lib/libgnsshal.so` and its runtime dependencies from the factory system.
Build the receiver here with the OpenWrt AArch64 musl toolchain on PATH
and STAGING_DIR set to its staging directory:

```sh
cd "$REPO"
aarch64-openwrt-linux-musl-gcc -Os -s -Wl,-z,max-page-size=4096 \
  -o "$RUNTIME/receiver" kernel-port/gnss/fg360-gnss.c -ldl -pthread
```

Use only these files and libraries, without settings or location data.
From the repository root, follow the normal boot packing instructions
with `$OUTPUT` in place of `kernel-port/out/openwrt` throughout.
Then build and check the matching rootfs:

```sh
KERNEL_OUT="$OUTPUT" GNSS_RUNTIME="$RUNTIME" bash openwrt612/build-mac.sh out/telstra-image8-PRIVATE.img 23
python3 openwrt612/check-pair.py "$BOOT" out/telstra-owrt612-23-PRIVATE.img "$OUTPUT/kernel.notes"
```

Here `BOOT` is the freshly packed GNSS boot image with its adjacent
`.sha256` file. Omit both overrides for a standard build.
Only fg360-gnss-driver starts automatically. The loader waits for bootguard.ok before
binding either driver. The receiver service takes and releases the supply on
demand. For 5gmodem builds that use stat for GPS timestamps, apply
integrations/5gmodem/gps-mtime.patch in the application's script directory
if the firmware only provides the BusyBox date applet.

### Checking startup

After bootguard confirms the boot, check the platform driver and both nodes.

```sh
ls -l /sys/bus/platform/devices/18000000.gps/driver /dev/gpsdl0 /dev/gps_emi
ubus call service list '{"name":"fg360-gnss-driver"}'
```

The loader is a one-shot service. An exit code of zero means that the
driver has prepared the devices. The receiver stays off until requested.
The module can register gpsdl0 before the platform device has probed.
If gps_emi stays missing and waiting_for_supplier is 1, check the DTB.
The stock Vcore regulator phandle is local to the stock tree. On this port
the board DVFSRC driver manages Vcore and exports no regulator for GPS.
Rebuild the DTB and modules together when upgrading the GNSS option.
