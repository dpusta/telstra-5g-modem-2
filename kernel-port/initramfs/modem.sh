#!/bin/sh
# 5G modem for the 6.12 bring-up system, sourced by /init. Same safety design as image 8 (its telstra-data,
# telstra-modem and the netifd "telstra" protocol, adapted to this RAM-only system):
#  * every storage device is locked read-only BEFORE anything is opened; the modem's data (IMEI, calibration,
#    activation) is only read and copied into memory, and checked; the originals are never written
#  * the modem programs only ever see the memory copies; if the copy is not complete and checked, or the protected
#    data changes, the modem is not started / not connected
#  * nothing is written to the eMMC; everything lives in RAM and is gone at the next restart
# The original modem programs (/opt/telstra) are the ones image 8 runs (taken from the router; not in git).
T=/tmp/telstra; D=/dev/telstra-ro; B=/opt/telstra/bin
mlog() { log "modem: $*"; }
tnow() { cut -d. -f1 /proc/uptime; }	# loops measure real time: one modem request can take up to 25 s
# register blocks (non-zero words) for comparison with the stock system with its modem running: SPM (with the
# srclken resource center), infracfg_ao, topckgen, apmixedsys, GPIO, DVFSRC
# GPIO direction/output/mode registers (non-zero), tagged: where do the pin modes change (pins 143-146 run in
# mode 2 under 6.12, mode 0 on stock)
gpiosnap() {
	for o in 0x000 0x010 0x020 0x030 0x040 0x050 0x100 0x110 0x120 0x130 0x140 0x150; do
		a=$(printf 0x%x $((0x10005000 + o))); echo "$1 $a $(devmem $a 32)"; done >> /www/gpio.txt
	o=0x300; while [ $((o)) -le $((0x4f0)) ]; do a=$(printf 0x%x $((0x10005000 + o))); v=$(devmem $a 32)
		[ "$v" != 0x00000000 ] && echo "$1 $a $v"; o=$((o + 16)); done >> /www/gpio.txt
}
# every 0.5 s for 45 s: DVFSRC level / SW_REQ / SW_REQ7 / debug status 3-5 (modem hardware requests), SPM NETSYS
# clock selection / CKSEL_EN / SW flags / PWR_STATUS, eth1 TX packets: does the modem's start move the DVFS level
# (and with it the NETSYS clocks) when the Ethernet TX timeouts and the modem's RF assert begin?
dvfs_sampler() {
	e=$(( $(tnow) + 45 )); while [ $(tnow) -lt $e ]; do
		echo "$(cut -d' ' -f1 /proc/uptime) lvl $(devmem 0x10012d44 32) req $(devmem 0x1001200c 32) req7 $(devmem 0x1001201c 32)" \
		     "dbg3 $(devmem 0x1001270c 32) dbg4 $(devmem 0x10012710 32) dbg5 $(devmem 0x10012714 32)" \
		     "mux $(devmem 0x10006054 32) cksel $(devmem 0x10006060 32) flag $(devmem 0x10006600 32) pwr $(devmem 0x1000616c 32)" \
		     "tx $(cat /sys/class/net/eth1/statistics/tx_packets)"
		usleep 500000
	done > /www/dvfs.txt
}
regdump() {
	for b in 0x10006000 0x10001000 0x10000000 0x1000c000 0x10005000 0x10012000; do o=0
		while [ $o -le 4092 ]; do a=$(printf 0x%x $((b + o))); v=$(devmem $a 32)
			case $v in 0x00000000|0xDEADBEEF) ;; *) echo "$a $v";; esac; o=$((o + 4)); done
	done > /www/regs.txt; mlog "register dump saved as /regs.txt ($(wc -l < /www/regs.txt) words)"
}

