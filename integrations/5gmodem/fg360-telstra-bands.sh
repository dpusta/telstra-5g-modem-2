#!/bin/sh
# Called only by bands.sh for the Telstra netifd owner. All MIPC access
# goes through the port's wrappers, which share a lock with telstra-monitor.
set -f
get() { uci -q get "network.wan.$1"; }
[ "$(get proto)" = telstra ] || exit 1

read_mode() {
	TELSTRA_WAIT=5 /usr/sbin/telstra-at 'AT+ERAT?' | tr -d '\r ' |
		awk -F, '/^\+ERAT:/ && $3 ~ /^(3|15|19|21)$/ { print $3; exit }'
}

valid_mask() {
	case "$1" in *[!0-9A-F\ ]*) return 1 ;; esac
	[ "${#1}" = 59 ] && printf '%s\n' "$1" | grep -Eq '^[0-9A-F]{8} [0-9A-F]{8} [0-9A-F]{16} [0-9A-F]{24}$'
}

read_mask() {
	local value
	value=$(TELSTRA_WAIT=6 /usr/sbin/telstra-at "${1:-AT+EPBSEH?}" | tr -d '\000\r" ' |
		sed -n 's/^+EPBSEH://p' | tr 'a-f,' 'A-F ' |
		# FG360 omits the high LTE word when no band above B32 is enabled.
		sed -E 's/^([0-9A-F]{8} [0-9A-F]{8} [0-9A-F]{8}) ([0-9A-F]{24})$/\100000000 \2/')
	valid_mask "$value" && printf '%s\n' "$value"
}

# All four masks have the low 32-bit word first. Query capabilities
# separately: the active selection may be a strict subset after reboot.
codec() {
	local action="$1" arg
	shift
	for arg in "$@"; do
		case "$arg" in 2g=*|3g=*|lte=*|nsa=*) ;; *) return 1 ;; esac
	done
	ALL="$all" CUR="$current" VIEW="$action" awk -f /usr/libexec/telstra/epbseh.awk "$@"
}

snapshot() {
	current=$(read_mask) || return 1
	all=$(read_mask 'AT+EPBSEH=?') || all=$(get band_mask_all | tr a-f A-F)
	valid_mask "$all" || return 1
	view=$(codec 1) && [ -n "$view" ]
}

manual() {
	[ "$(get band_steer)" != 1 ] && [ -x /usr/sbin/telstra-bands ] &&
		[ -x /usr/libexec/telstra/telstra-bands ]
}

cell_state() {
	TELSTRA_WAIT=5 /usr/sbin/telstra-at 'AT+EMMCHLCK?' | tr -d '\000\r ' |
	awk -F, '
	/^\+EMMCHLCK:0$/ { print "off"; exit }
	$1=="+EMMCHLCK:1" && $2=="7" && $3=="0" && $4~/^[0-9]+$/ && $4+0<=46589 &&
	$5~/^[0-9]+$/ && $5+0<=503 && (NF==5 || (NF==6 && $6=="0")) {
		print "cell", $4, $5; exit
	}'
}

cell_write() {
	local prior wanted actual
	manual || return 1
	prior=$(cell_state)
	[ -n "$prior" ] || return 1
	case "$1:$#" in
		off:1) wanted=off; set -- unlock ;;
		cell:3) wanted="cell $2 $3"; set -- lte-cell "$2" "$3" ;;
		*) return 1 ;;
	esac
	[ "$prior" != "$wanted" ] || return 0
	TELSTRA_WAIT=15 /usr/sbin/telstra-bands "$@" >/dev/null || return 1
	for delay in 0 1 1; do
		[ "$delay" = 0 ] || sleep 1
		actual=$(cell_state)
		[ "$actual" != "$wanted" ] || return 0
	done
	return 1
}

write_mask() {
	local next actual steering
	manual && snapshot || return 1
	next=$(codec 0 "$@") && valid_mask "$next" || return 1
	[ "$next" != "$current" ] || return 0
	manual && [ "$(read_mask)" = "$current" ] || return 1
	TELSTRA_WAIT=15 /usr/sbin/telstra-bands $next >/dev/null || return 1
	for delay in 0 1 1; do
		[ "$delay" = 0 ] || sleep "$delay"
		actual=$(read_mask) && [ "$actual" = "$next" ] && break
	done
	if [ "$actual" != "$next" ]; then
		# Never persist a partial application.
		if [ -n "$actual" ] && [ "$actual" != "$current" ] && manual; then
			TELSTRA_WAIT=15 /usr/sbin/telstra-bands $current >/dev/null
			[ "$(read_mask)" = "$current" ] || logger -t telstra-radio 'Band restore unconfirmed'
		fi
		return 1
	fi
	manual && [ "$(get proto)" = telstra ] && [ -z "$(uci -q changes network)" ] || return 1
	# Persist only verified masks. The port reapplies them at netifd setup.
	steering=$(CUR="$next" ALL="$all" VIEW=0 awk -f /usr/libexec/telstra/epbseh.awk lte=default) || return 1
	valid_mask "$steering" || return 1
	uci -q set "network.wan.band_mask_all=$steering" &&
		uci -q set "network.wan.band_mask=$next" && uci -q commit network || return 1
	if [ "$(get auto)" != 0 ] && [ "$(uci -q get '5gmodem.@5gmodem[0].airplane')" != 1 ]; then
		ubus call telstra-cell reconnect | jsonfilter -e '@.ok' | grep -qx true
	fi
}

