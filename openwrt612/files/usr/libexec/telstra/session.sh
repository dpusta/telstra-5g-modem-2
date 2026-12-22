# Only reuse an existing call owned by this interface. The vendor query
# reports the first active context (possibly IMS), never a list. It does
# not prove authentication, so authenticated calls always dial explicitly.
same_apn() {
	# Networks can append the standard operator identifier to the APN.
	local reported requested
	reported=$(printf '%s' "$1" | tr A-Z a-z)
	requested=$(printf '%s' "$2" | tr A-Z a-z)
	case "$reported" in
		"$requested"|"$requested".mnc[0-9][0-9][0-9].mcc[0-9][0-9][0-9].gprs) return 0 ;;
	esac
	return 1
}

telstra_reuse() {
	local previous active
	[ "$auth" = none ] || return 1
	previous=$(cat "/tmp/telstra/cid.$interface" 2>/dev/null) || return 1
	case "$previous" in ''|*[!0-9]*) return 1 ;; esac
	[ "$(cat "/tmp/telstra/profile.$interface" 2>/dev/null)" = "$profile" ] || return 1
	active=$(TELSTRA_WAIT=5 telstra-cli --data_call_get 0) || return 1
	r="$active"
	[ "$(j CID)" = "$previous" ] && same_apn "$(j APN)" "$apn" &&
		[ "$(j PDP_TYPE)" = "$iptype" ] || return 1
	ifn=$(j iface)
	valid_device "$ifn" || return 1
	a=$(j v4_addr)
	if [ "$iptype" != 2 ]; then
		valid_v4 "$a" && ip -4 -o addr show dev "$ifn" | grep -Fq " inet $a/" || return 1
	fi
	if [ "$iptype" != 1 ]; then
		[ "$(j v6_count)" -gt 0 ] 2>/dev/null &&
			ip -6 -o addr show dev "$ifn" scope global | grep -q ' inet6 ' || return 1
	fi
	telstra_link_lost "$ifn" "$pdptype" && return 1
	telstra_reachable "$ifn" "$pdptype" "$probe_target" || return 1
	cid="$previous"
}

valid_device() {
	printf '%s\n' "$1" | grep -qE '^ccmni[0-9]+$' && [ -e "/sys/class/net/$1" ]
}
valid_v4() {
	[ "$1" != 0.0.0.0 ] && printf '%s\n' "$1" | awk -F. '
		NF != 4 { exit 1 }
		{ for (i=1;i<=4;i++) if ($i !~ /^[0-9]+$/ || $i>255) exit 1 }
		END { if (NR!=1) exit 1 }'
}

telstra_options() {
	case "$pdptype" in ipv4) iptype=1 ;; ipv6) iptype=2 ;; ipv4v6) iptype=3 ;; *) return 1 ;; esac
	case "$auth" in
		none) authid=0; username=; password= ;;
		pap) authid=1 ;;
		chap) authid=2 ;;
		*) return 1 ;;
	esac
	[ "$authid" = 0 ] && return 0
	[ -n "$username" ] && [ -n "$password" ] &&
		[ "${#username}" -le 63 ] && [ "${#password}" -le 63 ] || return 1
	! printf '%s' "$username$password" | LC_ALL=C grep -q '[^ -~]' || return 1
	case "$username$password" in *'
'*) return 1 ;; esac
	return 0
}

# Build JSON separately so the netifd request and defaults survive intact.
telstra_payload() (
	json_init
	json_add_string apn "$apn"
	json_add_int ip_type "$iptype"
	json_add_int roaming_type "$iptype"
	json_add_int auth_type "$authid"
	json_add_string username "$username"
	json_add_string password "$password"
	json_add_int mtu 1500
	json_add_int mode 1
	json_dump
)

# With hidepid=2 only root can see other users' processes, so not their arguments either.
telstra_args_hidden() { grep -qE '^proc /proc proc [^ ]*hidepid=(2|invisible)' /proc/mounts; }
telstra_hide_args() {
	telstra_args_hidden || { mount -o remount,hidepid=2 /proc && telstra_args_hidden; }
}
