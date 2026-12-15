#!/bin/sh
# Memory system only: start the modem from checked COPIES, test one connection from the router itself, then turn the modem off.
# Stops at the first problem. Prints no addresses, SIM or device numbers.
export PATH=/usr/sbin:/usr/bin:/sbin:/bin
umask 077
exec > /tmp/modem-test.log 2>&1 < /dev/null
V=/opt/telstra; BOOT=/sys/kernel/ccci/boot; APN=internet; DEVS="/dev/ccci_fs /dev/ccci_monitor /dev/ttyCMIPC0"; IFOK='^ccmni[0-9][0-9]*$'; TB=90; TO=90; TS=75; TR=150; LIM=25
[ "${MT_VM:-}" = 1 ] && { BOOT=/tmp/fakeboot; DEVS=""; TB=8; TO=5; TS=6; TR=8; }
PRIV=/tmp/modem-private.log; : > $PRIV
NA=""; MD=""; FS=""; CID=""; IFN=""
say() { echo "$(cut -d. -f1 /proc/uptime)s $*"; echo "rammodem: $*" > /dev/kmsg; }
cli() { LD_LIBRARY_PATH=$V/lib timeout $LIM $V/bin/mipc_wan_cli "$@" 2>> $PRIV; }
now() { cut -d. -f1 /proc/uptime; }
md() { cut -c5 "$BOOT" 2>/dev/null; }
alive() { [ -n "$1" ] && kill -0 "$1" 2>/dev/null; }
# everything that must never change: calibration, IMEI, Wi-Fi/MAC data, Fibocom data and the activation partition's copy
sigs() {
	(cd /mnt/vendor/nvdata/md/NVRAM && find CALIBRAT NVD_IMEI -type f -exec sha256sum {} + | sort -k 2)
	(cd /mnt/vendor && find nvcfg fibonv -type f -exec sha256sum {} + | sort -k 2); sha256sum /ram/modem/block/proinfo
}
off() {
	[ -n "$CID" ] && alive "$MD" && cli --data_call_deact "$CID" >> $PRIV
	[ -n "$IFN" ] && { ip route flush dev "$IFN"; ip addr flush dev "$IFN"; }
	alive "$NA" && kill "$NA"
	if alive "$MD"; then
		kill "$MD"; i=0; while alive "$MD" && [ $i -lt 5 ]; do sleep 1; i=$((i+1)); done; alive "$MD" && kill -9 "$MD"
		i=0; while [ "$(md)" = 4 ] && [ $i -lt 20 ]; do sleep 1; i=$((i+1)); done
		[ "$(md)" = 4 ] && say "FAIL the modem still reports that it is on" || say "modem is off"
	fi
	alive "$NA" && kill -9 "$NA"; alive "$FS" && kill -9 "$FS"
}
fin() { off; say "finished"; exit "$1"; }
fail() { say "FAIL $*"; fin 1; }
same() { sigs > /tmp/modem.now && cmp -s /tmp/modem.before /tmp/modem.now || fail "IMEI, calibration or activation copies changed ($1)"; say "IMEI, calibration and activation copies unchanged ($1)"; }

# --- 1. nothing starts unless all of this is true
[ "$(awk '$2=="/"{t=$3} END{print t}' /proc/mounts)" = tmpfs ] || fail "not running from memory"
[ -e /ram/modem/OK ] || fail "the modem copies are not complete"
[ "$(ls /sys/fs/ext4)" = features ] || fail "a storage filesystem is active"
n=0; c=0; for d in /sys/class/block/*; do case ${d##*/} in ram*|zram*) continue;; loop*) [ "$(cat $d/size)" = 0 ] && continue;; esac; c=$((c+1)); [ "$(cat $d/ro)" = 1 ] || n=$((n+1)); done
[ $n = 0 ] && [ $c -gt 0 ] || fail "storage is not locked"
for t in iptables ip6tables; do
	for ch in INPUT FORWARD; do [ "$($t -S $ch | head -n 1)" = "-P $ch DROP" ] || fail "$t does not block $ch by default"; done
	$t -S | grep -q ccmni && fail "$t has a rule for the mobile interface"
