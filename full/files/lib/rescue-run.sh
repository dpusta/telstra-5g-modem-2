# Process 1 in the rescue system (memory is now the real root): disconnect and lock storage, then start normally
export PATH=/usr/sbin:/usr/bin:/sbin:/bin
mount -t sysfs sysfs /sys; mount -t tmpfs -o mode=755 tmpfs /dev
mknod -m 666 /dev/null c 1 3; mknod /dev/kmsg c 1 11; exec < /dev/null > /dev/kmsg 2>&1
for i in 1 2; do awk '$2 ~ /^\/oldroot/{print $2}' /proc/mounts | sort -r | while read -r m; do umount "$m" 2>/dev/null; done; done
grep -q ' /oldroot' /proc/mounts && umount -l /oldroot
bad=0; c=0; mkdir /dev/lock
for d in /sys/class/block/*; do
	n=${d##*/}; case "$n" in ram*|zram*) continue;; loop*) [ "$(cat "$d/size")" = 0 ] && continue;; esac
	IFS=: read -r ma mi < "$d/dev"; mknod "/dev/lock/$n" b "$ma" "$mi"; blockdev --setro "/dev/lock/$n"
	[ "$(blockdev --getro "/dev/lock/$n")" = 1 ] && c=$((c + 1)) || bad=$((bad + 1))
done
rm -rf /dev/lock
echo "rescue: $c storage devices locked, $bad not locked; starting (wired network and SSH only)"
export INITRAMFS=1
exec /sbin/init
