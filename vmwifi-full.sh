#!/bin/bash
# VM only: the full system from a cold start, with stand-in modem programs and a fake "modem data" disk
. /exp/vmguard-lib.sh; truncate -s 0 serial.log; mkdir -p fk
F='echo "${0##*/} $*" >> /tmp/started; C=$(cat /etc/fakecase 2>/dev/null)'
printf '#!/bin/sh\n%s\nprintf 1 > /tmp/nvram_init\n' "$F" > fk/nvram_daemon
printf '#!/bin/sh\n%s\necho changed >> /mnt/vendor/nvdata/md/NVRAM/NVD_DATA.txt\nwhile :; do sleep 1; done\n' "$F" > fk/ccci_fsd
printf '#!/bin/sh\n%s\ntrap "echo md1:1 > /tmp/fakeboot; exit 0" TERM\nsleep 3; echo md1:4 > /tmp/fakeboot\nwhile :; do sleep 1; done\n' "$F" > fk/ccci_mdinit
printf '#!/bin/sh\n%s\nwhile :; do sleep 1; done\n' "$F" > fk/mtk_netagent; cp fk/mtk_netagent fk/thermal_core
cat > fk/mipc_wan_cli <<E
#!/bin/sh
$F
case "\$1" in
 --nw_radio_state_get) [ -e /tmp/fakeradio ] && echo MIPC_NW_RADIO_STATE_ON || echo MIPC_NW_RADIO_STATE_OFF;;
 --nw_radio_state_set) : > /tmp/fakeradio;;
 --show_sim_status) [ -e /tmp/fakeradio ] && echo MIPC_SIM_STATUS_COMPLETE_READY || echo MIPC_SIM_STATUS_BUSY;;
 --check_nw_status) [ "\$C" = roam ] && echo MIPC_NW_REGISTER_STATE_ROAMING || echo MIPC_NW_REGISTER_STATE_HOME;;
 --data_call_act) echo '{"result":0,"cid":1,"ifname":"ccmni1","v4_addr":"10.9.8.7","v4_mask":"32","v4_dns1":"10.9.8.1","v4_dns2":"","v4_mtu":1500}';;
