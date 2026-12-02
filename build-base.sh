#!/bin/bash
# Build the plain OpenWrt 25.12.6 system (no router drivers or vendor programs yet). Runs inside telstra-exp-c.
set -euo pipefail
T=/b/tools; N=/b/new; rm -rf $T/tmp/new $T/tmp/stub $N; mkdir -p $T/tmp/new $T/tmp/stub
APK="chroot $T /usr/bin/apk --root /tmp/new --arch aarch64_cortex-a53 --keys-dir /etc/apk/keys --repositories-file /tmp/repos"
# 1) kernel-driver claims: every listed driver must exist in the router's own module folder (or be built in)
M=/b/root/lib/modules/4.19.190
for m in x_tables ip_tables iptable_filter iptable_mangle ip6_tables ip6table_filter ip6table_mangle iptable_nat ip6table_nat nf_conntrack nfnetlink nf_conntrack_netlink nf_nat nf_nat_ipv4 nf_nat_ipv6 nf_defrag_ipv4 nf_defrag_ipv6 xt_conntrack xt_state xt_nat xt_tcpudp xt_limit xt_mac xt_comment xt_multiport xt_mark xt_time xt_LOG xt_TCPMSS ipt_REJECT ip6t_REJECT ipt_MASQUERADE xt_REDIRECT xt_CT nf_reject_ipv4 nf_reject_ipv6 nf_log_ipv4; do
  [ -e $M/$m.ko ] || grep -qx "kernel/.*/$m.ko" $M/modules.builtin 2>/dev/null || { echo "MISSING ROUTER DRIVER: $m"; miss=1; }
done
[ -z "${miss:-}" ] && echo "router has every firewall driver we claim" || exit 1
cp /exp/work/telstra-vendor-kernel.apk $T/tmp/telstra-vendor-kernel.apk
$APK add --initdb --no-network --allow-untrusted /tmp/telstra-vendor-kernel.apk 2>&1 | tail -1
# 2) official, signature-checked packages only
P="base-files busybox procd netifd fstools block-mount ubox ubus ubusd uci logd mtd urngd dropbear ca-bundle apk-mbedtls uclient-fetch libustream-mbedtls dnsmasq firewall iptables-zz-legacy ip6tables-zz-legacy odhcp6c odhcpd-ipv6only uhttpd uhttpd-mod-ubus luci-light luci-app-firewall luci-app-upnp miniupnpd-iptables luci-proto-ipv6 jsonfilter swconfig e2fsprogs blkid blockdev coreutils-timeout ip-full libstdcpp6 zlib"
rm -rf $T/tmp/new/var; mkdir -p $T/tmp/new/tmp; ln -s tmp $T/tmp/new/var   # placeholder; base-files installs the real link
if ! $APK --no-cache add --no-scripts $P > /b/add.log 2>&1; then grep -vE '^\(' /b/add.log | head -40; echo "INSTALL FAILED"; exit 1; fi
tail -1 /b/add.log
# 3) our one patched package: only ubusd may change (unsigned, local file, no network)
L="chroot $T /usr/bin/apk --root /tmp/new --arch aarch64_cortex-a53 --keys-dir /etc/apk/keys --repositories-file /dev/null"
$L list --installed 2>/dev/null | awk '{print $1}' | sort > /b/before.txt
cp /exp/sdk-out/ubusd-2026.06.28~24864e78-r99.apk $T/tmp/ubusd-local.apk
$L add --no-network --no-scripts --allow-untrusted /tmp/ubusd-local.apk > /b/add2.log 2>&1 || { cat /b/add2.log; echo "LOCAL UBUSD INSTALL FAILED"; exit 1; }
$L list --installed 2>/dev/null | awk '{print $1}' | sort > /b/after.txt
echo "package changes from adding our ubusd:"; diff /b/before.txt /b/after.txt | grep '^[<>]' || true
[ "$(diff /b/before.txt /b/after.txt | grep -c '^[<>]')" = 2 ] && [ "$(diff /b/before.txt /b/after.txt | grep '^[<>]' | grep -vc ' ubusd-')" = 0 ] || { echo "UNEXPECTED PACKAGE CHANGES"; exit 1; }
cp -a $T/tmp/new $N; cd $N
[ -L var ] && echo "/var -> $(readlink var)" || { echo "PROBLEM: /var is not a link"; exit 1; }
rm -rf tmp/* ; echo "leftover download files: $(find . -path ./proc -prune -o \( -path "*cache/apk*" -o -name "*.apk" \) -print | wc -l)"
echo "##### firewall/nft check: $(ls sbin usr/sbin 2>/dev/null | grep -xE 'fw3|fw4|nft|iptables|ip6tables' | sort -u | tr '\n' ' ')"
echo "kernel modules included by OpenWrt: $(find . -name '*.ko' | wc -l)"
echo "##### package setup scripts (not run yet)"; find lib/apk/db -maxdepth 1 -type f -printf '%f %s\n'
S=$(ls lib/apk/db/scripts.tar* 2>/dev/null | head -1); [ -n "$S" ] && { tar -tf $S | sed -E 's/.*\.(pre|post)/\1/' | sort | uniq -c; X=$(tar -tf $S | grep -E 'post-install$' | grep -i dropbear | head -1); echo "-- example ($X)"; tar -xOf $S "$X" | head -14; }
echo "##### parts made for a DIFFERENT router (must be replaced)"; ls etc/board.d lib/upgrade lib/preinit 2>/dev/null | tr '\n' ' '; echo; grep -nE 'platform_do_upgrade|case "\$board"' lib/upgrade/platform.sh 2>/dev/null | head -4
echo "##### system"; grep -E 'RELEASE|TARGET|ARCH' etc/openwrt_release; echo "root login line: $(awk -F: '$1=="root"{print ($2==""?"NO PASSWORD (must be locked)":"set/locked")}' etc/shadow)"; du -sh . | cut -f1
echo "listed services: $(ls etc/init.d | tr '\n' ' ')"; echo "BASE INSTALL FINISHED"
