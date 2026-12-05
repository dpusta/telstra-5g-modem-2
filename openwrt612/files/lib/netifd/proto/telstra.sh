#!/bin/sh
# Mobile internet for this router. Same order as the tested connection: modem ready, data unchanged, radio on, SIM ready, network, connect
[ -n "$INCLUDE_ONLY" ] || { . /lib/functions.sh; . ../netifd-proto.sh; init_proto "$@"; }
proto_telstra_init_config() {
	no_device=1
	available=1
	proto_config_add_string apn
	proto_config_add_boolean roaming
	proto_config_add_string band_mask
	proto_config_add_int rat_mode
	proto_config_add_defaults
}
tnow() { cut -d. -f1 /proc/uptime; }
tfail() { # interface, code, [block]
	echo "stopped: $2"; proto_notify_error "$1" "$2"
	if [ "$3" = block ]; then proto_block_restart "$1"; else sleep 15; fi
	proto_setup_failed "$1"
}
tprotected() { /usr/sbin/telstra-sigs | cmp -s - /tmp/telstra/sigs; }
proto_telstra_setup() {
	local interface="$1" apn roaming band_mask rat_mode t s r ifn a mtu d
	json_get_vars apn roaming band_mask rat_mode $PROTO_DEFAULT_OPTIONS
	apn=${apn:-internet}
	rat_mode=${rat_mode:-21}
	echo "$apn" | grep -qE '^[A-Za-z0-9._-]{1,63}$' || { tfail "$interface" BAD_APN block; return 1; }
	[ -e /tmp/telstra/OK ] || { tfail "$interface" MODEM_DATA_NOT_READY block; return 1; }
	t=$(tnow); while [ "$(/usr/sbin/telstra-state)" != 4 ]; do [ $(( $(tnow) - t )) -ge 90 ] && { tfail "$interface" MODEM_NOT_READY; return 1; }; sleep 1; done
	# the modem must not transmit if its protected data changed
	tprotected || { /etc/init.d/telstra-modem stop; tfail "$interface" PROTECTED_DATA_CHANGED block; return 1; }
	radio() { telstra-cli --nw_radio_state_get | grep -o 'MIPC_NW_RADIO_STATE_[A-Z]*' | tail -n 1; }
	if [ "$(radio)" != MIPC_NW_RADIO_STATE_ON ]; then
		TELSTRA_WAIT=75 telstra-cli --nw_radio_state_set 1 > /dev/null
		t=$(tnow); while [ "$(radio)" != MIPC_NW_RADIO_STATE_ON ]; do [ $(( $(tnow) - t )) -ge 60 ] && { tfail "$interface" RADIO_NOT_ON; return 1; }; sleep 2; done
	fi
	telstra-cli --check_ia "$apn" "$rat_mode" 3 3 0 > /dev/null
	if [ -n "$band_mask" ] && [ -x /usr/sbin/telstra-bands ]; then
		# shellcheck disable=SC2086
		/usr/sbin/telstra-bands $band_mask > /dev/null || echo "warn: telstra-bands failed"
	fi
	t=$(tnow); while :; do
		s=$(telstra-cli --show_sim_status | grep -o 'MIPC_SIM_STATUS_[A-Z_]*' | tail -n 1)
		case "$s" in
			MIPC_SIM_STATUS_COMPLETE_READY) break;;
			*_SIM_PIN|*_SIM_PUK) tfail "$interface" SIM_LOCKED block; return 1;;
		esac
		[ $(( $(tnow) - t )) -ge 60 ] && { [ "$s" = MIPC_SIM_STATUS_NOT_INSERT ] && tfail "$interface" NO_SIM || tfail "$interface" SIM_NOT_READY; return 1; }
		sleep 3
	done
	t=$(tnow); while :; do
		s=$(telstra-cli --check_nw_status | grep -o 'MIPC_NW_REGISTER_STATE_[A-Z_]*' | tail -n 1)
		case "$s" in
			MIPC_NW_REGISTER_STATE_HOME) break;;
			MIPC_NW_REGISTER_STATE_ROAMING) [ "$roaming" = 1 ] && break; tfail "$interface" ROAMING_NOT_ALLOWED; return 1;;
		esac
		[ $(( $(tnow) - t )) -ge 180 ] && { tfail "$interface" NO_NETWORK; return 1; }
		sleep 3
	done
	tprotected || { /etc/init.d/telstra-modem stop; tfail "$interface" PROTECTED_DATA_CHANGED block; return 1; }
	telstra-cli --data_call_deact_apn "$apn" > /dev/null
	r=$(telstra-cli --data_call_act "{\"apn\":\"$apn\",\"ip_type\":3,\"roaming_type\":3,\"auth_type\":0,\"user\":\"\",\"password\":\"\",\"mtu\":1500,\"mode\":1}")
	j() { echo "$r" | jsonfilter -e "@.$1" 2>/dev/null; }
	[ "$(j result)" = 0 ] || { tfail "$interface" CONNECTION_REFUSED; return 1; }
	ifn=$(j ifname); a=$(j v4_addr); mtu=$(j v4_mtu)
	j cid | tr -cd '0-9' > "/tmp/telstra/cid.$interface"
	echo "$ifn" | grep -qE '^ccmni[0-9]+$' && [ -e "/sys/class/net/$ifn" ] || { tfail "$interface" BAD_INTERFACE; return 1; }
	echo "$a" | grep -qE '^([0-9]{1,3}\.){3}[0-9]{1,3}$' || { tfail "$interface" NO_IPV4; return 1; }
	# IPv6 (6.12 build): the call (ip_type 3) may return only a link-local address; the global /64 comes in the
	# network's router advertisement. ccmni is ARPHRD_RAWIP (no hardware address): random interface IDs. A DHCPv6
	# child interface (odhcp6c) takes the RA and, with extendprefix, gives the /64 to the LAN (as OpenWrt's qmi does).
	P6="/proc/sys/net/ipv6/conf/$ifn"
	echo 0 > "$P6/disable_ipv6"; echo 3 > "$P6/addr_gen_mode"
	case "$mtu" in 1[2-5][0-9][0-9]) ip link set dev "$ifn" mtu "$mtu";; esac
	ip link set dev "$ifn" up
	echo "connected on $ifn"
	proto_init_update "$ifn" 1
	proto_set_keep 1
	proto_add_ipv4_address "$a" 32
	proto_add_ipv4_route 0.0.0.0 0
	# IPv6 default route over the point-to-point link: the carrier's router advertisement gives the /64 but no default
	# router (6.12 build, 2026-12-04: without this the router and the LAN had addresses but no IPv6 internet)
	proto_add_ipv6_route :: 0
	for d in "$(j v4_dns1)" "$(j v4_dns2)"; do echo "$d" | grep -qE '^([0-9]{1,3}\.){3}[0-9]{1,3}$' && proto_add_dns_server "$d"; done
	proto_send_update "$interface"
	json_init
	json_add_string name "${interface}_6"
	json_add_string ifname "@$interface"
	json_add_string proto dhcpv6
	json_add_string extendprefix 1
	proto_add_dynamic_defaults
	json_add_string zone "$(fw4 -q network "$interface" 2>/dev/null || fw3 -q network "$interface" 2>/dev/null)"
	json_close_object
	ubus call network add_dynamic "$(json_dump)"
	proto_run_command "$interface" /usr/sbin/telstra-monitor "$ifn"
}
proto_telstra_teardown() {
	local interface="$1" c
	proto_kill_command "$interface"
	c=$(cat "/tmp/telstra/cid.$interface" 2>/dev/null)
	[ -n "$c" ] && [ "$(/usr/sbin/telstra-state)" = 4 ] && telstra-cli --data_call_deact "$c" > /dev/null
	rm -f "/tmp/telstra/cid.$interface"
}
[ -n "$INCLUDE_ONLY" ] || add_protocol telstra