esac
E
chmod 755 fk/*
. /exp/vmmodem-lib.sh 2>/dev/null; cd $W   # for mkdisk
mkfull(){ mk "$1" 'mv $R/etc/dropbear/authorized_keys '$W'/key.moved; bash /exp/build-full-hw.sh $R || exit 1; cp '$W'/fk/* $R/opt/telstra/bin/; : > $R/etc/telstra-vm-state; echo '"$2"' > $R/etc/fakecase
  printf "#!/bin/sh /etc/rc.common\nSTART=04\nboot(){ ip link add ccmni1 type dummy; ip link add ra0 type dummy; ip link add rai0 type dummy; }\n" > $R/etc/init.d/zfake; chmod 755 $R/etc/init.d/zfake; ln -s ../init.d/zfake $R/etc/rc.d/S04zfake; install -m 600 '$W'/key.pub $R/etc/dropbear/authorized_keys'
  sfdisk -q --part-label $1.img 1 rootfs_b; }
fboot(){ boot $1 "" "-drive file=$W/v.img,format=raw,if=none,id=v,cache=writethrough -device virtio-blk-pci,drive=v"; }
S(){ timeout 25 ssh -q -i $W/key -p 2301 -F /dev/null -o IdentitiesOnly=yes -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o ConnectTimeout=4 -o BatchMode=yes root@127.0.0.1 "$1" 2>/dev/null </dev/null; }
ck(){ if [ "$2" = "$3" ]; then echo "PASS $1"; else echo "FAIL $1 (wanted '$2', got '$(echo "$3" | tr '\n' ' ' | head -c 200)')"; fail=1; fi; }; fail=0
wanup(){ for i in $(seq 1 ${1:-40}); do [ "$(S 'ubus call network.interface.wan status | jsonfilter -e @.up')" = true ] && return 0; sleep 2; done; return 1; }

g(){ S "sed -n 's/^$2=//p' /tmp/telstra-wifi/mt7915.$1.dat"; }
ports(){ S 'echo $(ls /sys/class/net/br-lan/brif)'; }
waitports(){ for i in $(seq 1 25); do [ "$(ports)" = "$1" ] && return 0; sleep 2; done; return 1; }
opens(){ S 'cat /sys/class/net/ra0/carrier_changes /sys/class/net/rai0/carrier_changes' | tr '\n' ' '; }
setonly(){ S "$1; uci commit telstra_wifi; ubus call service event '{\"type\":\"config.change\",\"data\":{\"package\":\"telstra_wifi\"}}'; /etc/init.d/telstra-wifi reload; /etc/init.d/telstra-wifi restart"; sleep 8; }
setw(){ setonly "$1"; S 'sync; reboot'; sleep 14; waitmode main 40; for q in $(seq 1 30); do [ "$(rec wifi.img)" = "0 0" ] && break; sleep 2; done; sleep 4; }
echo "##### A. first start"; mkdisk 6144 cal; mkfull wifi ok; fboot wifi.img; waitmode main 40 || { tr -d '\r' < serial.log | tail -20; off; exit 1; }; waitports "eth0 eth1 ra0 rai0"
ck "both radios are on and in the home network" "eth0 eth1 ra0 rai0" "$(ports)"; ck "LAN uses the router's own MAC address" 02:11:22:33:44:01 "$(S 'cat /sys/class/net/br-lan/address')"
ck "2.4 GHz: open, default name, own MAC, Czech rules" "OPEN NONE OpenWrt 02:11:22:33:44:24 6 CZ 1 1" "$(echo $(for k in AuthMode EncrypType SSID1 MacAddress Channel CountryCode CountryRegion BssidNum; do g 1 $k; done))"
ck "5 GHz: open, default name, own MAC, Czech rules" "OPEN NONE OpenWrt 02:11:22:33:44:55 36 CZ 1 1" "$(echo $(for k in AuthMode EncrypType SSID1 MacAddress Channel CountryCode CountryRegionABand BssidNum; do g 2 $k; done))"
ck "driver speed-up keeps its original setting" "1 1" "$(g 1 WHNAT) $(g 2 WHNAT)"
ck "no password from the template is left" "0" "$(S 'cat /tmp/telstra-wifi/*.dat | grep -cE "^WPAPSK1=.+"')"
echo "   settings changed from the template (2.4 GHz): $(S 'awk -F= "NR==FNR{a[\$1]=\$0;next} a[\$1]!=\$0{printf \"%s \",\$1}" /usr/share/telstra/mt7915.1.dat /tmp/telstra-wifi/mt7915.1.dat')"
echo "##### B. LuCI"; J=$(mktemp); L=http://127.0.0.1:2380/cgi-bin/luci
ck "LuCI answers" 403 "$(curl -s -o /dev/null -m 15 -w '%{http_code}' $L/)"; curl -s -o /dev/null -m 15 -c $J --data-urlencode luci_username=root --data-urlencode luci_password= $L/; ck "login without a password" yes "$(grep -q sysauth $J && echo yes)"
ck "Wi-Fi page opens" yes "$(curl -s -m 15 -b $J $L/admin/network/telstra-wifi | grep -q 'telstra/wifi' && echo yes)"; ck "page and mobile internet scripts load" "200 200" "$(for f in view/telstra/wifi.js protocol/telstra.js; do curl -s -o /dev/null -m 10 -w '%{http_code} ' http://127.0.0.1:2380/luci-static/resources/$f; done | sed 's/ $//')"
SID=$(awk '/sysauth/{print $NF}' $J | head -1); ck "LuCI may change the Wi-Fi settings" true "$(S "ubus call session access '{\"ubus_rpc_session\":\"$SID\",\"scope\":\"uci\",\"object\":\"telstra_wifi\",\"function\":\"write\"}' | jsonfilter -e @.access")"
echo "##### C0. saving a change must not touch the running radios"; a0=$(S 'sha256sum /tmp/telstra-wifi/*.dat | sha256sum'); i0="$(opens)"
setonly 'uci set telstra_wifi.radio5.security=wpa3; uci set telstra_wifi.radio5.key=longenough1'
ck "radios and settings files unchanged after save, reload and restart commands" "$a0 $i0 eth0 eth1 ra0 rai0" "$(S 'sha256sum /tmp/telstra-wifi/*.dat | sha256sum') $(opens) $(ports)"; ck "the log says a router restart is needed" yes "$(S 'logread | grep -q "apply after the next router restart" && echo yes')"
echo "##### C. changing security (applies after a router restart)"; NAME='My & "net" \1 = ;x'; PASS='p&ss\2 "w=;rd$x%'
printf '%s' "$NAME" | timeout 20 ssh -q -i key -p 2301 -F /dev/null -o IdentitiesOnly=yes -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null root@127.0.0.1 'cat > /tmp/n'; printf '%s' "$PASS" | timeout 20 ssh -q -i key -p 2301 -F /dev/null -o IdentitiesOnly=yes -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null root@127.0.0.1 'cat > /tmp/p'
setw 'uci set telstra_wifi.radio5.security=wpa2wpa3; uci set telstra_wifi.radio5.ssid="$(cat /tmp/n)"; uci set telstra_wifi.radio5.key="$(cat /tmp/p)"; uci set telstra_wifi.radio24.security=wpa2; uci set telstra_wifi.radio24.key=simplepass1'; waitports "eth0 eth1 ra0 rai0"
ck "5 GHz is WPA2/WPA3 with AES" "WPA2PSKWPA3PSK AES 1 0" "$(echo $(for k in AuthMode EncrypType PMFMFPC PMFMFPR; do g 2 $k; done))"; ck "special characters in the name survive" "$NAME" "$(g 2 SSID1)"; ck "special characters in the password survive" "$PASS" "$(g 2 WPAPSK1)"
ck "2.4 GHz is WPA2 with AES" "WPA2PSK AES" "$(echo $(g 1 AuthMode) $(g 1 EncrypType))"; ck "2.4 GHz is 20 MHz by default, 5 GHz keeps the template" "0 1" "$(g 1 HT_BW) $(g 2 HT_BW)"; ck "both radios are back" "eth0 eth1 ra0 rai0" "$(ports)"; ck "only root can read the files" "600 600" "$(S 'for f in /tmp/telstra-wifi/*.dat; do ls -l $f | cut -c1-10; done' | sed 's/-rw-------/600/' | tr '\n' ' ' | sed 's/ $//')"
ck "no passwords in the logs" 0 "$(S 'logread; dmesg' | grep -cE 'simplepass1|p&ss')"
echo "##### D. settings that are not valid: the radio must be off, never open"
n(){ setw "$2"; ck "$1" "eth0 eth1 ra0 no down" "$(ports) $(S '[ -e /tmp/telstra-wifi/mt7915.2.dat ] && echo yes || echo no; [ $(( $(cat /sys/class/net/rai0/flags) & 1 )) = 1 ] && echo up || echo down' | tr '\n' ' ' | sed 's/ $//')"; }
n "password too short" 'uci set telstra_wifi.radio5.key=short'; n "no password" 'uci delete telstra_wifi.radio5.key'; n "unknown security" 'uci set telstra_wifi.radio5.key=longenough1; uci set telstra_wifi.radio5.security=wep'; n "security missing" 'uci delete telstra_wifi.radio5.security'
n "empty name" 'uci set telstra_wifi.radio5.security=wpa3; uci set telstra_wifi.radio5.ssid=""'; n "name too long" 'uci set telstra_wifi.radio5.ssid=123456789012345678901234567890123'; n "channel not allowed" 'uci set telstra_wifi.radio5.ssid=ok; uci set telstra_wifi.radio5.channel=149'; n "turned off" 'uci set telstra_wifi.radio5.channel=36; uci set telstra_wifi.radio5.enabled=0'
setw 'uci set telstra_wifi.radio5.enabled=1'; waitports "eth0 eth1 ra0 rai0"; ck "correct settings turn it back on (WPA3 only)" "eth0 eth1 ra0 rai0 WPA3PSK 1 1" "$(ports) $(echo $(g 2 AuthMode) $(g 2 PMFMFPC) $(g 2 PMFMFPR))"
setw 'uci set telstra_wifi.radio24.width=33'; ck "2.4 GHz width not allowed: off, never open" "eth0 eth1 rai0 no down" "$(ports) $(S '[ -e /tmp/telstra-wifi/mt7915.1.dat ] && echo yes || echo no; [ $(( $(cat /sys/class/net/ra0/flags) & 1 )) = 1 ] && echo up || echo down' | tr '\n' ' ' | sed 's/ $//')"
setw 'uci set telstra_wifi.radio24.width=40'; waitports "eth0 eth1 ra0 rai0"; ck "2.4 GHz at 40 MHz when chosen" 1 "$(g 1 HT_BW)"
echo "##### E. restart keeps the security"; S 'sync; reboot'; sleep 14; waitmode main 40; waitports "eth0 eth1 ra0 rai0"; ck "still WPA3 / WPA2 after a restart" "WPA3PSK WPA2PSK" "$(g 2 AuthMode) $(g 1 AuthMode)"; wanup 40; ck "mobile internet works alongside Wi-Fi" true "$(S 'ubus call network.interface.wan status | jsonfilter -e @.up')"; off
echo "panics: $(grep -cE 'Kernel panic|Oops' serial.log)"; [ $fail = 0 ] && echo "WI-FI AND LUCI TEST: ALL PASSED" || echo "WI-FI AND LUCI TEST: SOME CHECKS FAILED"
[ $fail = 0 ]
