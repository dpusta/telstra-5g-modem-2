#!/bin/bash
# Full read-only test battery of the flashed system, run from the Mac. Changes nothing on the router.
set -u; OUT=$1; mkdir -p "$OUT"; R=192.168.1.1
E(){ timeout ${ET:-25} ssh -q -F /dev/null -p 22 -o PubkeyAuthentication=no -o PreferredAuthentications=none -o ControlPath=none -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o GlobalKnownHostsFile=/dev/null -o ConnectTimeout=5 root@$R "$1" 2>/dev/null </dev/null; }
say(){ echo "[$(date +%H:%M:%S)] $*" | tee -a "$OUT/summary.txt"; }
P=0; F=0; ck(){ if [ "$2" = ok ]; then P=$((P+1)); say "PASS $1${3:+ ($3)}"; else F=$((F+1)); say "FAIL $1${3:+ ($3)}"; fi; }
temps(){ E 'for z in /sys/class/thermal/thermal_zone*; do case "$(cat $z/type)" in soc_max|ltepa_ntc|nrpa_ntc|rf_ntc|md_rf|pmic) echo -n "$(cat $z/type)=$(( $(cat $z/temp) / 1000 )) ";; esac; done'; }
reg(){ E 'telstra-cli --show_register_detail' | sed -E 's/cell_id:[0-9]+//; s/denial_reason:[0-9]+ max_data_calls:[0-9]+ vops:[0-9]+ emergency_bearer:[0-9]+ //; s/MIPC_NW_REGISTER_STATE_//'; }
BAD='Bad page|Oops|BUG:|Unable to handle|scp_A_wdt|SCP_A wdt|MBOX Error|mtk_mbox|Kernel panic|watchdog: BUG|soft lockup|hard LOCKUP|rcu_sched self-detected|hung_task|Invalid type\(32\)|out of memory|Out of memory|oom-kill|ccci.*(EE|exception|reset)|MD_EX|md_ee'
B0=$(E 'cat /proc/sys/kernel/random/boot_id'); [ -n "$B0" ] || { say "STOPPED: no contact with the router"; exit 1; }
KL0=$(E 'dmesg | wc -l'); say "start: boot ${B0:0:8}, uptime $(E 'cut -d. -f1 /proc/uptime')s"

say "##### 1. system health"
s=$(E 'echo "$(tr " " "\n" < /proc/cmdline | grep ^root=) $(awk "\$2==\"/\"{t=\$3} END{print t}" /proc/mounts) $(awk "\$2==\"/overlay\"{print \$3, substr(\$4,1,2)}" /proc/mounts)"'); [ "$s" = "root=/dev/mmcblk0p41 overlay ext4 rw" ] && ck "runs from p41 with the settings area" ok || ck "runs from p41 with the settings area" no "$s"
n=$(E 'grep -c . /proc/modules'); w=$(E 'grep -c . /etc/modules.d/10-telstra'); [ "$n" = "$w" ] && ck "all $w listed drivers loaded" ok || ck "all $w listed drivers loaded" no "$n"
t=$(E 'cat /proc/sys/kernel/tainted'); [ $(( t & 160 )) = 0 ] && ck "no memory-error or crash flags" ok "tainted=$t" || ck "no memory-error or crash flags" no "tainted=$t"
E 'ubus call system watchdog' | grep -q '"running"' && ck "hardware watchdog running" ok || ck "hardware watchdog running" no
g=$(E 'logread | grep -c "bootguard: start marked as successful"'); [ "${g:-0}" -ge 1 ] && ck "start guard marked this start successful" ok || ck "start guard marked this start successful" no
m=$(E 'free | awk "/Mem:/{print int(\$7/1024)}"'); [ "${m:-0}" -ge 200 ] && ck "free memory" ok "${m} MiB available" || ck "free memory" no "${m} MiB"
d=$(E 'df -k /overlay | awk "NR==2{print int(\$4/1024)}"'); ck "settings area has space" $([ "${d:-0}" -ge 100 ] && echo ok) "${d} MiB free"
say "temperatures at rest: $(temps)"
say "load: $(E 'cat /proc/loadavg'), processes in D state: $(E 'ps | awk "\$4 ~ /D/" | wc -l')"

