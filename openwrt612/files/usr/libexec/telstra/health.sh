#!/bin/sh
# Probe numeric targets on the cellular interface only. A DNS outage or
# a blocked international destination alone must not tear down the PDP.
telstra_reachable() {
	local dev="$1" family="$2" ip
	if [ "$family" != ipv6 ]; then
		for ip in 1.1.1.1 8.8.8.8 77.88.8.8; do
			ping -c 1 -W 2 -I "$dev" "$ip" >/dev/null 2>&1 && { telstra_probe=$ip; return 0; }
		done
	fi
	if [ "$family" != ipv4 ]; then
		for ip in 2606:4700:4700::1111 2001:4860:4860::8888 2a02:6b8::feed:0ff; do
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

telstra_data_check() {
	local dev="$1" family="$2" file="/sys/class/net/$1/statistics/rx_packets" rx
	rx=$(cat "$file") || return 1
	if [ "$rx" != "$rx0" ] || telstra_reachable "$dev" "$family"; then
		dead=0
	elif [ "$(cat "$file")" != "$rx" ]; then
		dead=0
	else
		dead=$((dead + 1))
	fi
	rx0=$(cat "$file")
	[ "$dead" -lt 2 ]
}
