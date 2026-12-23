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
  printf "#!/bin/sh /etc/rc.common\nSTART=04\nboot(){ ip link add ccmni1 type dummy; }\n" > $R/etc/init.d/zfake; chmod 755 $R/etc/init.d/zfake; ln -s ../init.d/zfake $R/etc/rc.d/S04zfake; install -m 600 '$W'/key.pub $R/etc/dropbear/authorized_keys'
  sfdisk -q --part-label $1.img 1 rootfs_b; }
fboot(){ boot $1 "" "-drive file=$W/v.img,format=raw,if=none,id=v,cache=writethrough -device virtio-blk-pci,drive=v"; }
S(){ timeout 25 ssh -q -i $W/key -p 2301 -F /dev/null -o IdentitiesOnly=yes -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o ConnectTimeout=4 -o BatchMode=yes root@127.0.0.1 "$1" 2>/dev/null </dev/null; }
ck(){ if [ "$2" = "$3" ]; then echo "PASS $1"; else echo "FAIL $1 (wanted '$2', got '$(echo "$3" | tr '\n' ' ' | head -c 200)')"; fail=1; fi; }; fail=0
wanup(){ for i in $(seq 1 ${1:-40}); do [ "$(S 'ubus call network.interface.wan status | jsonfilter -e @.up')" = true ] && return 0; sleep 2; done; return 1; }
echo "##### A. cold start with healthy data"; mkdisk 6144 cal; h0=$(sha256sum v.img | cut -d' ' -f1); mkfull full ok; fboot full.img; waitmode main 40 || { tr -d '\r' < serial.log | tail -30; off; exit 1; }
wanup 40; ck "mobile internet is a normal OpenWrt connection" "true ccmni1 telstra 10.9.8.7" "$(S 's=$(ubus call network.interface.wan status); for k in up l3_device proto; do echo "$s" | jsonfilter -e "@.$k"; done; echo "$s" | jsonfilter -e "@[\"ipv4-address\"][0].address"' | tr '\n' ' ' | sed 's/ $//')"
ck "default route and DNS" "ccmni1 10.9.8.1" "$(S 'echo $(ip route | sed -n "s/^default.* dev \([^ ]*\).*/\1/p") $(sed -n "s/^nameserver \(10.*\)/\1/p" /tmp/resolv.conf.d/resolv.conf.auto)')"
ck "internet sharing (NAT) uses the mobile connection" yes "$(S 'iptables -t nat -S | grep -q "POSTROUTING -o ccmni1" && iptables -t nat -S | grep -q MASQUERADE && echo yes')"
ck "home network may use it; unknown traffic is blocked" "yes DROP DROP" "$(S 'iptables -S | grep -q "zone_lan_forward.*zone_wan_dest_ACCEPT" && echo -n "yes "; echo $(iptables -S INPUT | sed -n "1s/.* //p") $(iptables -S FORWARD | sed -n "1s/.* //p")')"
ck "mobile side: incoming connections rejected" yes "$(S 'iptables -S | grep -q "INPUT -i ccmni1 .*zone_wan_input" && iptables -S zone_wan_input | tail -1 | grep -q "zone_wan_src_REJECT" && echo yes')"
ck "only our system partition can be written" "vda1" "$(S 'for d in /sys/class/block/vd*; do [ "$(cat $d/ro)" = 0 ] && echo ${d##*/}; done')"
ck "raw write to the fake activation partition refused" refused "$(S 'for e in /sys/class/block/*/uevent; do grep -qx PARTNAME=proinfo $e && { b=${e%/uevent}; b=${b##*/}; }; done; dd if=/dev/zero of=/dev/$b bs=512 count=1 conv=fsync 2>/dev/null && echo WRITTEN || echo refused')"
ck "only our own ext4 is in use" "1" "$(S 'ls /sys/fs/ext4 | grep -vc "^features$"')"
ck "modem and cooling programs running" "ccci_fsd ccci_mdinit mtk_netagent thermal_core" "$(S 'for p in ccci_fsd ccci_mdinit mtk_netagent thermal_core; do pidof $p >/dev/null && echo $p; done' | tr '\n' ' ' | sed 's/ $//')"
ck "radio on before the SIM check, no extra requests" yes "$(S 'awk "/radio_state_set 1/{r=NR} /show_sim_status/{if(!s)s=NR} END{print (r&&s&&r<s)?\"yes\":\"no\"}" /tmp/started')"
ck "start marked successful" "0 0" "$(for i in $(seq 1 20); do r=$(rec full.img); [ "$r" = "0 0" ] && break; sleep 2; done; echo $r)"
ck "LuCI login works without a password" yes "$(S 'ubus call session login "{\"username\":\"root\",\"password\":\"\"}" | grep -q ubus_rpc_session && echo yes')"
ck "SSH works without a password" yes "$(timeout 15 ssh -q -F /dev/null -p 2301 -o PubkeyAuthentication=no -o PreferredAuthentications=none,password -o NumberOfPasswordPrompts=0 -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null root@127.0.0.1 'echo yes' 2>/dev/null </dev/null)"
echo "   time to copy and check the modem data: $(tr -d '\r' < serial.log | grep -oE '^\[ *[0-9.]+\] telstra-data: .*' | cut -c1-110 | tr '\n' '|')"
echo "##### B. protected data changes while running"; S 'echo x >> /mnt/vendor/nvdata/md/NVRAM/CALIBRAT/C1'; for i in $(seq 1 50); do [ "$(S 'cut -c5 /tmp/fakeboot')" != 4 ] && break; sleep 2; done
ck "modem turned off" "1 none" "$(S 'echo $(cut -c5 /tmp/fakeboot) $(pidof ccci_mdinit ccci_fsd || echo none)')"; sleep 20; ck "it stays off, connection down" "1 false" "$(S 'echo $(cut -c5 /tmp/fakeboot) $(ubus call network.interface.wan status | jsonfilter -e @.up)')"
S reboot; sleep 14; waitmode main 40; wanup 40; ck "after a restart: fresh copies, connected again" true "$(S 'ubus call network.interface.wan status | jsonfilter -e @.up')"; off
ck "the fake modem disk never changed" "$h0" "$(sha256sum v.img | cut -d' ' -f1)"
echo "##### C. modem data that needs a repair"; st=$(sfdisk -d v.img | grep 'name="nvdata"' | sed -E 's/.*start= *([0-9]+).*/\1/'); python3 -I - $st <<'PY'
import sys,struct
f=open("v.img","r+b"); o=int(sys.argv[1])*512+1024+96; f.seek(o); v=struct.unpack("<I",f.read(4))[0]; f.seek(o); f.write(struct.pack("<I",v|4))
PY
h1=$(sha256sum v.img | cut -d' ' -f1); fboot full.img; waitmode main 40; sleep 25; ck "system works, modem stays off" "main no none" "$(mode) $(S 'echo $([ -e /tmp/telstra/OK ] && echo yes || echo no) $(pidof ccci_mdinit ccci_fsd || echo none)')"; ck "reason recorded" 1 "$(S 'dmesg | grep -c "nvdata could not be opened read-only"')"; off; ck "nothing was repaired or changed" "$h1" "$(sha256sum v.img | cut -d' ' -f1)"
echo "##### D. roaming"; mkdisk 6144 cal; mkfull roam roam; fboot roam.img; waitmode main 40; sleep 30; ck "no data connection while roaming" "false 0" "$(S 'echo $(ubus call network.interface.wan status | jsonfilter -e @.up) $(grep -c data_call_act /tmp/started)')"; off
echo "panics: $(grep -cE 'Kernel panic|Oops' serial.log)"; [ $fail = 0 ] && echo "FULL SYSTEM TEST: ALL PASSED" || echo "FULL SYSTEM TEST: SOME CHECKS FAILED"
[ $fail = 0 ]