modem_data() { # image 8's telstra-data, without a system partition (this system runs from RAM)
	umask 077; mkdir -p $T/block $T/src $D
	ok=1; bad() { ok=0; mlog "PROBLEM: $*"; }
	n=0; u=0
	for d in /sys/class/block/*; do
		b=${d##*/}; case "$b" in ram*|zram*|loop*) continue;; esac
		IFS=: read -r ma mi < "$d/dev"; [ -b "$D/$b" ] || mknod "$D/$b" b "$ma" "$mi"
		blockdev --setro "$D/$b" 2>/dev/null
		[ "$(blockdev --getro "$D/$b")" = 1 ] && n=$((n + 1)) || u=$((u + 1))
	done
	mlog "$n storage devices locked read-only, $u not locked"
	[ $u = 0 ] && [ $n -gt 0 ] || bad "storage is not locked"
	S=""; for w in $(cat /proc/cmdline); do case "$w" in bootslot=a) S=_a;; bootslot=b) S=_b;; esac; done
	[ -n "$S" ] || bad "unknown boot slot"
	find1() { f=""; c=0; for e in /sys/class/block/*/uevent; do grep -qx "PARTNAME=$1" "$e" && { c=$((c + 1)); f=${e%/uevent}; f=${f##*/}; }; done; [ $c = 1 ] && echo "$f"; }
	sig() { (cd "$1" && find . -xdev -exec ls -ldn {} + | awk '{s=$5; if ($1 ~ /^d/) s="-"; print $1,$3,$4,s,$9,$10,$11}' | sort && find . -xdev -type f -exec sha256sum {} + | sort -k 2); }
	mkdir -p /mnt/vendor
	grep -q ' /mnt/vendor tmpfs ' /proc/mounts || mount -t tmpfs -o mode=755,size=96M telstra-data /mnt/vendor || bad "no memory for the copies"
	if [ $ok = 1 ]; then
		for m in nvcfg:nvcfg nvdata:nvdata protect1:protect_f protect2:protect_s "mcf1$S:mdota" "mcf2$S:mdota2" fibonv:fibonv; do
			p=${m%%:*}; t=/mnt/vendor/${m##*:}; b=$(find1 "$p")
			[ -n "$b" ] && [ ! -e "$t" ] || { bad "partition $p was not found"; continue; }
			mount -t ext4 -o ro,nodev,nosuid,noexec "$D/$b" $T/src || { bad "$p could not be opened read-only"; continue; }
			cp -a $T/src "$t" && sig $T/src > $T/a && sig "$t" > $T/b && [ -s $T/a ] && cmp -s $T/a $T/b || bad "the copy of $p is different"
			umount $T/src || bad "$p could not be closed"
		done
		for p in nvram:65536 para:1024 proinfo:6144; do
			q=${p%%:*}; b=$(find1 "$q")
			[ -n "$b" ] && [ "$(cat "/sys/class/block/$b/size")" = "${p##*:}" ] || { bad "partition $q was not found or has the wrong size"; continue; }
			dd if="$D/$b" of="$T/block/$q" bs=64k 2>/dev/null && cmp -s "$D/$b" "$T/block/$q" || bad "$q could not be copied"
		done
		for f in CALIBRAT NVD_IMEI; do [ "$(find "/mnt/vendor/nvdata/md/NVRAM/$f" -type f 2>/dev/null | wc -l)" -ge 1 ] || bad "$f is empty"; done
	fi
	rm -f $T/a $T/b; rm -rf $D
	if [ $ok = 1 ] && modem_sigs > $T/sigs && [ "$(grep -cE '^[0-9a-f]{64} ' $T/sigs)" -ge 4 ]; then
		: > $T/OK; mlog "data copied into memory and checked ($(grep -cE '^[0-9a-f]{64} ' $T/sigs) protected files)"
	else mlog "the modem will NOT be started"; fi
}
# image 8's telstra-sigs: checksums of everything in the memory copies that must never change
modem_sigs() {
	(cd /mnt/vendor/nvdata/md/NVRAM && find CALIBRAT NVD_IMEI -type f -exec sha256sum {} + | sort -k 2)
	(cd /mnt/vendor && find nvcfg fibonv -type f -exec sha256sum {} + | sort -k 2); sha256sum $T/block/proinfo
}
modem_protected() { modem_sigs | cmp -s - $T/sigs; }
modem_state() { cut -c5 /sys/kernel/ccci/boot 2>/dev/null; }	# 4 = ready
cli() { # image 8's telstra-cli: one request at a time (the channel can only be opened once; mkdir is the lock,
	# this busybox has no flock)
	w=0; while ! mkdir $T/cli.lock 2>/dev/null && [ $w -lt 120 ]; do sleep 1; w=$((w + 1)); done
	LD_LIBRARY_PATH=/opt/telstra/lib timeout "${TW:-25}" $B/mipc_wan_cli "$@" 2>/dev/null; rc=$?
	rmdir $T/cli.lock 2>/dev/null; return $rc
}
run_bg() { # name, command...: start in the background with the modem libraries; output into /tmp/<name>.log
	# (published as /<name>.log by the status page), not the kernel log, which it would flood
	n=$1; shift
	( export LD_LIBRARY_PATH=/opt/telstra/lib; exec "$@" > /tmp/$n.log 2>&1 ) &
}

modem_start() { # image 8's telstra-modem
	[ -e $T/OK ] || { mlog "not started: its data was not copied and checked"; return 1; }
	mkdir -p /dev/block /data/ccci_cfg /var/run/ubus /etc/config
	for p in nvram para proinfo; do ln -sf $T/block/$p /dev/block/$p; done
	[ "$(ls /dev/block | wc -l)" = 3 ] || { mlog "not started: unexpected entries in /dev/block"; return 1; }
	modem_protected || { mlog "not started: protected data changed"; return 1; }
	[ -f /etc/config/system ] || printf "config system\n\toption hostname 'meteor2'\n\toption timezone 'UTC0'\n" > /etc/config/system
	[ -f /etc/config/netagent ] || printf "config netagent 'property'\n" > /etc/config/netagent
	# ubusd looks itself up in the user database (getpwuid) and gives up without it
	[ -f /etc/passwd ] || echo 'root:x:0:0:root:/root:/bin/sh' > /etc/passwd
	[ -f /etc/group ] || echo 'root:x:0:' > /etc/group
	/sbin/ubusd > /dev/null 2>&1 &
	sleep 1; ln -sf /var/run/ubus/ubus.sock /var/run/ubus.sock
	rm -f /tmp/nvram_init
	LD_LIBRARY_PATH=/opt/telstra/lib timeout 30 $B/nvram_daemon > /dev/null 2>&1
	[ "$(head -c 1 /tmp/nvram_init 2>/dev/null)" = 1 ] || { mlog "not started: nvram_daemon was not ready"; return 1; }
	gpiosnap before-modem
	dvfs_sampler &
	# TEST (trial 90): stock runs at DVFSRC level 0 (LEVEL 0x1: top Vcore/DRAM) with its modem; under 6.12 the
	# level fell to 9 (0x200) at radio-on and the modem asserted in its RF (DigRF) driver. Force level 0, the
	# vendor's force-OPP sequence (mtk-dvfsrc.c mt6873_set_force_opp_level): TARGET_FORCE = 1 << 0, BASIC_CONTROL
	# bit 15, wait for LEVEL, TARGET_FORCE = 0 (bit 15 keeps it forced)
	devmem 0x10012d70 32 1; c=$(devmem 0x10012000 32); devmem 0x10012000 32 $(( c | 0x8000 ))
	w=0; while [ "$(devmem 0x10012d44 32)" != 0x00000001 ] && [ $w -lt 50 ]; do usleep 20000; w=$((w + 1)); done
	devmem 0x10012d70 32 0
	# TEST (trial 91): the AP AUXADC clock (infracfg CG_3 bit 10, ifrao_auxadc) runs on stock (its auxadc driver)
	# and is gated under 6.12 (no driver); the modem can read the shared AUXADC itself. Ungate it (CG_3 clear 0x8c)
	devmem 0x1000108c 32 0x400
	mlog "AUXADC clock ungated: infra CG_3 status $(devmem 0x10001094 32) (stock 0x42014856)"
	mlog "DVFSRC forced to level 0: LEVEL $(devmem 0x10012d44 32) BASIC_CONTROL $(devmem 0x10012000 32)"
	mlog "nvram ready; starting ccci_fsd and ccci_mdinit (state $(cat /sys/kernel/ccci/boot))"
	run_bg ccci_fsd $B/ccci_fsd 0 2 0
	w=0; while ! pidof ccci_fsd > /dev/null && [ $w -lt 10 ]; do sleep 1; w=$((w + 1)); done
	# the kernel only accepts the start request from a program named ccci_mdinit (exec keeps that name)
	run_bg ccci_mdinit sh -c "exec $B/ccci_mdinit 0"
	t=0; while [ "$(modem_state)" != 4 ] && [ $t -lt 90 ]; do sleep 2; t=$((t + 2)); done
	mlog "state after ${t}s: $(cat /sys/kernel/ccci/boot)"
	[ "$(modem_state)" = 4 ] || return 1
	gpiosnap modem-ready
	( sleep 60; regdump ) &
	run_bg mtk_netagent $B/mtk_netagent
	run_bg thermal_core $B/thermal_core
	return 0
}