case "$1" in
	mgmtinfo) echo '{"source":"vendor"}'; exit ;;
	getmode) read_mode; exit ;;
	getsupportedmodes) printf '21 Auto\n19 LTE/NR\n15 NR\n3 LTE\n'; exit ;;
	getcelllock) state=$(cell_state); [ -n "$state" ] && echo "$state"; exit $? ;;
	setmode|setmodelive|setbands|setall|setcelllock|setbands5gnsa|setbands5gsa|setbands2g|setbands3g)
		exec 6>/tmp/5gmodem/telstra-write.lock || exit 1
		flock -n 6 || exit 1
		[ -z "$(uci -q changes network)" ] || exit 1
		case "$1" in
			setmode|setmodelive)
				case "$2" in 3|15|19|21) ;; *) exit 1 ;; esac
				ubus -t 45 call telstra-cell set_mode "{\"mode\":$2}" | jsonfilter -e '@.ok' | grep -qx true || exit 1
				for delay in 0 1 1; do
					[ "$delay" = 0 ] || sleep "$delay"
					mode=$(read_mode)
					[ "$mode" = "$2" ] && break
				done
				[ "$mode" = "$2" ] && [ "$(get proto)" = telstra ] || exit 1
				uci -q set "network.wan.rat_mode=$2" && uci -q commit network
				exit $? ;;
			setcelllock) shift; cell_write "$@"; exit $? ;;
			setbands) write_mask "lte=$2"; exit $? ;;
			setbands2g) write_mask "2g=$2"; exit $? ;;
			setbands3g) write_mask "3g=$2"; exit $? ;;
			setbands5gnsa|setbands5gsa) write_mask "nsa=$2"; exit $? ;;
			setall)
				shift
				keys=; errors=
				for arg in "$@"; do
					k=${arg%%=*}
					case "$k" in lte|nsa|2g|3g) ;; *) k=unknown ;; esac
					keys="${keys}${keys:+,}\"$k\""
					errors="${errors}${errors:+,}{\"what\":\"$k\",\"why\":\"rejected\"}"
				done
				if write_mask "$@"; then errors=; else keys=; [ -n "$errors" ] || errors='{"what":"unknown","why":"rejected"}'; fi
				printf '{"id":"%s","state":"done","takeover":0,"applied":[%s],"failed":[%s]}\n' "$$" "$keys" "$errors"
				exit ;;
		esac ;;
	getbands*|getsupportedbands*)
		snapshot || exit 1
		case "$1" in getsupported*) prefix=supported ;; *) prefix=enabled ;; esac
		case "$1" in *bands) suffix= ;; *bands2g) suffix=2g ;; *bands3g) suffix=3g ;; *bands5gnsa|*bands5gsa) suffix=5gnsa ;; *) exit 1 ;; esac
		printf '{%s}\n' "${view#,}" | jsonfilter -e "@.$prefix$suffix[*]$([ "$prefix" != supported ] || echo .band)" | xargs
		exit ;;
	json|jsonrefresh|mgmtjson) ;;
	*) exit 1 ;;
esac
[ "$1" != mgmtjson ] || printf '{"source":"vendor","bands":'
printf '{"modem":"Fibocom FG360"'
mode=$(read_mode)
if [ -n "$mode" ]; then
	printf ',"currentmode":"%s","modes":[{"id":"21","label":"Auto"},{"id":"19","label":"LTE/NR"},{"id":"15","label":"NR"},{"id":"3","label":"LTE"}]' "$mode"
fi
if snapshot; then
	manual || printf ',"readonly":true,"mode_writable":true'
	printf '%s' "$view"
else
	printf ',"nobandctl":true'
fi
if manual; then
	state=$(cell_state)
	[ -z "$state" ] || printf ',"celllock":"%s"' "$state"
fi
printf '}'
[ "$1" != mgmtjson ] || printf '}'
echo
