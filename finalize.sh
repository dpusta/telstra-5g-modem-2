#!/bin/bash
# Turn /b/new into a safe generic system in /b/fin (no router drivers/vendor programs yet).
set -euo pipefail
N=/b/fin; rm -rf $N; cp -a /b/new $N; cd $N
# --- remove everything made for other MediaTek routers ---
rm -f lib/preinit/{04_set_netdev_label,05_set_preinit_iface,07_trigger_fip_scrubbing,09_mount_cfg_part,10_fix_eth_mac.sh,75_rootfs_prepare}
rm -f etc/init.d/{bootcount,ubihealthd} etc/uci-defaults/{05_fix-compat-version,99_fwenv-store-ethaddr.sh,ubihealthd} lib/upgrade/{elecom.sh,emmc.sh,nand.sh}
rm -rf etc/hotplug.d/firmware etc/hotplug.d/ieee80211; rm -f etc/board.d/*
cat > lib/upgrade/platform.sh <<'E'
# Normal firmware upgrades are blocked on this custom build: they could write to the wrong storage.
REQUIRE_IMAGE_METADATA=1
platform_check_image() { echo "Firmware upgrades are disabled on this build."; return 1; }
platform_do_upgrade() { echo "Firmware upgrades are disabled on this build."; return 1; }
E
# remove the parts that write a new system (so even a forced upgrade can't run); keep settings backup/restore
rm -f lib/upgrade/stage2 lib/upgrade/do_stage2 sbin/upgraded
mv sbin/sysupgrade lib/upgrade/sysupgrade.backup-only
cat > sbin/sysupgrade <<'E'
#!/bin/sh
case "$1" in
	-b|--create-backup|-l|--list-backup|-r|--restore-backup) [ $# -le 2 ] && exec /lib/upgrade/sysupgrade.backup-only "$@" ;;
esac
echo "Firmware upgrades are disabled on this build. Only -b, -l and -r (settings backup/restore) are allowed." >&2
exit 1
E
chmod 755 sbin/sysupgrade lib/upgrade/sysupgrade.backup-only
# --- package setup, only on this copy ---
X=$(mktemp -d); tar -xzf lib/apk/db/scripts.tar.gz -C $X; fails=0; n=0
for s in $(ls $X/base-files-*.post-install) $(ls $X/*.post-install | grep -v '/base-files-'); do n=$((n+1)); IPKG_INSTROOT=$N bash $s >> /b/postinst.log 2>&1 </dev/null || { echo "setup script failed: $(basename $s | cut -c1-50)"; fails=$((fails+1)); }; done
echo "package setup scripts: $n run, $fails failed"
for s in etc/init.d/*; do grep -q '^#!/bin/sh /etc/rc.common' $s && { IPKG_INSTROOT=$N bash ./etc/rc.common ./$s enable >/dev/null 2>&1 || true; }; done
# --- safe defaults ---
sed -i 's#^root:[^:]*:#root:*:#' etc/shadow
cat > etc/config/dropbear <<'E'
config dropbear main
	option enable '1'
	option PasswordAuth 'off'
	option RootPasswordAuth 'off'
	option Port '22'
	option DirectInterface 'lan'
E
cat > etc/config/fstab <<'E'
config global
	option anon_swap '0'
	option anon_mount '0'
	option auto_swap '0'
	option auto_mount '0'
	option delay_root '5'
	option check_fs '0'
E
cat > etc/config/firewall <<'E'
config defaults
	option syn_flood '1'
	option input 'REJECT'
	option output 'ACCEPT'
	option forward 'REJECT'

config zone
	option name 'lan'
	list network 'lan'
	option input 'ACCEPT'
	option output 'ACCEPT'
	option forward 'ACCEPT'

config zone
	option name 'wan'
	list network 'wan'
	list network 'wan6'
	option input 'REJECT'
	option output 'ACCEPT'
	option forward 'REJECT'
	option masq '1'
	option mtu_fix '1'

config forwarding
	option src 'lan'
	option dest 'wan'

config rule
	option name 'Allow-DHCP-Renew'
	option src 'wan'
	option proto 'udp'
	option dest_port '68'
	option target 'ACCEPT'
	option family 'ipv4'

config rule
	option name 'Allow-DHCPv6'
	option src 'wan'
	option proto 'udp'
	option dest_port '546'
	option family 'ipv6'
	option target 'ACCEPT'

config rule
	option name 'Allow-ICMPv6-Input'
	option src 'wan'
	option proto 'icmp'
	list icmp_type 'echo-request'
	list icmp_type 'echo-reply'
	list icmp_type 'destination-unreachable'
	list icmp_type 'packet-too-big'
	list icmp_type 'time-exceeded'
	list icmp_type 'bad-header'
	list icmp_type 'unknown-header-type'
	list icmp_type 'router-solicitation'
	list icmp_type 'neighbour-solicitation'
	list icmp_type 'router-advertisement'
	list icmp_type 'neighbour-advertisement'
	option limit '1000/sec'
	option family 'ipv6'
	option target 'ACCEPT'

config rule
	option name 'Allow-ICMPv6-Forward'
	option src 'wan'
	option dest '*'
	option proto 'icmp'
	list icmp_type 'echo-request'
	list icmp_type 'echo-reply'
	list icmp_type 'destination-unreachable'
	list icmp_type 'packet-too-big'
	list icmp_type 'time-exceeded'
	list icmp_type 'bad-header'
	list icmp_type 'unknown-header-type'
	option limit '1000/sec'
	option family 'ipv6'
	option target 'ACCEPT'
E
rm -rf tmp/* $X; echo "telstra-own-build base 25.12.6 $(date -u +%Y-%m-%dT%H:%MZ)" > etc/telstra-build
# --- checks: stop if anything is wrong ---
bad=0; ck(){ if eval "$2"; then echo "ok   $1"; else echo "FAIL $1"; bad=1; fi; }
ck "no setup script failed" '[ $fails = 0 ]'
ck "iptables and ip6tables links exist" '[ -e usr/sbin/iptables ] || [ -L usr/sbin/iptables ] && { [ -e usr/sbin/ip6tables ] || [ -L usr/sbin/ip6tables ]; }'
ck "fw3 present, fw4/nft absent" '[ -x sbin/fw3 ] && [ ! -e sbin/fw4 ] && [ ! -e usr/sbin/nft ]'
ck "root password login locked" 'grep -q "^root:\*:" etc/shadow'
ck "no telnet service, Tailscale, VPN or proxy programs" '[ -z "$(find . \( -iname "*telnetd*" -o -iname "*tailscale*" -o -iname "*xray*" -o -iname "*openclash*" -o -iname "*passwall*" -o -iname "*zerotier*" -o -iname "*openvpn*" \) | head -1)" ]'
ck "no formatting commands in startup scripts" '! grep -rnE "mkfs|mke2fs|ubimkvol|ubirmvol|fw_setenv" etc/init.d etc/uci-defaults etc/hotplug.d lib/preinit lib/upgrade 2>/dev/null | grep -v "#" | grep -q .'
ck "SSH tied to the home network, keys only" 'grep -q "DirectInterface .lan." etc/config/dropbear && grep -q "RootPasswordAuth .off." etc/config/dropbear && grep -q "option PasswordAuth .off." etc/config/dropbear'
ck "firmware-writing parts removed" '[ ! -e lib/upgrade/stage2 ] && [ ! -e lib/upgrade/do_stage2 ] && [ ! -e sbin/upgraded ]'
ck "SSH, firewall, network, control page enabled" '[ -L etc/rc.d/S19dropbear ] && [ -L etc/rc.d/S19firewall ] && [ -L etc/rc.d/S20network ] && [ -L etc/rc.d/S50uhttpd ]'
ck "/var link, /sbin/init and /etc/preinit" '[ -L var ] && [ -x sbin/init ] && [ -e etc/preinit ]'
ck "no keys left in image" '[ ! -s etc/dropbear/authorized_keys ] && [ -z "$(find etc/dropbear -name "*host_key" 2>/dev/null)" ]'
echo "startup services: $(ls etc/rc.d | grep '^S' | tr '\n' ' ')"; echo "iptables link: $(readlink usr/sbin/iptables)"; du -sh . | cut -f1
grep -vE '^$' /b/postinst.log 2>/dev/null | sort | uniq -c | sort -rn | head -5 || true
[ $bad = 0 ] && echo "FINALIZE OK" || { echo "FINALIZE FAILED"; exit 1; }