modem_connect() { # image 8's netifd "telstra" protocol: radio on, SIM ready, network, connect (IPv4)
	apn=internet
	modem_protected || { mlog "PROTECTED DATA CHANGED: not connecting"; return 1; }
	radio() { cli --nw_radio_state_get | grep -o 'MIPC_NW_RADIO_STATE_[A-Z]*' | tail -n 1; }
	r=$(radio); mlog "radio: $r"
	if [ "$r" != MIPC_NW_RADIO_STATE_ON ]; then
		TW=75 cli --nw_radio_state_set 1 > /dev/null
		gpiosnap radio-on
		t0=$(tnow); while [ "$(radio)" != MIPC_NW_RADIO_STATE_ON ] && [ $(( $(tnow) - t0 )) -lt 60 ]; do sleep 2; done
		mlog "radio after $(( $(tnow) - t0 ))s: $(radio)"
	fi
	cli --check_ia "$apn" 21 3 3 0 > /dev/null
	t0=$(tnow); while :; do
		s=$(cli --show_sim_status | grep -o 'MIPC_SIM_STATUS_[A-Z_]*' | tail -n 1)
		case "$s" in MIPC_SIM_STATUS_COMPLETE_READY|*_SIM_PIN|*_SIM_PUK) break;; esac
		[ $(( $(tnow) - t0 )) -ge 60 ] && break; sleep 3
	done
	mlog "SIM: $s"
	[ "$s" = MIPC_SIM_STATUS_COMPLETE_READY ] || return 1
	t0=$(tnow); n=0; while :; do
		s=$(cli --check_nw_status | grep -o 'MIPC_NW_REGISTER_STATE_[A-Z_]*' | tail -n 1); n=$((n + 1))
		[ $((n % 5)) = 1 ] && mlog "network after $(( $(tnow) - t0 ))s: ${s:-(no answer)}"
		case "$s" in MIPC_NW_REGISTER_STATE_HOME|MIPC_NW_REGISTER_STATE_ROAMING) break;; esac
		[ $(( $(tnow) - t0 )) -ge 150 ] && break; sleep 3
	done
	mlog "network after $(( $(tnow) - t0 ))s: $s"
	[ "$s" = MIPC_NW_REGISTER_STATE_HOME ] || return 1
	modem_protected || { mlog "PROTECTED DATA CHANGED: not connecting"; return 1; }
	cli --data_call_deact_apn "$apn" > /dev/null
	r=$(cli --data_call_act "{\"apn\":\"$apn\",\"ip_type\":3,\"roaming_type\":3,\"auth_type\":0,\"user\":\"\",\"password\":\"\",\"mtu\":1500,\"mode\":1}")
	printf '%s\n' "$r" > /www/datacall.txt
	# the answer is JSON; jsonfilter as image 8 does, with a plain-text fallback for flat keys
	j() { v=$(echo "$r" | jsonfilter -e "@.$1" 2>/dev/null)
		[ -n "$v" ] || v=$(echo "$r" | tr -d '\n' | sed -n 's/.*"'"$1"'"[[:space:]]*:[[:space:]]*"\{0,1\}\([^",}]*\).*/\1/p')
		echo "$v" | tr -d ' \t\r'; }
	mlog "data call answer: $(echo "$r" | tr -d '\n' | head -c 300)"
	mlog "data call: result $(j result) interface $(j ifname) mtu $(j v4_mtu)"
	[ "$(j result)" = 0 ] || { mlog "data call refused"; return 1; }
	ifn=$(j ifname); a=$(j v4_addr); mtu=$(j v4_mtu); j cid | tr -cd '0-9' > $T/cid; echo "$ifn" > $T/ifn
	echo "$ifn" | grep -qE '^ccmni[0-9]+$' && [ -e "/sys/class/net/$ifn" ] || { mlog "bad interface $ifn"; return 1; }
	echo "$a" | grep -qE '^([0-9]{1,3}\.){3}[0-9]{1,3}$' || { mlog "no IPv4 address"; return 1; }
	case "$mtu" in 1[2-5][0-9][0-9]) ip link set dev "$ifn" mtu "$mtu";; esac
	ip addr flush dev "$ifn" 2>/dev/null
	# IPv6 (3GPP): the call may return only a link-local address; the global /64 comes in the network's router
	# advertisement. ccmni is ARPHRD_RAWIP (no hardware address): random interface IDs, accept RAs although forwarding
	P6=/proc/sys/net/ipv6/conf/$ifn
	echo 0 > $P6/disable_ipv6; echo 3 > $P6/addr_gen_mode; echo 2 > $P6/accept_ra; echo 1 > $P6/autoconf
	ip link set dev "$ifn" up; ip addr add "$a/32" dev "$ifn"; ip route replace default dev "$ifn"
	mlog "CONNECTED on $ifn"
	modem_share "$ifn" "$(j v4_dns1)" "$(j v4_dns2)"
	v6_share "$ifn" "$(j v6_addr)" "$(j v6_prefix)" "$(j v6_dns1)" "$(j v6_dns2)"
	ping -c 5 -W 3 1.1.1.1 2>&1 | tail -2 | while IFS= read -r l; do mlog "ping: $l"; done
	return 0
}

