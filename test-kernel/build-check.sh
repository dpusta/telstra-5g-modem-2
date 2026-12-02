#!/bin/bash
# TEST-ONLY kernel for QEMU (never flash this), with the same start check as the router's kernel (a missing /bin/modem_status means restart): Linux 4.19.190 with the router kernel's main limits.
set -euo pipefail
export DEBIAN_FRONTEND=noninteractive
apt-get update -qq >/dev/null; apt-get install -y -qq build-essential gcc-11 bc bison flex libssl-dev libelf-dev python3 curl xz-utils ca-certificates kmod >/dev/null
mkdir -p /k && cd /k; V=4.19.190; BASE=https://cdn.kernel.org/pub/linux/kernel/v4.x
curl -fsSL "$BASE/linux-$V.tar.xz" -o "linux-$V.tar.xz"; curl -fsSL "$BASE/sha256sums.asc" -o sums
W=$(awk -v f="linux-$V.tar.xz" '$2==f{print $1}' sums); [ -n "$W" ] && [ "$W" = "$(sha256sum "linux-$V.tar.xz" | cut -d' ' -f1)" ] && echo "kernel source checksum OK" || { echo "checksum MISMATCH"; exit 1; }
tar -xf "linux-$V.tar.xz"; cd "linux-$V"
python3 -I - <<'PATCH'
f="init/do_mounts.c"; s=open(f).read()
a='\tksys_chroot(".");\n}'
assert s.count(a)==1, "unexpected source"
s=s.replace(a,'\tksys_chroot(".");\n\t/* the same check as in the router kernel: exists, or an immediate restart */\n\tif (do_faccessat(AT_FDCWD, "/bin/modem_status", 0)) {\n\t\tpr_emerg("VMCHECK: /bin/modem_status is missing, restarting\\n");\n\t\temergency_restart();\n\t\twhile (1)\n\t\t\tcpu_relax();\n\t}\n\tpr_info("VMCHECK: /bin/modem_status exists\\n");\n}')
if "linux/reboot.h" not in s: s=s.replace("#include <linux/module.h>","#include <linux/module.h>\n#include <linux/reboot.h>",1)
open(f,"w").write(s); print("the start check was added to prepare_namespace")
PATCH
grep -n -B3 -A12 'the same check as in the router kernel' init/do_mounts.c
M='make ARCH=arm64 CC=gcc-11 HOSTCC=gcc-11'; $M -s defconfig
c(){ ./scripts/config "$@"; }
c -e EXPERT -e BPF_SYSCALL -d KEXEC -d KEXEC_FILE -d PREEMPT -d PREEMPT_VOLUNTARY -e PREEMPT_NONE -d HZ_250 -e HZ_100 --set-val HZ 100
for o in SQUASHFS SQUASHFS_XZ OVERLAY_FS EXT4_FS BLK_DEV_LOOP TMPFS VIRTIO VIRTIO_BLK VIRTIO_NET VIRTIO_PCI VIRTIO_MMIO PCI_HOST_GENERIC SERIAL_AMBA_PL011 SERIAL_AMBA_PL011_CONSOLE \
 IP_ADVANCED_ROUTER IP_MULTIPLE_TABLES IPV6 IPV6_MULTIPLE_TABLES BRIDGE VLAN_8021Q DUMMY TUN PACKET UNIX NET_SCHED NET_SCH_FQ_CODEL NET_SCH_HTB CGROUPS MEMCG CGROUP_PIDS IKCONFIG IKCONFIG_PROC UEVENT_HELPER \
 NETFILTER NETFILTER_ADVANCED NF_CONNTRACK NF_NAT NF_CONNTRACK_IPV4 NF_CONNTRACK_IPV6 NF_NAT_IPV4 NF_NAT_IPV6 NETFILTER_XTABLES IP_NF_IPTABLES IP_NF_FILTER IP_NF_NAT IP_NF_MANGLE IP_NF_RAW IP_NF_TARGET_MASQUERADE IP_NF_TARGET_REJECT \
 IP6_NF_IPTABLES IP6_NF_FILTER IP6_NF_MANGLE IP6_NF_NAT IP6_NF_TARGET_REJECT IP6_NF_TARGET_MASQUERADE NETFILTER_XT_MARK NETFILTER_XT_NAT NETFILTER_XT_TARGET_REDIRECT NETFILTER_XT_TARGET_TCPMSS NETFILTER_XT_TARGET_LOG NETFILTER_XT_TARGET_CT \
 NETFILTER_XT_MATCH_CONNTRACK NETFILTER_XT_MATCH_COMMENT NETFILTER_XT_MATCH_LIMIT NETFILTER_XT_MATCH_MULTIPORT NETFILTER_XT_MATCH_MAC NETFILTER_XT_MATCH_STATE NETFILTER_XT_MATCH_TIME NETFILTER_XT_MATCH_MARK; do c -e $o; done
