#!/bin/bash
# Runs inside telstra-exp-c (started by openwrt612/build-mac.sh). Builds the clean OpenWrt 25.12.7 system for slot A on
# our Linux 6.12 kernel: official signed packages + image 8's boot guard + our tools (staged in /b/stage612).
set -euo pipefail
S=/b/stage612; T=/b/tools; N=/b/new612; F=/b/fin612; R=/b/full612; O=/b/out612
V=${VERSION:-612-23}
grep -q '^https://downloads.openwrt.org/releases/25[.]12[.]7/' "$T/tmp/repos" || {
    echo "Run build.sh setup with the 25.12.7 SDK and feeds first" >&2
    exit 1
}

echo "### 1. networking, firewall4, SQM, WireGuard & hardening drivers: each must be built into the 6.12 kernel"
miss=""
# OPENWRT_WIFI=1 ships cfg80211 and mac80211 as modules. Only the header option is built in.
wifi_builtin="CFG80211 MAC80211"
! grep -qx CONFIG_CFG80211_HEADERS=y "$S/kernel.config" || wifi_builtin=CFG80211_HEADERS
for c in PPP PPP_ASYNC PPP_FILTER PPPOE SLHC CRC_CCITT USB USB_MTU3 USB_MTU3_HOST USB_XHCI_MTK PHY_MTK_TPHY \
    SCSI BLK_DEV_SD USB_STORAGE USB_ACM USB_SERIAL_OPTION USB_NET_CDCETHER USB_NET_RNDIS_HOST USB_NET_QMI_WWAN USB_NET_CDC_MBIM \
    NF_TABLES NF_TABLES_INET NF_TABLES_IPV4 NF_TABLES_IPV6 NF_TABLES_NETDEV \
	NFT_CT NFT_CONNLIMIT NFT_LOG NFT_LIMIT NFT_MASQ NFT_REDIR NFT_NAT \
	NFT_REJECT NFT_REJECT_INET NFT_COMPAT NFT_HASH NFT_FIB NFT_FIB_INET NFT_FIB_IPV4 NFT_FIB_IPV6 \
	NF_FLOW_TABLE NF_FLOW_TABLE_INET NF_REJECT_IPV4 NF_REJECT_IPV6 \
	NF_CONNTRACK NF_CONNTRACK_MARK NETFILTER_NETLINK NF_CT_NETLINK NF_NAT \
	NET_SCH_FQ_CODEL DEFAULT_FQ_CODEL NET_SCH_CAKE NET_SCH_HTB NET_SCH_INGRESS IFB \
	NET_CLS_FW NET_CLS_U32 NET_CLS_FLOW NET_CLS_MATCHALL NET_ACT_MIRRED NET_ACT_CTINFO \
	TCP_CONG_BBR VLAN_8021Q WIREGUARD TUN CRYPTO_CHACHA20_NEON CRYPTO_POLY1305_NEON \
	SECCOMP NAMESPACES FORTIFY_SOURCE INIT_ON_ALLOC_DEFAULT_ON ZERO_CALL_USED_REGS MODULE_SIG_FORCE \
	SQUASHFS SQUASHFS_XZ OVERLAY_FS EXT4_FS BLK_DEV_LOOP $wifi_builtin LEDS_GPIO GPIO_CDEV; do
	grep -qx "CONFIG_$c=y" $S/kernel.config || miss="$miss $c"
done
[ -z "$miss" ] && echo "all built in" || { echo "NOT BUILT IN:$miss"; exit 1; }