# LAN clients through the 5G link: NAT out of the modem interface, MSS clamping, and nothing from the carrier network
# into this system or the LAN except replies (the status page and SSH listen on all interfaces). DHCP then hands out
# this system as gateway and the carrier's DNS servers.
ipt() { LD_LIBRARY_PATH=/usr/lib /usr/sbin/xtables-legacy-multi iptables -w "$@"; }
# hook a chain of our own into a built-in one (once) and empty it: reconnects replace the rules instead of stacking them
chain() { # table, built-in chain, own chain [ipt|ip6t]
	c=${4:-ipt}; $c -t "$1" -N "$3" 2>/dev/null; $c -t "$1" -F "$3"
	$c -t "$1" -C "$2" -j "$3" 2>/dev/null || $c -t "$1" -I "$2" -j "$3"
}
modem_share() { # interface, dns1, dns2
	ifc=$1
	chain filter INPUT m2_in && chain filter FORWARD m2_fwd && chain mangle FORWARD m2_mss &&
	chain nat POSTROUTING m2_nat && chain nat PREROUTING m2_dns &&
	ipt -A m2_in -i "$1" -m conntrack --ctstate ESTABLISHED,RELATED -j ACCEPT && ipt -A m2_in -i "$1" -j DROP &&
	ipt -A m2_fwd -i "$1" -m conntrack --ctstate ESTABLISHED,RELATED -j ACCEPT && ipt -A m2_fwd -i "$1" -j DROP &&
	ipt -t mangle -A m2_mss -o "$1" -p tcp --tcp-flags SYN,RST SYN -j TCPMSS --clamp-mss-to-pmtu &&
	ipt -t nat -A m2_nat -o "$1" -j MASQUERADE || { mlog "NAT rules failed: LAN stays off the 5G link"; return 1; }
	echo 1 > /proc/sys/net/ipv4/ip_forward
	d=""; for x in "$2" "$3"; do echo "$x" | grep -qE '^([0-9]{1,3}\.){3}[0-9]{1,3}$' && d="$d $x"; done
	# clients that still hold the stock router's lease ask 192.168.1.1 for DNS: forward those queries to the carrier's
	set -- $d
	if [ -n "${1:-}" ]; then
		for p in udp tcp; do
			ipt -t nat -A m2_dns -i br-lan -d 192.168.1.1 -p $p --dport 53 -j DNAT --to-destination "$1" ||
				mlog "DNS forwarding ($p) failed"
		done
	fi
	grep -v -E '^option (router|dns) ' /etc/udhcpd.conf > /tmp/u.conf
	printf 'option router 192.168.1.1\noption dns%s\n' "$d" >> /tmp/u.conf && mv /tmp/u.conf /etc/udhcpd.conf
	killall udhcpd 2>/dev/null; sleep 1; udhcpd /etc/udhcpd.conf 2>/dev/null
	mlog "LAN shared over $ifc: NAT on, DHCP gateway 192.168.1.1, DNS$d (also on 192.168.1.1)"
}

