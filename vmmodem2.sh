#!/bin/bash
# VM-only: modem-test.sh with stand-in modem programs that misbehave on purpose. No real modem program runs.
set -u; cd /b/vmram || exit 1; mkdir -p md && cd md || exit 1; mkdir -p fake
F='echo "${0##*/} $*" >> /tmp/started'
printf '#!/bin/sh\n%s\n[ "$MT_CASE" = nvfail ] || printf 1 > /tmp/nvram_init\n' "$F" > fake/nvram_daemon
cat > fake/ccci_fsd <<E
#!/bin/sh
$F
case "\$MT_CASE" in
 fsdcrash) sleep 4; exit 1;;
 badcal) (sleep 3; echo x >> /mnt/vendor/nvdata/md/NVRAM/CALIBRAT/C1) & ;;
 badimei) (sleep 3; echo x >> /mnt/vendor/nvdata/md/NVRAM/NVD_IMEI/F1) & ;;
 newcal) (sleep 3; echo x > /mnt/vendor/nvdata/md/NVRAM/CALIBRAT/NEW) & ;;
 badpro) (sleep 3; echo x | dd of=/dev/block/proinfo bs=1 conv=notrunc 2>/dev/null) & ;;
 rawnv) (sleep 3; echo x | dd of=/dev/block/nvram bs=1 conv=notrunc 2>/dev/null) & ;;
esac
while :; do sleep 1; done
E
cat > fake/ccci_mdinit <<E
#!/bin/sh
$F
trap 'echo md1:1 > /tmp/fakeboot; exit 0' TERM
sleep 4
case "\$MT_CASE" in noboot) echo md1:2 > /tmp/fakeboot;; ee) echo md1:5 > /tmp/fakeboot;; mdcrash) exit 1;; *) echo md1:4 > /tmp/fakeboot;; esac
while :; do sleep 1; done
E
printf '#!/bin/sh\n%s\n[ "$MT_CASE" = nacrash ] && exit 1\nwhile :; do sleep 1; done\n' "$F" > fake/mtk_netagent
cat > fake/mipc_wan_cli <<E
#!/bin/sh
$F
case "\$1" in
 --show_sim_status) [ -e /tmp/fakeradio ] || { echo MIPC_SIM_STATUS_BUSY; exit 0; }; case "\$MT_CASE" in pin) echo MIPC_SIM_STATUS_SIM_PIN;; busy) echo MIPC_SIM_STATUS_BUSY;; nosim) echo MIPC_SIM_STATUS_NOT_INSERT;; *) echo MIPC_SIM_STATUS_COMPLETE_READY;; esac;;
 --nw_radio_state_get) [ -e /tmp/fakeradio ] && echo MIPC_NW_RADIO_STATE_ON || echo MIPC_NW_RADIO_STATE_OFF;;
 --nw_radio_state_set) [ "\$MT_CASE" = norad ] || : > /tmp/fakeradio;;
 --check_nw_status) case "\$MT_CASE" in roam) echo MIPC_NW_REGISTER_STATE_ROAMING;; nonet) echo MIPC_NW_REGISTER_STATE_SEARCHING;; *) echo MIPC_NW_REGISTER_STATE_HOME;; esac;;
 --data_call_act) case "\$MT_CASE" in refused) echo '{"result":1234}';; badif) echo '{"result":0,"cid":1,"ifname":"eth0","v4_addr":"10.9.8.7"}';; badip) echo '{"result":0,"cid":1,"ifname":"ccmni1","v4_addr":"x; reboot"}';; *) echo '{"result":0,"cid":1,"ifname":"ccmni1","v4_addr":"10.9.8.7","v4_dns1":"10.9.8.1"}';; esac;;
