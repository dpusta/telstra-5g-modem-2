#!/bin/sh
# Accept literals only, including compressed IPv6. No DNS, masks or zone IDs.
telstra_numeric() {
	case "$1" in ''|*[!0-9a-fA-F.:]*) return 1 ;; esac
	[ "${#1}" -le 45 ] || return 1
	awk -v addr="$1" '
	function v4(s, a,i) {
		if (split(s,a,"[.]") != 4) return 0
		for (i=1;i<=4;i++)
			if (a[i] !~ /^(0|[1-9][0-9]?[0-9]?)$/ || a[i]+0>255) return 0
		return 1
	}
	function groups(s, a,n,i) {
		if (!length(s)) return 0
		n=split(s,a,":")
		for (i=1;i<=n;i++) if (a[i] !~ /^[0-9a-fA-F]+$/ || length(a[i])>4) return 99
		return n
	}
	BEGIN {
		if (!index(addr,":")) exit !v4(addr)
		if (index(addr,".")) {
			tail=addr
			sub(/^.*:/,"",tail)
			if (!v4(tail)) exit 1
			addr=substr(addr,1,length(addr)-length(tail)) "0:0"
		}
		k=index(addr,"::")
		if (!k) exit (groups(addr)!=8)
		exit (groups(substr(addr,1,k-1))+groups(substr(addr,k+2))>=8)
	}'
}

# Probe numeric targets on the cellular interface only. A DNS outage or
# a blocked international destination alone must not tear down the PDP.
telstra_reachable() {
	local dev="$1" family="$2" ip extra="${3:-}"
	case "$dev" in ccmni[0-9]*) ;; *) return 1 ;; esac
	case "${dev#ccmni}" in *[!0-9]*) return 1 ;; esac
	if [ "$family" != ipv6 ]; then
		for ip in 1.1.1.1 8.8.8.8; do
			ping -c 1 -W 2 -I "$dev" "$ip" >/dev/null 2>&1 && { telstra_probe=$ip; return 0; }
		done
	fi
	if [ "$family" != ipv4 ]; then
		for ip in 2606:4700:4700::1111 2001:4860:4860::8888; do
			ping6 -c 1 -W 2 -I "$dev" "$ip" >/dev/null 2>&1 && { telstra_probe=$ip; return 0; }
		done
	fi
	if telstra_numeric "$extra"; then
		case "$extra" in
			*:*) [ "$family" != ipv4 ] && ping6 -c 1 -W 2 -I "$dev" "$extra" >/dev/null 2>&1 ;;
			*) [ "$family" != ipv6 ] && ping -c 1 -W 2 -I "$dev" "$extra" >/dev/null 2>&1 ;;
		esac && { telstra_probe=$extra; return 0; }
	fi
	return 1
}

# A timeout or contention with a foreground command is not loss of service.
telstra_registration() {
	case "$1" in
		*MIPC_NW_REGISTER_STATE_HOME*|*MIPC_NW_REGISTER_STATE_ROAMING*) lost=0 ;;
		*MIPC_NW_REGISTER_STATE_*) lost=$((lost + 1)) ;;
		*) lost=0 ;;
	esac
}

# Silence can mean ICMP filtering, a restricted network or VPN policy.
# Until a probe succeeds, require local evidence of loss.
# No main-table default route is required on a standby uplink.
# Return 0 for loss, 1 for an address, 2 if the address query failed.
telstra_link_lost() {
	local dev="$1" family="$2" addresses
	[ -d "/sys/class/net/$dev" ] || return 0
	[ "$(cat "/sys/class/net/$dev/carrier" 2>/dev/null)" = 0 ] && return 0
	addresses=$(ip -o addr show dev "$dev" scope global 2>/dev/null) || return 2
	printf '%s\n' "$addresses" | awk -v family="$family" '
		/ (tentative|dadfailed)( |$)/ { next }
		$3 == "inet" && family != "ipv6" { found=1 }
		$3 == "inet6" && family != "ipv4" { found=1 }
		END { exit found ? 1 : 0 }'
}

telstra_data_check() {
	local dev="$1" family="$2" file="/sys/class/net/$1/statistics/rx_packets" rx
	rx=$(cat "$file") || return 1
	if [ "$rx" != "$rx0" ] && [ "${probe_seen:-0}" = 1 ]; then
		dead=0
	elif telstra_reachable "$dev" "$family" "${3:-}"; then
		probe_seen=1
		dead=0
	elif [ "$rx" != "$rx0" ] || [ "$(cat "$file")" != "$rx" ]; then
		dead=0
	elif [ "${probe_seen:-0}" != 1 ] && ! telstra_link_lost "$dev" "$family"; then
		dead=0
	else
		dead=$((dead + 1))
	fi
	rx0=$(cat "$file")
	[ "$dead" -lt 2 ]
}
