#!/bin/bash
# usage: make-tgz.sh <root folder> <output.tgz>
set -euo pipefail
X=$(mktemp -d); cp -a "$1/." $X/; mkdir -p $X/ram $X/proc $X/sys $X/dev $X/tmp
# this system must never look for or mount storage
rm -rf $X/etc/hotplug.d/block; rm -f $X/etc/rc.d/*fstab
install -m 755 /exp/ram/upgraded $X/sbin/upgraded; install -m 644 /exp/ram/pivot.sh $X/ram/; install -m 644 ${START_SH:-/exp/ram/start.sh} $X/ram/start.sh
tar --owner=0 --group=0 --numeric-owner -C $X -czf "$2" .; rm -rf $X; ls -la "$2" | awk '{print $5" bytes"}'; sha256sum "$2" | cut -d' ' -f1