esac
E
chmod 755 fake/*
{ for p in nvram_daemon ccci_fsd ccci_mdinit mtk_netagent mipc_wan_cli; do echo "$(sha256sum fake/$p | cut -d' ' -f1) usr/bin/$p"; done; grep -v ' usr/bin/' /exp/ram/modem.list; } > fake.list
MODEM=1 MODEM_LIST=/b/vmram/md/fake.list MODEM_OUT=ram-modem-FAKE-VM-ONLY.tgz bash /exp/ram/build-wired.sh >/dev/null || exit 1
IMG=/exp/out/ram-modem-FAKE-VM-ONLY.tgz; S=$(sha256sum $IMG | cut -d' ' -f1); . /exp/vmmodem-lib.sh
pkill -x qemu-system-aar 2>/dev/null; sleep 1; mkdisk 6144 cal && start
X 'ip link add ccmni1 type dummy'
X 'mkdir -p /tmp/fk'; tar -C fake -cf - . | timeout 30 ssh $O -i ../key root@127.0.0.1 'tar -C /tmp/fk -xf -'
X 'for p in nvram_daemon ccci_fsd ccci_mdinit mtk_netagent mipc_wan_cli; do mount -o bind /tmp/fk/$p /rom/usr/bin/$p; done'
eval "$(declare -f go | sed 's/ 240 / 1500 /')"
go || exit 1; sleep 5; ck "copies complete" yes "$(N '[ -e /ram/modem/OK ] && echo yes')"
h0=$(sha256sum v.img | cut -d' ' -f1)
N 'mkdir -p /tmp/keep; cp -a /mnt/vendor /tmp/keep/; cp -a /ram/modem/block /tmp/keep/; echo md1:1 > /tmp/fakeboot'
T(){ # case, expected message, text that must NOT appear in the started list
 N "echo md1:1 > /tmp/fakeboot; : > /tmp/started; [ ! -e /tmp/fakeradio ] || mv /tmp/fakeradio /tmp/fakeradio.old; [ ! -e /tmp/fakeradio ] && echo off > /tmp/radio-start || echo on > /tmp/radio-start; MT_VM=1 MT_CASE=$1 sh ${SCRIPT:-/ram/modem-test.sh}"; L=$(N 'cat /tmp/modem-test.log'); st=$(N 'cat /tmp/started')
 r=""; [ "$(N "cat /tmp/radio-start")" = off ] || r="$r radio-was-not-off"; echo "$L" | grep -q "$2" || r="$r message"; echo "$L" | tail -1 | grep -q ' finished$' || r="$r not-finished"; [ -n "$3" ] && echo "$st" | grep -qE -- "$3" && r="$r went-too-far"
 [ -n "$(N 'pidof ccci_mdinit ccci_fsd mtk_netagent nvram_daemon mipc_wan_cli; ps w | grep -E "telstra/bin/(ccci|mtk|nvram)" | grep -v grep')" ] && r="$r program-still-running"; [ "$(N 'cut -c5 /tmp/fakeboot')" = 4 ] && r="$r modem-still-on"
 [ -n "$(N 'ip -4 addr show dev ccmni1 | grep inet; ip route | grep ccmni')" ] && r="$r address-left"
 [ -z "$r" ] && echo "PASS $1" || { echo "FAIL $1:$r"; echo "$L" | tail -4; echo "started: $(echo $st)"; fail=1; }
 N 'cp -a /tmp/keep/vendor/. /mnt/vendor/; cp -a /tmp/keep/block/. /ram/modem/block/; [ -e /mnt/vendor/nvdata/md/NVRAM/CALIBRAT/NEW ] && mv /mnt/vendor/nvdata/md/NVRAM/CALIBRAT/NEW /tmp/NEW.old'; }
echo "##### working case"; T good "CONNECTED on ccmni1" ""; N 'grep -c unchanged /tmp/modem-test.log' | sed 's/^/copies checked unchanged (times, including nvram+para): /'
ck "no addresses in the results" 0 "$(N 'cat /tmp/modem-test.log; dmesg | grep rammodem' | grep -cE '([0-9]{1,3}\.){3}[0-9]{1,3}')"
echo "##### problems before anything starts (no modem program may run)"
P(){ N "$2"; T "$1" "$3" '.'; N "$4"; }
P incomplete 'mv /ram/modem/OK /ram/modem/x' 'copies are not complete' 'mv /ram/modem/x /ram/modem/OK'
echo "/tmp blocks device files: $(N 'grep -c " /tmp tmpfs .*nodev" /proc/mounts')"
for dv in vdb3 vdb vda1; do
 N "blockdev --setrw /dev/$dv"; ck "the test really unlocked $dv" 0 "$(N "cat /sys/class/block/$dv/ro")"
 T "unlocked-$dv" 'storage is not locked' '.'
 N "blockdev --setro /dev/$dv"; ck "$dv locked again" 1 "$(N "cat /sys/class/block/$dv/ro")"
done
P openfirewall 'iptables -P INPUT ACCEPT' 'does not block INPUT' 'iptables -P INPUT DROP'
P openforward6 'ip6tables -P FORWARD ACCEPT' 'does not block FORWARD' 'ip6tables -P FORWARD DROP'
P mobilerule 'iptables -I INPUT -i ccmni1 -j ACCEPT' 'has a rule for the mobile interface' 'iptables -D INPUT -i ccmni1 -j ACCEPT'
P changedprogram 'cp /opt/telstra/bin/ccci_fsd /tmp/fsd; echo "#" >> /opt/telstra/bin/ccci_fsd' 'ccci_fsd is not the expected file' 'cp /tmp/fsd /opt/telstra/bin/ccci_fsd'
P reallink 'mv /dev/block/proinfo /tmp/pl; ln -s /dev/vdb3 /dev/block/proinfo' 'is not a memory copy' 'mv /tmp/pl /dev/block/proinfo'
P extralink 'ln -s /dev/vdb1 /dev/block/extra' 'unexpected entries' 'mv /dev/block/extra /tmp/extra'
echo "##### problems while running (modem must end up off)"
T nvfail "nvram_daemon did not report ready" 'ccci_fsd|ccci_mdinit'; T fsdcrash "ccci_fsd stopped" 'mipc_wan_cli'; T mdcrash "ccci_mdinit stopped" 'mipc_wan_cli'
T noboot "modem was not ready" 'mipc_wan_cli|mtk_netagent'; T ee "internal error" 'mipc_wan_cli|mtk_netagent'; T nacrash "mtk_netagent stopped" 'data_call_act'
T pin "needs a PIN" 'check_nw_status|data_call_act'; T nosim "SIM was not ready" 'check_nw_status|data_call_act'; T busy "SIM was not ready (MIPC_SIM_STATUS_BUSY)" 'check_nw_status|data_call_act'
T norad "radio did not turn on" 'show_sim_status|check_nw_status|data_call_act';
T good "CONNECTED on ccmni1" ''; ck "the radio was turned on before the first SIM check" yes "$(N 'awk "/nw_radio_state_set 1/{r=NR} /show_sim_status/{if(!s)s=NR} END{print (r && s && r<s)?\"yes\":\"no\"}" /tmp/started')"
echo "##### the old order must fail"; timeout 30 ssh $O -i yk root@127.0.0.1 'cat > /tmp/old-test.sh' < /exp/ram/modem-test.sh.before-radiofix; SCRIPT=/tmp/old-test.sh; T oldorder "SIM was not ready (MIPC_SIM_STATUS_BUSY)" 'nw_radio_state_set|data_call_act'; SCRIPT=""
 T roam "roaming is not allowed" 'data_call_act'; T nonet "no home network" 'data_call_act'
T refused "connection was refused" ''; T badif "unexpected interface name" ''; T badip "no IPv4 address" ''
T badcal "copies changed (modem ready)" 'mtk_netagent|mipc_wan_cli --(show|nw|check|data_call_act)'; T newcal "copies changed (modem ready)" 'mtk_netagent|data_call_act'; T badimei "copies changed (modem ready)" 'mtk_netagent|data_call_act'; T badpro "copies changed (modem ready)" 'mtk_netagent|data_call_act'
T rawnv "NOTE the nvram or para copy changed" ''
echo "##### afterwards"; T good "CONNECTED on ccmni1" ""; N sync; sleep 2; ck "the fake modem disk never changed" "$h0" "$(sha256sum v.img | cut -d' ' -f1)"
ck "watchdog still running" 1 "$(N 'ubus call system watchdog' | grep -c '"running"')"; echo "panics: $(grep -cE 'Kernel panic|Oops|BUG:' m.log)"; stopvm
[ $fail = 0 ] && echo "MODEM SAFETY TEST: ALL PASSED" || echo "MODEM SAFETY TEST: SOME CHECKS FAILED"
[ $fail = 0 ]
