# Process 1, real root: swap the old system for the memory system
N=/tmp/ramsys; bb() { $N/lib/libc.so --library-path $N/lib $N/bin/busybox "$@"; }
fail() { echo "ramsys: $*; restarting"; echo u > /proc/sysrq-trigger; bb sleep 2; echo b > /proc/sysrq-trigger; bb sleep 30; }
cd $N || fail "no memory system"
bb umount $N/proc; bb mkdir -p $N/oldroot
bb mount -o move /proc $N/proc || fail "could not move proc"
bb pivot_root . oldroot || { bb mount -t proc proc /proc; fail "could not swap roots"; }
cd /; exec /bin/busybox chroot . /bin/busybox ash /ram/start.sh