for o in NAMESPACES SECCOMP NF_TABLES DEVTMPFS FHANDLE TMPFS_XATTR TMPFS_POSIX_ACL CGROUP_BPF SQUASHFS_XATTR NET_DSA DEBUG_INFO NET_SCH_CAKE WIREGUARD DRM SOUND USB_SUPPORT WLAN MEDIA_SUPPORT; do c -d $o; done
c -e WATCHDOG -e I6300ESB_WDT -e MAGIC_SYSRQ   # virtual watchdog, to test the handover
c -e MTD -e MTD_UBI   # the router's kernel has UBI; its original 'block' program crashes without /sys/class/ubi
c --set-str UEVENT_HELPER_PATH /sbin/hotplug --set-str LOCALVERSION "" -d LOCALVERSION_AUTO
$M -s olddefconfig
echo "##### limits that matter (router has all of these off)"; grep -E '^(# )?CONFIG_(NAMESPACES|SECCOMP|NF_TABLES|DEVTMPFS|FHANDLE|TMPFS_XATTR|TMPFS_POSIX_ACL|CGROUP_BPF|SQUASHFS_XATTR)[ =]' .config || true
bad=0
for o in NAMESPACES SECCOMP NF_TABLES DEVTMPFS FHANDLE TMPFS_XATTR TMPFS_POSIX_ACL CGROUP_BPF SQUASHFS_XATTR KEXEC PREEMPT; do grep -q "^CONFIG_$o=" .config && { echo "LIMIT NOT APPLIED: $o"; bad=1; }; done
for o in MTD_UBI I6300ESB_WDT MAGIC_SYSRQ SQUASHFS_XZ OVERLAY_FS EXT4_FS VIRTIO_BLK VIRTIO_NET UEVENT_HELPER BPF_SYSCALL NF_CONNTRACK NF_NAT_IPV4 IP_NF_IPTABLES IP_NF_NAT IP_NF_FILTER IP6_NF_FILTER IP_NF_TARGET_MASQUERADE NETFILTER_XT_MATCH_CONNTRACK NETFILTER_XT_MATCH_COMMENT BRIDGE VLAN_8021Q; do grep -q "^CONFIG_$o=y" .config || { echo "REQUIRED FEATURE MISSING: $o"; bad=1; }; done
grep -q '^CONFIG_HZ=100' .config || { echo "HZ is not 100"; bad=1; }
[ "$bad" = 0 ] && echo "ALL CHECKED LIMITS AND FEATURES MATCH" || { echo "STOPPED: settings do not match"; exit 1; }
echo "##### needed features"; for o in SQUASHFS_XZ OVERLAY_FS EXT4_FS VIRTIO_BLK VIRTIO_NET UEVENT_HELPER NF_CONNTRACK NF_NAT_IPV4 IP_NF_IPTABLES IP_NF_NAT IP_NF_FILTER IP6_NF_FILTER IP_NF_TARGET_MASQUERADE NETFILTER_XT_MATCH_CONNTRACK NETFILTER_XT_MATCH_COMMENT BRIDGE VLAN_8021Q; do grep -E "^CONFIG_$o=" .config || echo "MISSING $o"; done | tr '\n' ' '; echo
$M -j"$(nproc)" Image > /k/build.log 2>&1 || { tail -30 /k/build.log; echo "KERNEL BUILD FAILED"; exit 1; }
cp arch/arm64/boot/Image /out/Image-4.19.190-TEST-CHECK-ONLY
ls -la /out/Image-4.19.190-TEST-CHECK-ONLY; sha256sum /out/Image-4.19.190-TEST-CHECK-ONLY; echo "TEST KERNEL BUILD FINISHED"