ip6t() { LD_LIBRARY_PATH=/usr/lib /usr/sbin/xtables-legacy-multi ip6tables -w "$@"; }
# IPv6: the carrier routes a /64 to the router over the point-to-point ccmni link (raw IP, no neighbour discovery), so
# the router keeps its own address on ccmni and announces the /64 on the LAN (radvd: SLAAC + the carrier's DNS).
# There is no NAT for IPv6, so the firewall is what keeps LAN devices unreachable from the internet: only replies to
# their own connections and the ICMPv6 that IPv6 needs come in.
v6_share() { # interface, address from the call, prefix length, dns1, dns2
	ifc=$1; a6=$2; pl=$3
	case "$a6" in *:*) ;; *) mlog "IPv6: none offered"; return 0;; esac
	case "$a6" in [fF][eE][89abAB]*) a6="";; *) ip -6 addr add "$a6/128" dev "$ifc" 2>/dev/null;; esac	# link-local: wait for the RA
	t6=$(tnow); g=""; while :; do
		g=$(ip -6 addr show dev "$ifc" scope global | awk '/inet6/ { sub("/.*", "", $2); print $2; exit }')
		[ -n "$g" ] || [ $(( $(tnow) - t6 )) -ge 30 ] && break; sleep 2; done
	[ -n "$g" ] || { mlog "IPv6: no global address (no router advertisement in 30 s)"; return 0; }
	mlog "IPv6: router address after $(( $(tnow) - t6 ))s ($([ -n "$a6" ] && echo from the call || echo from the network RA))"
	p64=$(echo "$g" | awk -F: '{ n = NF; out = ""; c = 0
		for (i = 1; i <= NF; i++) { if ($i == "" && i > 1 && i < NF) { for (k = 0; k < 9 - n; k++) { out = out (c ? ":" : "") "0"; c++ } }
			else if ($i != "") { out = out (c ? ":" : "") $i; c++ } }
		split(out, h, ":"); printf "%x:%x:%x:%x", ("0x" h[1]) + 0, ("0x" h[2]) + 0, ("0x" h[3]) + 0, ("0x" h[4]) + 0 }')
	echo "$p64" | grep -qE '^[0-9a-f]{1,4}(:[0-9a-f]{1,4}){3}$' || { mlog "IPv6: cannot read the address"; return 1; }
	ip -6 route replace default dev "$ifc"
	chain filter INPUT m2_in6 ip6t && chain filter FORWARD m2_fwd6 ip6t && chain mangle FORWARD m2_mss6 ip6t &&
	ip6t -A m2_in6 -i "$ifc" -m conntrack --ctstate ESTABLISHED,RELATED -j ACCEPT &&
	ip6t -A m2_in6 -i "$ifc" -p icmpv6 -j ACCEPT && ip6t -A m2_in6 -i "$ifc" -j DROP &&
	ip6t -A m2_fwd6 -i "$ifc" -m conntrack --ctstate ESTABLISHED,RELATED -j ACCEPT &&
	for ty in destination-unreachable packet-too-big time-exceeded parameter-problem echo-request; do
		ip6t -A m2_fwd6 -i "$ifc" -p icmpv6 --icmpv6-type $ty -j ACCEPT || break; done &&
	ip6t -A m2_fwd6 -i "$ifc" -j DROP &&
	ip6t -t mangle -A m2_mss6 -o "$ifc" -p tcp --tcp-flags SYN,RST SYN -j TCPMSS --clamp-mss-to-pmtu ||
		{ mlog "IPv6 firewall failed: IPv6 stays off the LAN"; ip6t -P FORWARD DROP; return 1; }
	ip6t -P FORWARD ACCEPT
	[ "$pl" = 64 ] || { mlog "IPv6: router only (the carrier gave /$pl, the LAN needs a /64)"; return 0; }
	ip -6 addr flush dev br-lan scope global 2>/dev/null; ip -6 addr add "$p64::1/64" dev br-lan
	# the RA also puts the /64 on-link on ccmni (metric 256): the LAN route must win
	ip -6 route replace "$p64::/64" dev br-lan metric 1
	echo 1 > /proc/sys/net/ipv6/conf/all/forwarding
	d6=""; for x in "$4" "$5"; do case "$x" in *:*) d6="$d6 $x";; esac; done
	{ echo "interface br-lan {"
	  echo " AdvSendAdvert on; MinRtrAdvInterval 30; MaxRtrAdvInterval 100; AdvLinkMTU 1500;"
	  echo " prefix $p64::/64 { AdvOnLink on; AdvAutonomous on; AdvValidLifetime 3600; AdvPreferredLifetime 1800; DeprecatePrefix on; };"
	  [ -n "$d6" ] && echo " RDNSS$d6 { AdvRDNSSLifetime 600; };"
	  echo "};"; } > /tmp/radvd.conf
	[ -f /tmp/radvd.pid ] && kill "$(cat /tmp/radvd.pid)" 2>/dev/null; sleep 1
	/usr/sbin/radvd -C /tmp/radvd.conf -p /tmp/radvd.pid -m logfile -l /tmp/radvd.log && mlog "IPv6: LAN gets $p64::/64 (SLAAC), DNS$d6; firewall on" ||
		mlog "IPv6: radvd failed (see radvd.log)"
	ping6 -c 3 -W 3 2606:4700:4700::1111 2>&1 | tail -1 | while IFS= read -r l; do mlog "ping6: $l"; done
}

# Ends the data call and undoes what modem_connect set up (addresses, routes, the LAN prefix announcement), so that
# a new call starts clean. radvd's exit announces router lifetime 0, so LAN devices drop the IPv6 route at once.
modem_down() {
	rm -f $T/connected
	[ -f /tmp/radvd.pid ] && kill "$(cat /tmp/radvd.pid)" 2>/dev/null; rm -f /tmp/radvd.pid
	ip -6 addr flush dev br-lan scope global 2>/dev/null
	i=$(cat $T/ifn 2>/dev/null)
	if [ -n "$i" ] && [ -e /sys/class/net/$i ]; then
		ip route del default dev "$i" 2>/dev/null; ip -6 route del default dev "$i" 2>/dev/null
		ip addr flush dev "$i" 2>/dev/null; ip link set dev "$i" down 2>/dev/null
	fi
	c=$(cat $T/cid 2>/dev/null)
	[ -n "$c" ] && [ "$(modem_state)" = 4 ] && cli --data_call_deact "$c" > /dev/null
	rm -f $T/cid $T/ifn
}