echo "### 2. official, signature-checked packages (image 8's set + Wi-Fi for mac80211)"
rm -rf $T/tmp/new $N; mkdir -p $T/tmp/new
APK="chroot $T /usr/bin/apk --root /tmp/new --arch aarch64_cortex-a53 --keys-dir /etc/apk/keys --repositories-file /tmp/repos"
# a stand-in package (openwrt612/work/telstra-kernel-612.apk, made with Alpine's apk mkpkg as setup/make-stub-apk.sh):
# these OpenWrt kmods are built into our kernel (checked in step 1), so apk must not fetch them
cp $S/telstra-kernel-612.apk $T/tmp/telstra-kernel-612.apk
$APK add --initdb --no-network --allow-untrusted /tmp/telstra-kernel-612.apk 2>&1 | tail -1
P="base-files busybox procd procd-seccomp procd-ujail netifd fstools block-mount ubox ubus ubusd uci logd mtd ppp ppp-mod-pppoe urandom-seed urngd dropbear ca-bundle apk-mbedtls uclient-fetch libustream-mbedtls dnsmasq firewall4 nftables-json odhcp6c odhcpd-ipv6only uhttpd uhttpd-mod-ubus luci luci-app-firewall luci-app-upnp miniupnpd-nftables luci-proto-ipv6 luci-proto-wireguard wireguard-tools tc-tiny jsonfilter swconfig e2fsprogs blkid blockdev coreutils-timeout ip-full libstdcpp6 zlib"
P="$P wpad-basic-mbedtls wifi-scripts iw iwinfo wireless-regdb"
P="$P fping"	# telstra-bandsteer and telstra-autorate (automatic band selection and download limit) measure lag with it	# MT7915 firmware: linux-firmware files, staged
rm -rf $T/tmp/new/var; mkdir -p $T/tmp/new/tmp; ln -s tmp $T/tmp/new/var
if ! $APK --no-cache add --no-scripts $P > /b/add612.log 2>&1; then grep -vE '^\(' /b/add612.log | head -40; echo "INSTALL FAILED"; exit 1; fi
tail -1 /b/add612.log
cp -a $T/tmp/new $N; rm -rf $N/tmp/*
echo "kernel modules from OpenWrt packages: $(find $N -name '*.ko' | wc -l) (must be 0)"; [ "$(find $N -name '*.ko' | wc -l)" = 0 ]
echo "regdb (official package): $(ls $N/lib/firmware/regulatory.db* 2>/dev/null | wc -l) files"

echo "### 3. safe generic system (image 8's finalize.sh; this build keeps OpenWrt's Wi-Fi detection and uses firewall4)"
sed -e "s#^N=/b/fin; rm -rf \$N; cp -a /b/new \$N; cd \$N#N=$F; rm -rf \$N; cp -a $N \$N; cd \$N#" \
    -e 's#rm -rf etc/hotplug.d/firmware etc/hotplug.d/ieee80211; rm -f etc/board.d/\*#rm -rf etc/hotplug.d/firmware; rm -f etc/board.d/*#' \
    -e 's#^ck "iptables and ip6tables links exist".*#ck "nft binary exists" '\''[ -x usr/sbin/nft ]'\''#' \
    -e 's#^ck "fw3 present, fw4/nft absent".*#ck "fw4 present" '\''[ -x sbin/fw4 ]'\''#' \
    /exp/finalize.sh > $S/finalize612.sh
grep -q "N=$F;" $S/finalize612.sh && ! grep -q "hotplug.d/ieee80211" $S/finalize612.sh && grep -q "fw4 present" $S/finalize612.sh || { echo "finalize.sh changed: adapt build-in-container.sh"; exit 1; }
bash $S/finalize612.sh | tail -16

echo "### 4. boot guard + rescue (image 8's, unchanged)"
rm -rf $R; sed "s#cp -a /b/fin \"\$R\"#cp -a $F \"\$R\"#" /exp/build-full-base.sh > $S/base612.sh
grep -q "cp -a $F" $S/base612.sh || { echo "build-full-base.sh changed"; exit 1; }
bash $S/base612.sh $R

echo "### 5. our tools (image 8's) + the 6.12 parts + sysupgrade"
# restore official OpenWrt 25.12.7 sysupgrade/stage2/upgraded that finalize.sh removed; our platform.sh comes from $S/root
for f in sbin/upgraded sbin/sysupgrade lib/upgrade/stage2 lib/upgrade/do_stage2; do install -m 755 "$N/$f" "$R/$f"; done
rm -f "$R/lib/upgrade/sysupgrade.backup-only"
# a checkout made with a private umask (077) must not close / or /lib to services that do not run as root (ubusd)
chmod -R u+rwX,go+rX,go-w $S/root
cp -a $S/root/. $R/; (cd $S/root && find . -type f) | while read -r f; do chown 0:0 "$R/$f"; done
for s in 05telstra-data 06telstra-wifi 11telstra-proc 13telstra-crashlog 20telstra-antenna 21telstra-modem 96telstra-leds 98telstra-tune 99telstra-bandsteer 99telstra-autorate; do ln -sf "../init.d/${s#??}" "$R/etc/rc.d/S$s"; done
ln -sf ../init.d/telstra-modem "$R/etc/rc.d/K20telstra-modem"
chmod 755 $R/etc/init.d/telstra-* $R/usr/sbin/telstra-* $R/etc/rc.button/lights* $R/lib/netifd/proto/telstra.sh
# The optional MT6330 calendar can report the reset date and is read-only.
# Leave OpenWrt's file timestamp fallback and other RTCs alone.
if grep -qx CONFIG_RTC_CLASS=y "$S/kernel.config"; then
    clock="$R/etc/init.d/sysfixtime"
    sed -i '/^hwclock_\(load\|save\)()[[:space:]]*{$/a\
	case "$(cat /sys/class/rtc/rtc0/name 2>/dev/null)" in m2-mt6330-lp|m2-mt6330-lp\\ *) return 0 ;; esac' "$clock"
    [ "$(grep -c 'm2-mt6330-lp' "$clock")" = 2 ] || { echo "unexpected sysfixtime" >&2; exit 1; }
fi
# The modem file service emits thousands of boot records. Change only the
# first-boot default; keep saved system settings and log file limits intact.
sed -i "/^[[:space:]]*set system[.]@system\\[-1\\][.]log_size='128'$/a\\		set system.@system[-1].log_buffer_size='512'" "$R/bin/config_generate"
# no admin password at first start (the OpenWrt default; the owner sets one in LuCI); SSH only on the home network
sed -i 's/^root:[^:]*:/root::/' "$R/etc/shadow"
printf "config dropbear main\n\toption enable '1'\n\toption PasswordAuth 'on'\n\toption RootPasswordAuth 'on'\n\toption Port '22'\n\toption DirectInterface 'lan'\n" > "$R/etc/config/dropbear"
# A network restart recreates br-lan. The SSH command line stays the same, so
# procd kept the old process, bound to the bridge that is gone, and every new
# login was refused. Let procd watch the device, as dnsmasq does.
ssh_init="$R/etc/init.d/dropbear"
if grep -q 'procd_set_param netdev' "$ssh_init"; then
    echo "unexpected dropbear init script" >&2
    exit 1
fi
sed -i '/^[[:space:]]*procd_append_param command -l "${ndev}" -p "${Port}"$/a\
		procd_set_param netdev "${ndev}"' "$ssh_init"
[ "$(grep -c 'procd_set_param netdev' "$ssh_init")" = 1 ] || { echo "unexpected dropbear init script" >&2; exit 1; }
echo "$V" > "$R/etc/telstra-image"; echo "telstra-own-build $V (OpenWrt 25.12.7, Linux $(ls $R/lib/modules)) $(date -u +%Y-%m-%dT%H:%MZ)" > "$R/etc/telstra-build"

echo "### 6. checks"
bad=0; ck() { if eval "$2"; then echo "ok   $1"; else echo "FAIL $1"; bad=1; fi; }
ck "no settings of any router (no Wi-Fi, network or password files from elsewhere)" '[ ! -e $R/etc/config/telstra_wifi ] && [ ! -e $R/etc/config/wireless ] && grep -q "^root::" $R/etc/shadow'
ck "no SSH keys" '[ -z "$(find $R/etc/dropbear -type f | head -1)" ]'
ck "no unwanted programs" '[ -z "$(find $R -name "disable_thermal*" -o -name "ql_ril*" -o -name "telnetd*" -o -name "*tailscale*" -o -name "*openclash*" -o -name "fibo*" | head -1)" ]'
ck "no formatting or download commands in our scripts" '! grep -lE "mkfs|githubusercontent|HNXYWIFI|mt_gpio.*41|(mode|dir|out) 41 " $R/usr/sbin/telstra-* $R/etc/init.d/telstra-* $R/lib/netifd/proto/telstra.sh | grep -q .'
ck "modem programs present (6) and libraries (>=8)" '[ $(ls $R/opt/telstra/bin | wc -l) = 6 ] && [ $(ls $R/opt/telstra/lib | wc -l) -ge 8 ]'
module_count=3
! grep -qx CONFIG_CFG80211_HEADERS=y "$S/kernel.config" || module_count=6	# + compat, cfg80211, mac80211
if grep -qx CONFIG_KEYBOARD_GPIO=y "$S/kernel.config"; then
    ck "legacy input buttons" '[ -x "$R/etc/rc.d/S97telstra-buttons" ] && [ -x "$R/usr/sbin/telstra-buttons" ] && [ -x "$R/etc/rc.button/lights" ]'
else
    ck "OpenWrt GPIO buttons" 'grep -qx gpio-button-hotplug "$R/etc/modules-boot.d/30-gpio-button-hotplug" &&
        [ -s "$R/lib/modules/6.12.122/gpio-button-hotplug.ko" ] && [ -x "$R/etc/rc.button/lights_toggle" ] &&
        [ ! -e "$R/usr/sbin/telstra-buttons" ] && [ ! -L "$R/etc/rc.d/S97telstra-buttons" ]'
    module_count=$((module_count + 1))
fi
if grep -qx CONFIG_NFT_FLOW_OFFLOAD=m "$S/kernel.config"; then
    ck "nft flow offload with native autoload" 'grep -qx nft_flow_offload "$R/etc/modules.d/25-nft-offload" && test -s "$R/lib/modules/6.12.122/nft_flow_offload.ko"'
    module_count=$((module_count + 1))
else
    ck "built-in nft flow offload" 'grep -qx CONFIG_NFT_FLOW_OFFLOAD=y "$S/kernel.config"'
fi
if [ -e "$R/etc/rc.d/S99fg360-gnss-driver" ]; then
    module_count=$((module_count + 2))
    ck "GNSS driver and runtime" '[ -x "$R/usr/sbin/fg360-gnss-load" ] && { [ -x "$R/opt/fg360-gnss/opengnss" ] || [ -x "$R/opt/fg360-gnss/start-receiver" ]; } && [ -s "$R/opt/fg360-gnss/vcn18.ko" ] && [ -s "$R/lib/modules/6.12.122/gps_drv.ko" ] && [ -s "$R/lib/modules/6.12.122/conninfra.ko" ]'
fi
# Test the installed generator with an unconfigured PHY. Keep the fixture
# separate from /etc/board.json and never feed the result to uci.
mkdir -p "$R/tmp"
cat > "$R/tmp/test-board.json" <<'BOARD'
{"wlan":{"phy0":{"path":"pci/test","info":{"bands":{"5G":{"max_width":80,"he":true}}}}}}
BOARD
sed 's|/etc/board.json|/tmp/test-board.json|g' "$R/lib/wifi/mac80211.uc" > "$R/tmp/test-radio.uc"
chroot "$R" /usr/bin/ucode /tmp/test-radio.uc > "$R/tmp/test-wifi"
grep -Fxq "set wireless.default_radio0.disabled='1'" "$R/tmp/test-wifi" || {
    echo "Expected a disabled AP without board SSID defaults" >&2
    exit 1
}
rm -f "$R/tmp/test-board.json" "$R/tmp/test-radio.uc" "$R/tmp/test-wifi"
ck "Wi-Fi: signed modules, firmware, regdb, wpad, detection" '[ $(ls $R/lib/modules/*/*.ko | wc -l) = $module_count ] && for ko in $R/lib/modules/*/*.ko; do tail -c 28 "$ko" | grep -q "Module signature appended" || exit 1; done && ls $R/lib/firmware/mediatek/mt7915_wm.bin $R/lib/firmware/regulatory.db > /dev/null && [ -x $R/usr/sbin/wpad ] && [ -d $R/etc/hotplug.d/ieee80211 ]'
ck "firewall4, ujail, WireGuard, tc" '[ -x $R/sbin/fw4 ] && [ -x $R/usr/sbin/nft ] && [ -x $R/sbin/ujail ] && [ -x $R/usr/bin/wg ] && [ -L $R/sbin/tc ] && [ -x $R/usr/libexec/tc-tiny ]'
ln -sf ../init.d/telstra-crashlog "$R/etc/rc.d/K99telstra-crashlog"	# marks a clean shutdown
ck "crash log starts early and marks clean shutdowns" '[ -L $R/etc/rc.d/S13telstra-crashlog ] && [ -L $R/etc/rc.d/K99telstra-crashlog ] && [ -x $R/etc/init.d/telstra-crashlog ]'
ck "process details hidden before the network starts" '[ -L $R/etc/rc.d/S11telstra-proc ] && [ -x $R/etc/init.d/telstra-proc ]'
ck "start order: data 05, wifi 06, network 20, modem 21" '[ -L $R/etc/rc.d/S05telstra-data ] && [ -L $R/etc/rc.d/S06telstra-wifi ] && [ -L $R/etc/rc.d/S20network ] && [ -L $R/etc/rc.d/S21telstra-modem ]'
ck "system folders and libraries open to services without root" '[ -z "$(find $R $R/etc $R/lib $R/usr $R/bin $R/sbin $R/www -maxdepth 0 ! -perm -755)" ] && [ -z "$(find $R/lib $R/usr/lib \( -type d ! -perm -755 -o -name "*.so*" -type f ! -perm -444 \) | head -1)" ] && chroot --userspec=81:81 $R /bin/busybox true'
ck "boot guard in place (image 8's, no bring-up logger or debug mode)" '[ -x $R/etc/preinit ] && grep -q bootguard $R/etc/preinit && ! grep -qE "BOOTLOG612|telstra-debug" $R/etc/preinit && [ ! -e $R/etc/telstra-debug ] && [ -x $R/etc/preinit.openwrt ] && [ -L $R/etc/rc.d/S99bootguard ]'
ck "6.12 sysupgrade handler + official stage2/upgraded" 'grep -q "telstra-meteor2-612-p28-v2" $R/lib/upgrade/platform.sh && [ -x $R/sbin/upgraded ] && [ -x $R/lib/upgrade/stage2 ] && [ ! -e $R/lib/upgrade/sysupgrade.backup-only ]'
ck "signed regulatory database (the staged one, not the package's)" '[ -s $R/lib/firmware/regulatory.db.p7s ] && cmp -s $R/lib/firmware/regulatory.db $S/root/lib/firmware/regulatory.db'
ck "automatic band selection starts by itself when switched on (rc.d link; the service checks band_steer)" '[ -L $R/etc/rc.d/S99telstra-bandsteer ] && grep -q "band_steer)\" = 1 \] || return 0" $R/etc/init.d/telstra-bandsteer'
ck "automatic download limit starts by itself when switched on (rc.d link; the service checks autorate)" '[ -L $R/etc/rc.d/S99telstra-autorate ] && grep -q "autorate)\" = 1 \] || return 0" $R/etc/init.d/telstra-autorate && [ -x $R/usr/sbin/telstra-autorate ] && ls $R/usr/bin/fping $R/usr/sbin/fping 2>/dev/null | grep -q .'
ck "modem tools and dialer helpers" '[ -x $R/usr/libexec/telstra/telstra-at ] && [ -x $R/usr/sbin/telstra-cli ] && [ -s $R/usr/libexec/telstra/session.sh ] && [ -s $R/usr/libexec/telstra/health.sh ] && [ -s $R/www/luci-static/resources/protocol/telstra.js ]'
ck "LTE CA helpers" '[ -x $R/usr/sbin/telstra-ca ] && [ -x $R/usr/libexec/telstra/telstra-ca ] && [ -x $R/usr/libexec/telstra/set-ca ]'
ck "band selection wrapper and helper" '[ -x $R/usr/sbin/telstra-bands ] && [ -x $R/usr/libexec/telstra/telstra-bands ]'
ck "manual modem power control" '[ -x $R/usr/sbin/telstra-power ] && [ -x $R/usr/libexec/telstra/telstra-power ]'
ck "LuCI package manager and APK feeds" '[ -x $R/usr/libexec/package-manager-call ] && [ -s $R/www/luci-static/resources/view/package-manager.js ] && [ -s $R/usr/share/luci/menu.d/luci-app-package-manager.json ] && [ -s $R/usr/share/rpcd/acl.d/luci-app-package-manager.json ] && [ -s $R/etc/apk/repositories.d/distfeeds.list ]'
ck "persistent random seed support without a preinstalled seed" '[ -x $R/sbin/urandom_seed ] && [ -x $R/etc/init.d/urandom_seed ] && [ -s $R/lib/preinit/81_urandom_seed ] && [ ! -e $R/etc/urandom.seed ]'
ck "PPPoE daemon, protocol and plugin" '[ -x $R/usr/sbin/pppd ] && [ -x $R/lib/netifd/proto/ppp.sh ] && [ -s $R/usr/lib/pppd/*/pppoe.so ]'
ck "Cellular page" '[ -f $R/www/luci-static/resources/view/telstra/cellular.js ] && [ -x $R/usr/libexec/rpcd/telstra-cell ]'
for f in $R/etc/init.d/telstra-* $R/usr/sbin/telstra-* $R/lib/netifd/proto/telstra.sh $R/lib/upgrade/platform.sh $R/etc/uci-defaults/9*-telstra-* $R/etc/board.d/02_network; do
    if [ "$f" = "$R/usr/sbin/telstra-led-events" ]; then
        mkdir -p "$R/tmp"
        chroot "$R" /usr/bin/ucode -c -o /tmp/telstra-led-events.uc /usr/sbin/telstra-led-events || bad=1
        rm -f "$R/tmp/telstra-led-events.uc"
    else
        sh -n "$f" || { echo "FAIL syntax $f"; bad=1; }
    fi
done
[ $bad = 0 ] || { echo "CHECKS FAILED"; exit 1; }
du -sh $R | cut -f1

echo "### 7. image"
rm -rf $O; mkdir -p $O
bash /exp/make-full-image.sh $R $O/image.img
echo "BUILD OK ($V)"