say "##### 2. security exposure"
E 'netstat -tulnp 2>/dev/null' > "$OUT/listening.txt"; say "listening sockets:"; grep -E "LISTEN|^udp" "$OUT/listening.txt" | awk '{print "   "$1, $4, $NF}' | tee -a "$OUT/summary.txt"
w=$(E 'iptables -S INPUT; iptables -S zone_wan_input 2>/dev/null; iptables -S FORWARD | head -3'); echo "$w" > "$OUT/iptables-input.txt"
echo "$w" | grep -qE -- "-A zone_wan_input .*-j zone_wan_src_REJECT|-A zone_wan_input -j zone_wan_src_(REJECT|DROP)" && ck "mobile side: incoming connections rejected" ok || ck "mobile side: incoming connections rejected" no "see iptables-input.txt"
pw=$(E 'grep "^root:" /etc/shadow | cut -d: -f2 | cut -c1-3'); [ -n "$pw" ] && [ "$pw" != "!" ] && ck "root password set" ok || ck "root password set" no "NOT SET: anyone on the Wi-Fi can log in"
for b in radio24 radio5; do sec=$(E "uci -q get telstra_wifi.$b.security"); [ "$sec" != open ] && ck "Wi-Fi $b protected" ok "$sec" || ck "Wi-Fi $b protected" no "OPEN network"; done
lu=$(curl -s -o /dev/null -m 10 -w '%{http_code}' http://$R/cgi-bin/luci/); ck "LuCI web page answers" $([ "$lu" = 200 ] || [ "$lu" = 403 ] && echo ok) "HTTP $lu"

say "##### 3. mobile network and 5G"
st=$(E 'ubus call network.interface.wan status'); echo "$st" | grep -q '"up": true' && ck "mobile connection (wan) up" ok || ck "mobile connection (wan) up" no
r=$(reg); say "registration: $r"; echo "$r" | grep -q "^status:HOME" && ck "registered on the home network" ok || ck "registered on the home network" no "$r"
echo "$r" | grep -q "endc:1 dcnr_restricted:0" && say "5G NSA: the cell offers it and the SIM is allowed (does NOT prove the 5G layer is active)" || say "5G NSA: NOT offered or restricted on this cell"
say "network mode: $(E 'telstra-cli --nw_get_rat')"

say "##### 4. internet, DNS, time"
for h in 1.1.1.1 8.8.8.8; do p=$(ping -c 20 -i 0.3 -W 2000 $h 2>/dev/null | tail -2 | tr '\n' ' '); l=$(echo "$p" | grep -o '[0-9.]*% packet loss'); ck "ping $h" $([ "$l" = "0.0% packet loss" ] && echo ok) "$(echo "$p" | grep -oE '[0-9.]+% packet loss|= [0-9./]+ ms')"; done
dn=0; for h in example.com cloudflare.com wikipedia.org github.com openwrt.org; do dig +time=3 +tries=1 @$R $h A +short | grep -qE '^[0-9.]+$' && dn=$((dn+1)); done; ck "DNS through the router" $([ $dn = 5 ] && echo ok) "$dn of 5 names"
rt=$(E 'date +%s'); mt=$(date +%s); dd=$(( rt>mt ? rt-mt : mt-rt )); ck "router clock is right (NTP)" $([ $dd -le 10 ] && echo ok) "off by ${dd}s"
c6=$(curl -6 -s -m 8 -o /dev/null -w '%{http_code}' https://ipv6.google.com 2>/dev/null); say "IPv6 to the internet: $([ "$c6" = 200 ] && echo works || echo 'not available (our mobile connection is IPv4 only by design)')"

say "##### 5. speed and latency under load"
say "Wi-Fi link of this Mac: $(system_profiler SPAirPortDataType 2>/dev/null | awk '/Current Network Information:/{f=1;next} f&&/Channel:|PHY Mode:|Transmit Rate:/{gsub(/^ +/,"");printf "%s; ",$0} f&&/Other Local/{exit}')"
for i in 1 2 3; do
	( ping -c 40 -i 0.25 -W 2000 1.1.1.1 > "$OUT/ping-load-$i.txt" 2>&1 ) & pp=$!
	v=$(curl -4 -s -o /dev/null -m 60 -w '%{http_code} %{size_download} %{speed_download}' 'https://speed.cloudflare.com/__down?bytes=50000000'); wait $pp; set -- $v 0 0 0
	mb=$(awk -v s=$3 'BEGIN{printf "%.1f", s*8/1e6}'); lat=$(tail -1 "$OUT/ping-load-$i.txt" | grep -oE '= [0-9./]+' | cut -d/ -f2)
	ck "download $i (50 MB)" $([ "$1" = 200 ] && [ "$2" = 50000000 ] && echo ok) "$mb Mbit/s, ping during load avg ${lat:-?} ms"
	[ $i = 2 ] && say "registration during load: $(reg)"
done
for i in 1 2; do v=$(head -c 20000000 /dev/urandom | curl -4 -s -o /dev/null -m 90 -w '%{http_code} %{size_upload} %{speed_upload}' --data-binary @- 'https://speed.cloudflare.com/__up'); set -- $v 0 0 0
	ck "upload $i (20 MB)" $([ "$1" = 200 ] && [ "$2" = 20000000 ] && echo ok) "$(awk -v s=$3 'BEGIN{printf "%.1f", s*8/1e6}') Mbit/s"; done
say "temperatures after the speed tests: $(temps)"

say "##### 6. stability soak: continuous downloads for up to ${SOAK:-480}s (max ${SOAKN:-16} x 50 MB)"
T0=$(date +%s); n=0; okn=0; maxt=""; while [ $(( $(date +%s)-T0 )) -lt ${SOAK:-480} ] && [ $n -lt ${SOAKN:-16} ]; do
	n=$((n+1)); v=$(curl -4 -s -o /dev/null -m 90 -w '%{http_code} %{size_download} %{speed_download}' 'https://speed.cloudflare.com/__down?bytes=50000000'); set -- $v 0 0 0
	[ "$1" = 200 ] && [ "$2" = 50000000 ] && okn=$((okn+1)); tp=$(temps); echo "$(date +%T) dl$n $1 $2 $(awk -v s=$3 'BEGIN{printf "%.1f", s*8/1e6}')Mbit/s $tp" >> "$OUT/soak.txt"
	b=$(E 'cat /proc/sys/kernel/random/boot_id'); [ "$b" = "$B0" ] || { say "FAIL the router restarted or stopped answering during the soak (download $n)"; break; }
	t=$(E 'cat /proc/sys/kernel/tainted'); [ $(( ${t:-0} & 160 )) = 0 ] || { say "FAIL kernel memory-error/crash flag set during the soak: $t"; break; }
done
ck "soak: downloads completed" $([ $okn = $n ] && [ $n -ge 3 ] && echo ok) "$okn of $n; $(awk '{gsub("Mbit/s","",$5); s+=$5; if($5>m)m=$5; if(min==""||$5<min)min=$5} END{printf "avg %.1f, min %.1f, max %.1f Mbit/s", s/NR, min, m}' "$OUT/soak.txt")"
say "highest temperatures in the soak: $(tr ' ' '\n' < "$OUT/soak.txt" | grep = | awk -F= '{if($2>m[$1])m[$1]=$2} END{for(k in m) printf "%s=%s ", k, m[k]}')"
b=$(E 'cat /proc/sys/kernel/random/boot_id'); ck "no restart during the whole battery" $([ "$b" = "$B0" ] && echo ok)
E "dmesg | tail -n +$((KL0+1))" > "$OUT/kernel-new-PRIVATE.txt"; k=$(grep -cE "$BAD" "$OUT/kernel-new-PRIVATE.txt"); ck "no serious kernel problems during the tests" $([ "$k" = 0 ] && echo ok) "$k lines; $(wc -l < "$OUT/kernel-new-PRIVATE.txt") new kernel lines"
grep -E "$BAD" "$OUT/kernel-new-PRIVATE.txt" | head -5 | cut -c1-160 | sed 's/^/   /' | tee -a "$OUT/summary.txt"
t=$(E 'cat /proc/sys/kernel/tainted'); ck "kernel flags still clean" $([ $(( ${t:-0} & 160 )) = 0 ] && echo ok) "tainted=$t"
say "registration at the end: $(reg)"
say "RESULT: $P passed, $F failed"