# Watches a connection like image 8's telstra-monitor (modem state, interface, registration, protected data), plus the
# data path: a call can end on the network side while the registration stays "home". Returns when the connection is gone.
modem_watch() {
	i=$(cat $T/ifn); lost=0; dead=0; n=0; rx0=0
	while sleep 10; do
		[ "$(modem_state)" = 4 ] && [ -e "/sys/class/net/$i" ] || { mlog "watch: modem or interface stopped"; return; }
		n=$((n + 1)); [ $((n % 3)) = 0 ] || continue			# every 30 s
		modem_protected || { mlog "watch: PROTECTED DATA CHANGED: radio off, no reconnect"; : > $T/stop
			TW=75 cli --nw_radio_state_set 0 > /dev/null; return; }
		case "$(cli --check_nw_status)" in *_HOME*|*_ROAMING*) lost=0;; *) lost=$((lost + 1));; esac
		[ $lost -ge 6 ] && { mlog "watch: no network for 3 minutes"; return; }
		rx=$(cat /sys/class/net/$i/statistics/rx_packets 2>/dev/null || echo 0)
		if [ "$rx" != "$rx0" ]; then dead=0			# traffic arrived since the last look: the link works
		elif ping -c 1 -W 5 -I "$i" 1.1.1.1 > /dev/null 2>&1 || ping -c 1 -W 5 -I "$i" 8.8.8.8 > /dev/null 2>&1; then dead=0
		else dead=$((dead + 1)); fi
		rx0=$(cat /sys/class/net/$i/statistics/rx_packets 2>/dev/null || echo 0)
		[ $dead -ge 3 ] && { mlog "watch: no internet for 90 s"; return; }
	done
}

# Keeps the 5G connection up: connect, watch, and after a loss tear down and connect again (10 s, doubling to 5 min).
modem_keep() {
	bw=10
	while [ ! -e $T/stop ]; do
		t0=$(tnow); while [ "$(modem_state)" != 4 ] && [ $(( $(tnow) - t0 )) -lt 300 ]; do sleep 5; done
		if [ "$(modem_state)" = 4 ] && modem_connect; then
			: > $T/connected; echo "$(tnow) up" >> $T/keep.log; bw=10
			modem_watch
			echo "$(tnow) down" >> $T/keep.log
		else mlog "keep: connect failed (modem state $(modem_state))"; fi
		modem_down
		[ -e $T/stop ] && break
		mlog "keep: reconnecting in ${bw}s"; sleep $bw; bw=$((bw * 2)); [ $bw -gt 300 ] && bw=300
	done
	mlog "keep: stopped"
}

# Status lights, as image 8's telstra-leds (status green = running; internet = 5G connected; wifi = a radio is up;
# signal green / yellow / red from the stronger RSRP of the 4G and 5G cells; 5g = on 5G). The LIGHT button turns
# them all off and on ($T/leds_off).
at() { w=0; while ! mkdir $T/cli.lock 2>/dev/null && [ $w -lt 10 ]; do sleep 1; w=$((w + 1)); done
	LD_LIBRARY_PATH=/opt/telstra/lib timeout 8 /usr/libexec/telstra/telstra-at "$@" 2>/dev/null; rc=$?; rmdir $T/cli.lock 2>/dev/null; return $rc; }
leds_loop() {
	L=/sys/class/leds; on() { [ -w "$L/$1/brightness" ] && echo 1 > "$L/$1/brightness"; }; off() { [ -w "$L/$1/brightness" ] && echo 0 > "$L/$1/brightness"; }
	all="internet:single wifi:green status:green phone:green 5g:signal signal:red phone:red signal:green status:red wifi:red"
	[ -d "$L/status:green" ] || { mlog "LEDs: none in this build"; return; }
	n=0; bad=0; col=red; g5=0
	while :; do
		if [ -e $T/leds_off ]; then for x in $all; do off $x; done; sleep 2; continue; fi
		on status:green; off status:red; off phone:green; off phone:red
		if [ -e $T/connected ]; then on internet:single; up=1; else off internet:single; up=0; fi
		w=0; for x in wlan0 wlan1; do [ -r /sys/class/net/$x/flags ] && [ $(( $(cat /sys/class/net/$x/flags) & 1 )) = 1 ] && w=1; done
		pidof hostapd > /dev/null || w=0	# lit only while an access point runs
		[ $w = 1 ] && on wifi:green || off wifi:green; off wifi:red
		if [ $up = 0 ]; then col=red; g5=0
		elif [ $((n % 3)) = 0 ]; then
			r=$(at "AT+COPS?" AT+ECSQ | tr -d '\r' | awk -F'[:,]' '
				/^\+COPS:/ && $5 + 0 == 13 { g = 1 }
				/^\+ECSQ:/ && ($9 + 0 == 4096 || $9 + 0 == 32768) && $8 + 0 < 0 { p = int(($8 / 4 + 125) * 2); if (p > 100) p = 100; if (p < 0) p = 0; if (p > best) best = p; ok = 1; if ($9 + 0 == 32768) g = 1 }
				END { if (ok) print best, g + 0 }')
			if [ -n "$r" ]; then bad=0; set -- $r; echo "$1" > $T/signal
				if [ "$1" -ge 72 ]; then col=green; elif [ "$1" -lt 65 ] || [ $col != green ]; then col=yellow; fi; g5=$2
			else bad=$((bad + 1)); [ $bad -ge 2 ] && { col=red; g5=0; }; fi
		fi
		[ $g5 = 1 ] && on 5g:signal || off 5g:signal
		case $col in green) on signal:green; off signal:red;; yellow) on signal:green; on signal:red;; *) off signal:green; on signal:red;; esac
		n=$((n + 1)); sleep 5
	done
}

