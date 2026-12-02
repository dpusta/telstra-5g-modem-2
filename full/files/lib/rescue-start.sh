# Sourced by the boot guard as process 1. Copies the clean system into memory, locks all storage and starts it.
# Uses no saved settings, Wi-Fi, modem, vendor programs or drivers. Returns only if preparing it failed.
rescue() {
	N=/tmp/rescue; mkdir -p $N && mount -t tmpfs -o mode=755,size=200M rescue $N || return 1
	for d in bin sbin lib usr etc www root; do cp -a /$d $N/ || return 1; done
	[ -e /lib64 ] && cp -a /lib64 $N/
	[ -d $N/lib/modules ] && mv $N/lib/modules $N/unused-modules
	mkdir -p $N/proc $N/sys $N/dev $N/tmp $N/mnt $N/overlay $N/rom $N/oldroot; ln -sf tmp $N/var
	# only these services start
	for l in $N/etc/rc.d/S*; do
		case "${l##*S[0-9][0-9]}" in boot|system|sysctl|log|rpcd|network|firewall|dropbear|dnsmasq|odhcpd|done|urngd) ;; *) rm -f "$l";; esac
	done
	[ -d /etc/rescue ] && cp -a /etc/rescue/. $N/etc/
	echo rescue > $N/etc/telstra-mode
	[ -x $N/sbin/init ] && [ -x $N/bin/busybox ] && chroot $N /bin/busybox true || return 1
	mount -o move /proc $N/proc || return 1
	cd $N && pivot_root . oldroot || { mount -o move $N/proc /proc; return 1; }
	exec chroot . /bin/busybox ash /lib/rescue-run.sh
}
rescue
