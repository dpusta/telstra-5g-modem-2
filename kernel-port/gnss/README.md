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
are not redistributed. The vcn18 module is for supervised power tests only.
Stop the receiver before releasing its supplies. Do not autoload it.

The GPS startup sequence must wait for a valid CONN hardware version
before the first BGF enable write. Earlier accesses can return 0xdeadfeed.
A readable CONN version and two BGF acknowledgements are necessary but
do not establish a fix. Check for fresh NMEA output and satellite status.
Do not include raw locations in test logs.

Install the matching signed conninfra.ko and gps_drv.ko under /lib/modules/6.12.122
and power/vcn18.ko under /opt/fg360-gnss. Install the service files in files/
and enable only fg360-gnss-driver. The loader waits for bootguard.ok before
binding either driver. The receiver service takes and releases the supply on
demand. For 5gmodem builds that use stat for GPS timestamps, apply
integrations/5gmodem/gps-mtime.patch in the application's script directory
if the firmware only provides the BusyBox date applet.