# Buttons (gpio-keys). RESET held 5 s: end this test session (the router goes back to its normal firmware, as after
# /tmp/restart); a short press only logs. LIGHT: lights off / on. WPS: logged only.
keys_loop() {
	ev=""; for d in /sys/class/input/input*; do [ "$(cat $d/name 2>/dev/null)" = gpio_keys ] && ev=/dev/input/$(ls $d | grep -m1 '^event'); done
	[ -n "$ev" ] && [ -e "$ev" ] || { mlog "buttons: no gpio_keys input device"; return; }
	mlog "buttons: $ev"
	# struct input_event on arm64: 16 bytes time, u16 type, u16 code, s32 value. One read() of 24 bytes returns exactly
	# one event (dd from an fd kept open; hexdump on the device itself waits for a full block before printing anything)
	exec 3< "$ev"
	while e=$(dd bs=24 count=1 <&3 2>/dev/null | hexdump -v -e '4/4 "%u " 2/2 " %u" 1/4 " %d"') && [ -n "$e" ]; do
		set -- $e; s=$1; ty=$5; code=$6; val=$7
		[ "$ty" = 1 ] || continue
		case "$code:$val" in
			408:1) t_rst=$s; mlog "button: RESET pressed";;
			408:0) h=$(( s - ${t_rst:-$s} )); mlog "button: RESET released after ${h}s"
				[ $h -ge 5 ] && { mlog "button: RESET held: ending the test session"; touch /tmp/restart; };;
			542:1) if [ -e $T/leds_off ]; then rm -f $T/leds_off; mlog "button: LIGHT: lights on"; else : > $T/leds_off; mlog "button: LIGHT: lights off"; fi;;
			529:1) mlog "button: WPS pressed (no action)";;
		esac
	done
	mlog "buttons: reader ended"
}

# The router's own Ethernet MAC addresses (the driver otherwise makes up random ones each boot; LK passes "NULL" in
# /chosen): nvcfg lan_mac for the switch side (eth1, lan0-lan4, br-lan) and wan_mac for the 2.5G WAN socket (eth0),
# as image 8 does (its 91-telstra-mac sets br-lan). From the checked memory copies.
net_macs() {
	m() { tr -cd '0-9A-Fa-f:' < /mnt/vendor/nvcfg/$1 2>/dev/null | tr A-F a-f; }
	ok() { echo "$1" | grep -qE '^([0-9a-f]{2}:){5}[0-9a-f]{2}$'; }
	# the Ethernet driver takes a new address only while the interface is down (EBUSY otherwise); taking the switch
	# link (eth1) down also closes the LAN ports, so they are raised again
	setmac() { u=0; [ $(( $(cat /sys/class/net/$1/flags) & 1 )) = 1 ] && u=1
		ip link set dev $1 down && ip link set dev $1 address $2 || { mlog "MAC: $1 not set"; [ $u = 1 ] && ip link set dev $1 up; return 1; }
		[ $u = 1 ] && ip link set dev $1 up; return 0; }
	l=$(m lan_mac); w=$(m wan_mac)
	if ok "$l"; then
		setmac eth1 $l	# (restarts the conduit: the test of apply.py 30)
		for i in lan0 lan1 lan2 lan3 lan4; do [ -e /sys/class/net/$i ] && { ip link set dev $i address $l 2>/dev/null || setmac $i $l; ip link set dev $i up; }; done
		ip link set dev br-lan address $l
		mlog "MAC: LAN side from nvcfg ($(for i in lan1 br-lan; do [ "$(cat /sys/class/net/$i/address)" = $l ] && printf '%s ' $i; done)ok)"
	else mlog "MAC: no valid lan_mac"; fi
	if ok "$w"; then setmac eth0 $w && mlog "MAC: WAN socket (eth0) from nvcfg"; else mlog "MAC: no valid wan_mac"; fi
}

# Wi-Fi (two MT7915 on pcie0 / pcie1): their calibration is in the checked memory copies (nvcfg e2p-5g / e2p-2g, as
# the stock vendor driver uses them: pcie slot 0000 = e2p-5g, 0001 = e2p-2g); the driver reads it per PCI domain
# (apply.py 26). The access point (hostapd) is not started here: the test network's settings are given over SSH.
wifi_load() {
	[ -e $T/OK ] && [ -s /mnt/vendor/nvcfg/e2p-5g ] && [ -s /mnt/vendor/nvcfg/e2p-2g ] || { mlog "Wi-Fi: no checked calibration copies"; return 1; }
	[ -f /lib/modules/mt7915e.ko ] || { mlog "Wi-Fi: driver not in this build"; return 1; }
	cp /mnt/vendor/nvcfg/e2p-5g /lib/firmware/mediatek/meteor2-eeprom-0000.bin
	cp /mnt/vendor/nvcfg/e2p-2g /lib/firmware/mediatek/meteor2-eeprom-0001.bin
	for m in mt76 mt76-connac-lib mt7915e; do insmod /lib/modules/$m.ko 2>&1 | while IFS= read -r l; do mlog "insmod $m: $l"; done; done
	sleep 5
	mlog "Wi-Fi: $(ls /sys/class/ieee80211 2>/dev/null | tr '\n' ' ') $(ls /sys/class/net | grep -E '^wlan' | tr '\n' ' ')"
	dmesg | grep -iE "mt7915|mt76|ieee80211|EEPROM from" | tail -12 | while IFS= read -r l; do mlog "  $l"; done
	wifi_start
}

