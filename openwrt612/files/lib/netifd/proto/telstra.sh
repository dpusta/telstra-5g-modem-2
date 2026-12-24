#!/bin/sh
# Mobile internet for this router. Same order as the tested connection: modem ready, data unchanged, radio on, SIM ready, network, connect
[ -n "$INCLUDE_ONLY" ] || { . /lib/functions.sh; . ../netifd-proto.sh; init_proto "$@"; }
proto_telstra_init_config() {
	no_device=1
	available=1
	proto_config_add_string apn
	proto_config_add_string pdptype
	proto_config_add_string probe_target
	proto_config_add_string auth
	proto_config_add_string username
	proto_config_add_string password
	proto_config_add_boolean roaming
	proto_config_add_string lte_ca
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
	local lte_ca ca_result
	local probe_target probe_seen=0 pdptype iptype auth authid username password cid profile payload P6
	. /usr/libexec/telstra/health.sh
	. /usr/libexec/telstra/session.sh
	json_get_vars lte_ca apn probe_target pdptype auth username password roaming band_mask rat_mode $PROTO_DEFAULT_OPTIONS
	apn=${apn:-internet}
	pdptype=${pdptype:-ipv4v6}
	auth=${auth:-none}
	telstra_numeric "$probe_target" || probe_target=
	telstra_options || { tfail "$interface" BAD_PROFILE block; return 1; }
	rat_mode=${rat_mode:-21}
	echo "$apn" | grep -qE '^[A-Za-z0-9._-]{1,63}$' || { tfail "$interface" BAD_APN block; return 1; }
	[ -e /tmp/telstra/OK ] || { tfail "$interface" MODEM_DATA_NOT_READY block; return 1; }
	t=$(tnow); while [ "$(/usr/sbin/telstra-state)" != 4 ]; do [ $(( $(tnow) - t )) -ge 90 ] && { tfail "$interface" MODEM_NOT_READY; return 1; }; sleep 1; done
	# the modem must not transmit if its protected data changed
	tprotected || { /etc/init.d/telstra-modem stop; tfail "$interface" PROTECTED_DATA_CHANGED block; return 1; }
	radio() { telstra-cli --nw_radio_state_get | grep -o 'MIPC_NW_RADIO_STATE_[A-Z]*' | tail -n 1; }
	# Apply before registration. A running radio needs to re-register only
	# when the modem actually changed its regional carrier profile.
	case "$lte_ca" in extended) ;; *) lte_ca=factory ;; esac
	if ! ca_result=$(TELSTRA_WAIT=12 telstra-ca "$lte_ca"); then
		logger -t telstra "LTE CA $lte_ca failed, trying factory before dial"
		lte_ca=factory
		ca_result=$(TELSTRA_WAIT=12 telstra-ca factory) || {
			logger -t telstra "LTE CA state unknown, continuing dial"
			lte_ca=unknown
			ca_result=
		}
	fi
	if [ "$ca_result" = changed ]; then
		if [ "$(radio)" = MIPC_NW_RADIO_STATE_ON ]; then
			logger -t telstra "LTE CA $lte_ca changed, re-registering before dial"
			TELSTRA_WAIT=15 telstra-cli --nw_radio_state_set 0 >/dev/null
			t=$(tnow)
			while [ "$(radio)" = MIPC_NW_RADIO_STATE_ON ]; do
				[ $(( $(tnow) - t )) -lt 5 ] || break
				sleep 1
			done
		else
			logger -t telstra "LTE CA $lte_ca changed before radio enable"
		fi
	fi
	if [ "$(radio)" != MIPC_NW_RADIO_STATE_ON ]; then
		TELSTRA_WAIT=75 telstra-cli --nw_radio_state_set 1 > /dev/null
		t=$(tnow); while [ "$(radio)" != MIPC_NW_RADIO_STATE_ON ]; do [ $(( $(tnow) - t )) -ge 60 ] && { tfail "$interface" RADIO_NOT_ON; return 1; }; sleep 2; done
	fi
	if [ "$authid" = 0 ]; then
		telstra-cli --check_ia "$apn" "$rat_mode" "$iptype" "$iptype" > /dev/null
		case $? in
			0) ;;
			75) tfail "$interface" ATTACH_FAILED; return 1 ;;	# modem channel busy: try again
			*) echo "warn: could not set the attach profile" ;;	# the call below decides
		esac
	else
		# The vendor tool takes credentials only as arguments. /etc/init.d/telstra-proc hides them at boot; make sure.
		telstra_hide_args || { tfail "$interface" ATTACH_FAILED block; return 1; }
		telstra-cli --check_ia "$apn" "$rat_mode" "$iptype" "$iptype" "$username" "$password" "$authid" > /dev/null || { tfail "$interface" ATTACH_FAILED; return 1; }
	fi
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
	j() { printf '%s\n' "$r" | jsonfilter -e "@.$1" 2>/dev/null; }
	profile="$apn:$iptype:$rat_mode:$authid:$band_mask:$lte_ca"
	if [ "$ca_result" = unchanged ] && telstra_reuse; then
		probe_seen=1
		echo "reusing active call on $ifn"
	else
		payload=$(telstra_payload) && [ -n "$payload" ] || { tfail "$interface" BAD_PROFILE block; return 1; }
		telstra-cli --data_call_deact_apn "$apn" > /dev/null
		r=$(telstra-cli --data_call_act "$payload")
		[ "$(j result)" = 0 ] || { tfail "$interface" CONNECTION_REFUSED; return 1; }
		ifn=$(j ifname); a=$(j v4_addr); cid=$(j cid)
	fi
	mtu=$(j v4_mtu)
	[ "$iptype" != 2 ] || mtu=$(j v6_mtu)
	valid_device "$ifn" || { tfail "$interface" BAD_INTERFACE; return 1; }
	case "$cid" in ''|*[!0-9]*) tfail "$interface" BAD_INTERFACE; return 1 ;; esac
	echo "$cid" > "/tmp/telstra/cid.$interface"
	echo "$profile" > "/tmp/telstra/profile.$interface"
	if [ "$iptype" != 2 ] && ! valid_v4 "$a"; then
		[ "$iptype" = 3 ] && [ -n "$(j v6_addr)" ] || { tfail "$interface" NO_IPV4; return 1; }
		a=
	fi
	# IPv6 (6.12 build): the call (ip_type 3) may return only a link-local address; the global /64 comes in the
	# network's router advertisement. ccmni is ARPHRD_RAWIP (no hardware address): random interface IDs. A DHCPv6
	# child interface (odhcp6c) takes the RA and, with extendprefix, gives the /64 to the LAN (as OpenWrt's qmi does).
	P6="/proc/sys/net/ipv6/conf/$ifn"
	if [ "$iptype" = 1 ]; then
		echo 1 > "$P6/disable_ipv6"
	else
		echo 0 > "$P6/disable_ipv6"; echo 3 > "$P6/addr_gen_mode"
	fi
	case "$mtu" in 1[2-5][0-9][0-9]) ip link set dev "$ifn" mtu "$mtu";; esac
	ip link set dev "$ifn" up
	echo "connected on $ifn"
	proto_init_update "$ifn" 1
	proto_set_keep 1
	if [ "$iptype" != 2 ] && [ -n "$a" ]; then
		proto_add_ipv4_address "$a" 32
		proto_add_ipv4_route 0.0.0.0 0
		for d in "$(j v4_dns1)" "$(j v4_dns2)"; do valid_v4 "$d" && proto_add_dns_server "$d"; done
	fi
	# On this port RA supplies the prefix, but not a default router.
	if [ "$iptype" != 1 ]; then
		proto_add_ipv6_route :: 0
		for d in "$(j v6_dns1)" "$(j v6_dns2)"; do
			case "$d" in ''|::|*[!0-9a-fA-F:]*) ;; *:*) proto_add_dns_server "$d" ;; esac
		done
	fi
	proto_send_update "$interface"
	if [ "$iptype" != 1 ]; then
		json_init
		json_add_string name "${interface}_6"
		json_add_string ifname "@$interface"
		json_add_string proto dhcpv6
		json_add_string extendprefix 1
		proto_add_dynamic_defaults
		json_add_string zone "$(fw4 -q network "$interface" 2>/dev/null || fw3 -q network "$interface" 2>/dev/null)"
		json_close_object
		ubus call network add_dynamic "$(json_dump)"
	fi
	proto_run_command "$interface" /usr/sbin/telstra-monitor "$ifn" "$pdptype" "$probe_seen" "$probe_target"
}
proto_telstra_teardown() {
	local interface="$1" c
	proto_kill_command "$interface"
	c=$(cat "/tmp/telstra/cid.$interface" 2>/dev/null)
	[ -n "$c" ] && [ "$(/usr/sbin/telstra-state)" = 4 ] && telstra-cli --data_call_deact "$c" > /dev/null
	rm -f "/tmp/telstra/cid.$interface" "/tmp/telstra/profile.$interface"
}
[ -n "$INCLUDE_ONLY" ] || add_protocol telstra
