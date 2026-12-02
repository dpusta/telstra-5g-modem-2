#!/bin/sh
# Runs on the ORIGINAL system. Adds the one-time cold-start test. Writes ONLY /coldtest/ and one start script, both in the settings storage.
# usage: cold-install.sh   (the files must be in /tmp/cold; nothing starts until the next restart)
export PATH=/usr/sbin:/usr/bin:/sbin:/bin
made=""
undo() {
	echo "STOPPED: $*"
	if [ -n "$made" ]; then
		rm -f /etc/rc.d/S000zcoldtest /etc/rc.d/.coldtest.tmp
		rm -f /coldtest/armed /coldtest/system.tgz /coldtest/ram-switch.sh /coldtest/ramtest.pub /coldtest/params /coldtest/SHA256SUMS
		rmdir /coldtest 2>/dev/null; sync
	fi
	if [ -e /coldtest ] || [ -e /etc/rc.d/S000zcoldtest ] || [ -e /etc/rc.d/.coldtest.tmp ]; then echo "PROBLEM: something is left, run cold-remove.sh"; else echo "nothing is left"; fi
	exit 1
}
for f in /coldtest /etc/rc.d/S000zcoldtest /etc/rc.d/.coldtest.tmp /overlay/upper/coldtest /overlay/upper/etc/rc.d/S000zcoldtest /rom/etc/rc.d/S000zcoldtest; do
	if [ -e "$f" ] || [ -L "$f" ]; then echo "STOPPED: $f already exists; nothing was changed"; exit 1; fi
done
order() { ls /etc/rc.d | grep '^S' | LC_ALL=C sort | grep -A1 '^S000mount_all$' | tail -n 1; }
[ "$(order)" = S001nvram_daemon ] || undo "the start order is not the expected one"
set -- $(awk '$2=="/overlay"{d=$1; t=$3; o=$4} END{print d, t, o}' /proc/mounts)
[ "$2" = ext4 ] || undo "the settings storage is not ext4"
case ",$3," in *,rw,*) ;; *) undo "the settings storage is read-only";; esac
[ "$(cat "/sys/fs/ext4/${1##*/}/errors_count")" = 0 ] || undo "the settings storage reports errors"
[ "$(df -k /overlay | awk 'END{print $4}')" -ge 60000 ] || undo "not enough free space"
[ "$(wc -l < /tmp/cold/SHA256SUMS)" = 4 ] && (cd /tmp/cold && sha256sum -c SHA256SUMS > /dev/null 2>&1) || undo "the files in memory are damaged"
sh -n /tmp/cold/S000zcoldtest && sh -n /tmp/cold/ram-switch.sh || undo "a script is damaged"
HS=$(cat /tmp/cold/hook.sum); [ "${#HS}" = 64 ] && [ "$(sha256sum /tmp/cold/S000zcoldtest | cut -d' ' -f1)" = "$HS" ] || undo "the start script is damaged"
made=1; mkdir /coldtest && chmod 700 /coldtest || undo "could not create the folder"
for f in system.tgz ram-switch.sh ramtest.pub params SHA256SUMS; do cp "/tmp/cold/$f" "/coldtest/$f" || undo "could not copy $f"; done
sync; echo 3 > /proc/sys/vm/drop_caches
(cd /coldtest && sha256sum -c SHA256SUMS > /dev/null 2>&1) || undo "the stored files are damaged"
# the start script comes last and appears in one step; without the file "armed" it only removes itself
cp /tmp/cold/S000zcoldtest /etc/rc.d/.coldtest.tmp && chmod 755 /etc/rc.d/.coldtest.tmp && sync || undo "could not copy the start script"
mv /etc/rc.d/.coldtest.tmp /etc/rc.d/S000zcoldtest && echo armed > /coldtest/armed && sync || undo "could not switch it on"
echo 3 > /proc/sys/vm/drop_caches
[ "$(sha256sum /etc/rc.d/S000zcoldtest | cut -d' ' -f1)" = "$HS" ] && [ -x /etc/rc.d/S000zcoldtest ] && [ -f /coldtest/armed ] || undo "the last check failed"
[ "$(order)" = S000zcoldtest ] || undo "the start order is wrong"
echo "INSTALLED: the test starts at the next restart. Written: /coldtest ($(du -sk /coldtest | cut -f1) KiB) and /etc/rc.d/S000zcoldtest"
