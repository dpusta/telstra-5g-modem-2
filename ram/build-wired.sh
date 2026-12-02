#!/bin/bash
# First router test image: wired LAN + SSH only. No modem, Wi-Fi, USB-power or hardware programs. Memory only.
set -euo pipefail; R=/b/wired; OUT=/exp/out/ram-${WIFI:+wifi}${WIFI:-wired}.tgz; OUT=${OUT/wifi1/wifi}; rm -rf $R; cp -a /b/fin $R; mkdir -p /exp/out
# no key is built in: the computer running the test makes its own
rm -f $R/etc/dropbear/authorized_keys; find $R/etc/dropbear -name '*host_key' | grep -q . && { echo 'FAIL: contains a host key'; exit 1; }
printf ". /lib/functions/uci-defaults.sh\nboard_config_update\nucidef_set_interface_lan 'eth0 eth1'\nboard_config_flush\nexit 0\n" > $R/etc/board.d/02_network
find $R -name '*.ko' | grep -q . && { echo "FAIL: contains drivers"; exit 1; }
[ ! -e $R/opt/telstra ] || { echo "FAIL: contains vendor programs"; exit 1; }
grep -rlE 'mt_gpio|/proc/ccci_|mmcblk' $R/etc $R/lib/preinit $R/lib/functions 2>/dev/null | sed 's/^/mentions hardware: /' || true
if [ -n "${WIFI:-}" ]; then mkdir -p $R/ram; touch $R/ram/want-wifi; install -m 755 /exp/ram/wifi-test.sh $R/ram/wifi-test.sh; fi
if [ -n "${MODEM:-}" ]; then OUT=/exp/out/${MODEM_OUT:-ram-modem.tgz}; mkdir -p $R/ram; touch $R/ram/want-modem; install -m 644 ${MODEM_LIST:-/exp/ram/modem.list} $R/ram/modem.list; [ -f /exp/ram/modem-test.sh ] && install -m 755 /exp/ram/modem-test.sh $R/ram/modem-test.sh; fi
bash /exp/ram/make-tgz.sh $R $OUT