# The user's Wi-Fi (allowed in the test image "for now", 2026-12-04): /etc/config/telstra_wifi as image 8 keeps it (per
# radio: enabled, ssid, security open|wpa2|wpa2wpa3|wpa3, key, channel), checked as image 8 does; a radio whose settings
# are not valid stays off (never open by accident). hostapd configs only in /tmp (0600); name as hex (ssid2).
wifi_start() {
	F=/etc/config/telstra_wifi; [ -r $F ] || { mlog "Wi-Fi: no settings in this image"; return 0; }
	iw reg set CZ
	umask 077; mkdir -p /tmp/wifi
	TAB=$(printf '\t')
	awk -v q="'" '/^config /{ s = $3; gsub(q, "", s) }
		/^[ \t]*option /{ n = $2; v = $0; sub(/^[ \t]*option[ \t]+[^ \t]+[ \t]+/, "", v)
			if (substr(v, 1, 1) == q) { gsub(q "\\\\" q q, "\001", v); v = substr(v, 2, length(v) - 2); gsub("\001", q, v) }
			print s "\t" n "\t" v }' $F > /tmp/wifi/settings
	for r in radio5:wlan0:wifi_5g_mac:"36 40 44 48" radio24:wlan1:wifi_24g_mac:"1 2 3 4 5 6 7 8 9 10 11 12 13"; do
		sec=${r%%:*}; x=${r#*:}; ifc=${x%%:*}; x=${x#*:}; macf=${x%%:*}; chans=${x#*:}
		g() { awk -F "$TAB" -v s="$sec" -v n="$1" '$1 == s && $2 == n { v = $3 } END { printf "%s", v }' /tmp/wifi/settings; }
		en=$(g enabled); ssid=$(g ssid); se=$(g security); key=$(g key); ch=$(g channel)
		[ "$en" = 1 ] || { mlog "Wi-Fi $sec: off"; continue; }
		n=$(printf %s "$ssid" | wc -c)
		[ "$n" -ge 1 ] && [ "$n" -le 32 ] && ! printf %s "$ssid" | grep -q '[[:cntrl:]]' || { mlog "Wi-Fi $sec not started: the name is not valid"; continue; }
		case " $chans " in *" $ch "*) ;; *) mlog "Wi-Fi $sec not started: channel not allowed"; continue;; esac
		case "$se" in
			open) w="";;
			wpa2) w="wpa=2|wpa_key_mgmt=WPA-PSK|ieee80211w=1";;
			wpa2wpa3) w="wpa=2|wpa_key_mgmt=WPA-PSK SAE|ieee80211w=1|sae_require_mfp=1";;
			wpa3) w="wpa=2|wpa_key_mgmt=SAE|ieee80211w=2";;
			*) mlog "Wi-Fi $sec not started: unknown security"; continue;;
		esac
		if [ "$se" != open ]; then k=$(printf %s "$key" | wc -c)
			[ "$k" -ge 8 ] && [ "$k" -le 63 ] && ! printf %s "$key" | LC_ALL=C grep -q '[^ -~]' || { mlog "Wi-Fi $sec not started: the password must have 8 to 63 normal characters"; continue; }; fi
		mac=$(tr -cd '0-9A-Fa-f:' < /mnt/vendor/nvcfg/$macf 2>/dev/null)
		echo "$mac" | grep -qE '^([0-9A-Fa-f]{2}:){5}[0-9A-Fa-f]{2}$' || mac=""
		c=/tmp/wifi/$ifc.conf
		{ printf 'interface=%s\nbridge=br-lan\ndriver=nl80211\nctrl_interface=/tmp/wifi/ctrl\ncountry_code=CZ\nieee80211d=1\n' $ifc
		  printf 'ssid2=%s\n' "$(printf %s "$ssid" | hexdump -v -e '1/1 "%02x"')"
		  [ -n "$mac" ] && printf 'bssid=%s\n' "$mac"
		  printf 'wmm_enabled=1\nieee80211n=1\nieee80211ax=1\nchannel=%s\n' "$ch"
		  if [ $ifc = wlan0 ]; then
			case $ch in 36|44) ht="[HT40+]";; *) ht="[HT40-]";; esac
			printf 'hw_mode=a\nieee80211ac=1\nht_capab=%s[SHORT-GI-20][SHORT-GI-40]\nvht_oper_chwidth=1\nvht_oper_centr_freq_seg0_idx=42\nhe_oper_chwidth=1\nhe_oper_centr_freq_seg0_idx=42\n' "$ht"
		  else printf 'hw_mode=g\n'; fi
		  [ -n "$w" ] && { echo "$w" | tr '|' '\n'; printf 'rsn_pairwise=CCMP\nwpa_passphrase=%s\n' "$key"; }
		} > $c
		[ -f /tmp/wifi/$ifc.pid ] && kill "$(cat /tmp/wifi/$ifc.pid)" 2>/dev/null
		hostapd -B -P /tmp/wifi/$ifc.pid -f /tmp/wifi/$ifc.log $c && mlog "Wi-Fi $sec: started on $ifc (channel $ch, $se)" || mlog "Wi-Fi $sec: hostapd failed (see /tmp/wifi/$ifc.log)"
	done
	rm -f /tmp/wifi/settings
}

modem_stop() { # before the restart: end the data call, check the protected data one last time
	: > $T/stop	# modem_keep: no reconnect from here on
	c=$(cat $T/cid 2>/dev/null)
	[ -n "$c" ] && [ "$(modem_state)" = 4 ] && cli --data_call_deact "$c" > /dev/null && mlog "data call ended"
	[ -e $T/sigs ] && { modem_protected && mlog "protected data unchanged" || mlog "PROTECTED DATA CHANGED (memory copy only; the originals were never writable)"; }
}
