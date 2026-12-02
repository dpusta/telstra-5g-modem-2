#!/bin/sh
# Runs on the ORIGINAL system. Removes everything the cold-start test may have left. Safe to run at any time.
export PATH=/usr/sbin:/usr/bin:/sbin:/bin
rm -f /etc/rc.d/S000zcoldtest /etc/rc.d/.coldtest.tmp; sync
rm -f /coldtest/armed /coldtest/system.tgz /coldtest/ram-switch.sh /coldtest/ramtest.pub /coldtest/params /coldtest/SHA256SUMS
[ -d /coldtest ] && rmdir /coldtest
sync; echo 3 > /proc/sys/vm/drop_caches
for f in /coldtest /etc/rc.d/S000zcoldtest /etc/rc.d/.coldtest.tmp /overlay/upper/coldtest /overlay/upper/etc/rc.d/S000zcoldtest /overlay/upper/etc/rc.d/.coldtest.tmp; do
	if [ -e "$f" ] || [ -L "$f" ]; then echo "PROBLEM: $f is still there"; exit 1; fi
done
echo "REMOVED: nothing from the cold-start test is left in storage"
