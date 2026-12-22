#!/bin/sh
# Probe numeric targets on the cellular interface only. A DNS outage or
# a blocked international destination alone must not tear down the PDP.
telstra_reachable() {
	local dev="$1" family="$2" ip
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
# Confirm local link loss before treating failed probes as a dead PDP.
# No main-table default route is required on a standby uplink.
telstra_link_lost() {
	local dev="$1" family="$2" addresses
	[ -d "/sys/class/net/$dev" ] || return 0
	[ "$(cat "/sys/class/net/$dev/carrier" 2>/dev/null)" = 0 ] && return 0
	addresses=$(ip -o addr show dev "$dev" scope global 2>/dev/null) || return 1
	printf '%s\n' "$addresses" | awk -v family="$family" '
		/ (tentative|dadfailed)( |$)/ { next }
		$3 == "inet" && family != "ipv6" { found=1 }
		$3 == "inet6" && family != "ipv4" { found=1 }
		END { exit found ? 1 : 0 }'
}

telstra_data_check() {
	local dev="$1" family="$2" file="/sys/class/net/$1/statistics/rx_packets" rx
	rx=$(cat "$file") || return 1
	if [ "$rx" != "$rx0" ] || telstra_reachable "$dev" "$family"; then
		dead=0
	elif [ "$(cat "$file")" != "$rx" ] || ! telstra_link_lost "$dev" "$family"; then
		dead=0
	else
		dead=$((dead + 1))
	fi
	rx0=$(cat "$file")
	[ "$dead" -lt 2 ]
}
