#!/bin/bash
# Makes the folder copied to the Linux desktop. Contains no private keys or passwords. Needs the router's PUBLIC identity in $1.
set -euo pipefail; cd "$(dirname "$0")"; MODE=${2:-wired}; NAME=telstra-ram-test; [ $MODE = wifi ] && NAME=telstra-wifi-test; [ $MODE = modem ] && NAME=telstra-5g-test; [ $MODE = full ] && NAME=telstra-full-test; NAME=${BUNDLE_NAME:-$NAME}; B=../out/$NAME; rm -rf $B $B.tgz; mkdir -p $B
IMG=${BUNDLE_IMG:-../out/ram-$MODE.tgz}
# the modem image carries its own copy of the modem list and test: refuse one built before they last changed
if [ $MODE = modem ] && [ -z "${BUNDLE_IMG:-}" ]; then for f in modem.list modem-test.sh; do tar -xzOf "$IMG" ./ram/$f 2>/dev/null | cmp -s - $f || { echo "FAIL: $IMG was built from an older ram/$f. Rebuild it first, in the build container: MODEM=1 bash /exp/ram/build-wired.sh"; exit 1; }; done; fi
# each test image is built by its own script and carries a marker for its mode: refuse one built for another mode
if [ -z "${BUNDLE_IMG:-}" ]; then
	have=$(tar -tzf "$IMG" | grep -Ex '\./ram/want-(wifi|modem|full)' | sed 's#.*want-##' | sort | tr '\n' ' ' || true); want=$([ $MODE = wired ] || echo "$MODE ")
	[ "$have" = "$want" ] || { case $MODE in full) how="bash /exp/build-ram-full.sh /exp/out/ram-full.tgz (SSID24=OpenWrt-24 for the 2.4 GHz name)";; wifi) how="WIFI=1 bash /exp/ram/build-wired.sh";; modem) how="MODEM=1 bash /exp/ram/build-wired.sh";; *) how="bash /exp/ram/build-wired.sh";; esac; echo "FAIL: $IMG is not a $MODE test image (it is marked: ${have:-wired}). Build it in the build container with: $how"; exit 1; }
fi
cp linux/run-test.sh ram-switch.sh $B/; cp "$IMG" $B/system.tgz; echo $MODE > $B/mode; cp "$1" $B/router_known_hosts; chmod 755 $B/run-test.sh; chmod 644 $B/ram-switch.sh $B/system.tgz $B/mode $B/router_known_hosts
(cd $B && { command -v sha256sum >/dev/null && sha256sum run-test.sh ram-switch.sh system.tgz mode router_known_hosts || shasum -a 256 run-test.sh ram-switch.sh system.tgz mode router_known_hosts; } > SHA256SUMS)
grep -rl 'PRIVATE KEY' $B && { echo "FAIL: private key in the files"; exit 1; } || true
COPYFILE_DISABLE=1 tar --no-xattrs -C ../out -czf $B.tgz $NAME; ls -la $B.tgz | awk '{print $5" bytes"}'