done
k=0; while read -r h p; do
	case "$p" in usr/bin/*) f=$V/bin/${p##*/};; *) f=$V/lib/${p##*/};; esac
	g=$(sha256sum "$f" | cut -d' ' -f1); case ",$h," in *",$g,"*) ;; *) fail "${p##*/} is not the expected file";; esac; k=$((k+1))
done < /ram/modem.list
[ $k -ge 5 ] || fail "the modem file list is empty"
for d in $DEVS; do [ -c $d ] || fail "$d does not exist"; done
[ "$(md)" = 4 ] && fail "the modem is already on"
pidof ccci_mdinit ccci_fsd mtk_netagent nvram_daemon >/dev/null && fail "a modem program is already running"
# the only raw "partitions" the programs can find by name are ordinary files in memory
mkdir -p /dev/block /data/ccci_cfg
for p in nvram para proinfo; do [ -L /dev/block/$p ] || ln -s /ram/modem/block/$p /dev/block/$p; [ "$(readlink /dev/block/$p)" = /ram/modem/block/$p ] && [ -f /dev/block/$p ] || fail "/dev/block/$p is not a memory copy"; done
[ "$(ls /dev/block | wc -l)" = 3 ] || fail "unexpected entries in /dev/block"
sigs > /tmp/modem.before; [ "$(grep -cE '^[0-9a-f]{64} ' /tmp/modem.before)" -ge 4 ] || fail "could not record the copies"
sha256sum /ram/modem/block/nvram /ram/modem/block/para > /tmp/modem.raw
say "start: copies, storage lock, firewall and programs checked (modem state $(md))"

# --- 2. start the modem
rm -f /tmp/nvram_init
LD_LIBRARY_PATH=$V/lib timeout 30 $V/bin/nvram_daemon >> $PRIV 2>&1
[ "$(head -c 1 /tmp/nvram_init 2>/dev/null)" = 1 ] || fail "nvram_daemon did not report ready"
same "after nvram_daemon"
( LD_LIBRARY_PATH=$V/lib exec $V/bin/ccci_fsd 0 2 0 ) >> $PRIV 2>&1 & FS=$!
sleep 2; alive $FS || fail "ccci_fsd stopped"
( LD_LIBRARY_PATH=$V/lib exec $V/bin/ccci_mdinit 0 ) >> $PRIV 2>&1 & MD=$!
i=0; while [ "$(md)" != 4 ]; do
	alive $MD || fail "ccci_mdinit stopped"; alive $FS || fail "ccci_fsd stopped"
	[ "$(md)" = 5 ] && fail "the modem reported an internal error (state 5)"
	[ $i -ge $TB ] && fail "the modem was not ready after ${TB}s (state $(md))"
	sleep 1; i=$((i+1))
done
say "MODEM READY after ${i}s"
same "modem ready"

# --- 3. radio, SIM and home network
mkdir -p /var/run/ubus; [ -e /var/run/ubus.sock ] || ln -s /var/run/ubus/ubus.sock /var/run/ubus.sock
( LD_LIBRARY_PATH=$V/lib exec $V/bin/mtk_netagent ) >> $PRIV 2>&1 & NA=$!
sleep 3; alive $NA || fail "mtk_netagent stopped"
# same order as the original firmware: the radio must be on before the SIM can become ready
radio() { cli --nw_radio_state_get | grep -o 'MIPC_NW_RADIO_STATE_[A-Z]*' | tail -n 1; }
r0=$(radio); say "radio at first: ${r0:-no answer}"
t=$(now)
if [ "$r0" != MIPC_NW_RADIO_STATE_ON ]; then
	LIM=75; cli --nw_radio_state_set 1 >> $PRIV; LIM=25
	while [ "$(radio)" != MIPC_NW_RADIO_STATE_ON ]; do [ $(( $(now) - t )) -ge $TO ] && fail "the radio did not turn on"; sleep 2; done
