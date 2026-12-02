#!/bin/bash
cd /b/vm; pkill -x qemu-system-aar 2>/dev/null; sleep 1; cp disk.img dbg-disk.img
timeout 55 qemu-system-aarch64 -machine virt,gic-version=3 -cpu cortex-a55 -smp 4 -m 1024 -nographic -kernel /exp/test-kernel/Image-4.19.190-TEST-ONLY \
 -append "init=/etc/preinit root=/dev/vda1 rootwait console=ttyAMA0 ignore_loglevel printk.devkmsg=on init_debug=4" \
 -drive file=dbg-disk.img,format=raw,if=none,id=d -device virtio-blk-pci,drive=d -nic none > dbg.log 2>&1 </dev/null
tr -d '\r' < dbg.log > dbg.txt; echo "log lines: $(wc -l < dbg.txt)"
echo "##### from 'early' onward (device messages left out)"; sed -n '/procd: - early -/,$p' dbg.txt | grep -vE 'hotplug|rule_handle|Command: |Message:|\{\{|trigger|SUBSYSTEM|DEVPATH|MODALIAS|^ ' | head -50
echo "##### last 12 lines"; tail -12 dbg.txt
echo "##### errors and ubus/cgroup messages"; grep -iE 'ubus|cgroup|fail|not permitted|No such|not implemented|denied|instance' dbg.txt | sed -E 's/\[ *[0-9.]+\] //' | sort | uniq -c | sort -rn | head -24
echo "##### what procd uses to start services"; strings -a /b/fin/sbin/procd | grep -E '^/(sbin|usr|var|tmp|sys|proc)/|pidfd|clone3|close_range|cgroup|ubus\.sock|seccomp|memfd|signalfd' | sort -u | head -40
echo "##### library calls procd/ubusd/libubox import"; python3 -I - <<'PY'
import struct
def U(f):
    d=open(f,"rb").read(); ph,=struct.unpack_from("<Q",d,32); es,n=struct.unpack_from("<HH",d,54); L=[];dy=None
    for i in range(n):
        t,fl,o,va,pa,fs,ms,al=struct.unpack_from("<IIQQQQQQ",d,ph+i*es)
        if t==1:L.append((va,o,fs))
        if t==2:dy=(o,fs)
    off=lambda v: next(o+v-a for a,o,s in L if a<=v<a+s); D={}
    for p in range(dy[0],dy[0]+dy[1],16):
        t,v=struct.unpack_from("<QQ",d,p)
        if t==0:break
        D.setdefault(t,v)
    so,sy=off(D[5]),off(D[6]);r=set()
    for p in range(sy+24,so,24):
        nm,inf,ot,sh=struct.unpack_from("<IBBH",d,p)
        if nm and nm<D[10] and sh==0: r.add(d[so+nm:d.index(b"\0",so+nm)].decode("latin1"))
    return r
import glob
for f in ["/b/fin/sbin/procd","/b/fin/sbin/ubusd"]+glob.glob("/b/fin/lib/libubox.so.*")+glob.glob("/b/fin/lib/libubus.so.*"):
    u=U(f); print(f.split("/")[-1],sorted(x for x in u if any(k in x for k in("clone","unshare","setns","pidfd","syscall","epoll","accept4","memfd","mount","prctl","cgroup","vfork","posix_spawn","setres","setgroups","initgroups","capset","timerfd","eventfd","signalfd"))))
PY
