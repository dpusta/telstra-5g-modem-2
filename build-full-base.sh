#!/bin/bash
# usage: build-full-base.sh <output root>: the base system + boot guard + rescue (hardware parts are added separately)
set -euo pipefail
R=$1; [ ! -e "$R" ] || { echo "$R already exists"; exit 1; }
cp -a /b/fin "$R"; cp -a /exp/full/files/. "$R/"; chown -R 0:0 "$R/etc/init.d/bootguard" "$R/lib/bootguard.sh" "$R/lib/rescue-start.sh" "$R/lib/rescue-run.sh" "$R/usr/sbin/bootguard-ok"
mv "$R/etc/preinit" "$R/etc/preinit.openwrt"; mv "$R/etc/preinit.guard" "$R/etc/preinit"; chmod 755 "$R/etc/preinit" "$R/etc/preinit.openwrt"
ln -s ../init.d/bootguard "$R/etc/rc.d/S99bootguard"
# the system must never look for or mount other storage
for f in "$R"/etc/hotplug.d/block/* "$R"/etc/rc.d/*fstab; do [ -e "$f" ] || [ -L "$f" ] && unlink "$f"; done
sh -n "$R/etc/preinit"; echo "base ready: $(du -sm "$R" | cut -f1) MiB"