fi
say "RADIO ON after $(( $(now) - t ))s"; same "radio on"
cli --check_ia $APN 21 3 3 0 >> $PRIV
s=""
sim_wait() { # seconds
	t=$(now); last=""
	while :; do
		c=$(now); s=$(cli --show_sim_status | grep -o 'MIPC_SIM_STATUS_[A-Z_]*' | tail -n 1)
		[ "$s" = "$last" ] || { say "SIM status: ${s:-no answer} (the request took $(( $(now) - c ))s)"; last=$s; }
		case "$s" in *_SIM_PIN|*_SIM_PUK) fail "the SIM needs a PIN or PUK; nothing was entered";; MIPC_SIM_STATUS_COMPLETE_READY) return 0;; esac
		alive $MD && alive $FS && alive $NA && [ "$(md)" = 4 ] || fail "the modem or a program stopped"
		[ $(( $(now) - t )) -ge "$1" ] && return 1
		sleep 3
	done
}
sim_wait $TS || fail "the SIM was not ready (${s:-no answer})"
say "SIM ready"; same "SIM ready"
t=$(now); s=""; while :; do
	s=$(cli --check_nw_status | grep -o 'MIPC_NW_REGISTER_STATE_[A-Z_]*' | tail -n 1)
	case "$s" in MIPC_NW_REGISTER_STATE_HOME) break;; *ROAMING*) fail "roaming is not allowed in this test";; esac
	alive $MD && alive $FS && alive $NA || fail "a modem program stopped"; [ "$(md)" = 4 ] || fail "the modem stopped (state $(md))"
	[ $(( $(now) - t )) -ge $TR ] && fail "no home network (${s:-no answer})"; sleep 3
done
say "HOME NETWORK after $(( $(now) - t ))s"; same "registered"
{ cli --nw_get_rat; cli --show_register_detail; } >> $PRIV

# --- 4. one connection, used only by the router itself
r=$(cli --data_call_act "{\"apn\":\"$APN\",\"ip_type\":3,\"roaming_type\":3,\"auth_type\":0,\"user\":\"\",\"password\":\"\",\"mtu\":1500,\"mode\":1}"); echo "$r" >> $PRIV
j() { echo "$r" | jsonfilter -e "@.$1" 2>/dev/null; }
[ "$(j result)" = 0 ] || fail "the connection was refused (result $(j result | tr -cd '0-9' | head -c 10))"
CID=$(j cid | tr -cd '0-9'); ifn=$(j ifname); a=$(j v4_addr); d=$(j v4_dns1)
echo "$ifn" | grep -q "$IFOK" && [ -e "/sys/class/net/$ifn" ] || fail "unexpected interface name"
echo "$a" | grep -qE '^([0-9]{1,3}\.){3}[0-9]{1,3}$' || fail "no IPv4 address was given"
IFN=$ifn; echo 1 > /proc/sys/net/ipv6/conf/$IFN/disable_ipv6
for t in iptables ip6tables; do for ch in INPUT FORWARD; do [ "$($t -S $ch | head -n 1)" = "-P $ch DROP" ] || fail "$t stopped blocking $ch"; done; done
ip link set "$IFN" up && ip addr add "$a/32" dev "$IFN" && ip route add default dev "$IFN" || fail "could not set up $IFN"
say "CONNECTED on $IFN (IPv4 address received)"; same "connected"
if [ "${MT_VM:-}" != 1 ]; then
	p=0; for h in 1.1.1.1 8.8.8.8; do x=$(ping -c 5 -W 3 -I "$IFN" $h | sed -n 's/.* \([0-9]*\) packets received.*/\1/p'); say "ping $h: ${x:-0} of 5 answered"; p=$((p+${x:-0})); done
	[ $p -gt 0 ] || fail "no internet replies"
	if echo "$d" | grep -qE '^([0-9]{1,3}\.){3}[0-9]{1,3}$' && nslookup openwrt.org "$d" >> $PRIV 2>&1; then say "DNS works"; else say "NOTE DNS did not answer"; fi
	say "INTERNET WORKS"
fi
alive $MD && alive $FS && alive $NA && [ "$(md)" = 4 ] || fail "the modem or a program stopped during the test"
same "end of the test"
sha256sum /ram/modem/block/nvram /ram/modem/block/para | cmp -s - /tmp/modem.raw && say "nvram and para copies unchanged" || say "NOTE the nvram or para copy changed (information only; the originals are locked)"
fin 0
