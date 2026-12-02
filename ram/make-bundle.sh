#!/bin/bash
# Makes the folder copied to the Linux desktop. Contains no private keys or passwords. Needs the router's PUBLIC identity in $1.
set -euo pipefail; cd "$(dirname "$0")"; MODE=${2:-wired}; NAME=telstra-ram-test; [ $MODE = wifi ] && NAME=telstra-wifi-test; [ $MODE = modem ] && NAME=telstra-5g-test; [ $MODE = full ] && NAME=telstra-full-test; NAME=${BUNDLE_NAME:-$NAME}; B=../out/$NAME; rm -rf $B $B.tgz; mkdir -p $B
cp linux/run-test.sh ram-switch.sh $B/; cp ${BUNDLE_IMG:-../out/ram-$MODE.tgz} $B/system.tgz; echo $MODE > $B/mode; cp "$1" $B/router_known_hosts; chmod 755 $B/run-test.sh; chmod 644 $B/ram-switch.sh $B/system.tgz $B/mode $B/router_known_hosts
(cd $B && { command -v sha256sum >/dev/null && sha256sum run-test.sh ram-switch.sh system.tgz mode router_known_hosts || shasum -a 256 run-test.sh ram-switch.sh system.tgz mode router_known_hosts; } > SHA256SUMS)
grep -rl 'PRIVATE KEY' $B && { echo "FAIL: private key in the files"; exit 1; } || true
COPYFILE_DISABLE=1 tar --no-xattrs -C ../out -czf $B.tgz $NAME; ls -la $B.tgz | awk '{print $5" bytes"}'
