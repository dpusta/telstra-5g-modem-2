#!/bin/bash
# First install from the STOCK firmware (see docs/INSTALL.md). Host side, after ./build.sh setup and ./build.sh image.
# usage: make-install-bundle.sh <out/telstra-imageN-PRIVATE.img> <router_known_hosts>
#   router_known_hosts: the stock router's SSH host key line (ssh-keyscan -t rsa 192.168.1.1 > router_known_hosts, checked by you)
# Makes out/install-bundle-PRIVATE/ with run-flash-mac.sh (Mac, Wi-Fi) and run-install-linux.sh (Linux, cable, in stages):
# a one-time cold start into a memory-only copy of our system
# (no storage writes), full checks on the real hardware, then telstra-flash writes rootfs_b in the proven order.
set -euo pipefail; cd "$(dirname "$0")"
I=$1; K=$2; C=${BUILD_CONTAINER:-telstra-build}; B=out/install-bundle-PRIVATE
[ -f "$I" ] && [ -s "$K" ] || { sed -n '3,6p' "$0"; exit 2; }
X(){ docker exec -i $C "$@"; }
sum256(){ if command -v sha256sum >/dev/null; then sha256sum "$@"; else shasum -a 256 "$@"; fi; }
echo "##### memory-only system for the cold start (no vendor files inside: they are copied from the router's own system)"
X bash -c 'SSID24=OpenWrt-24 COLD=hwnat bash /exp/build-ram-full.sh /exp/out/ram-cold-PRIVATE.tgz' | tail -2
echo "##### write order: the smallest proven critical part"
CUT=$(X python3 -c 'import struct;u=struct.unpack_from("<Q",open("/b/rootfs_b.img","rb").read(96),40)[0];print((u+(1<<20)-1)>>20)')
F=""; for f in $(seq 8 64); do X python3 /exp/check-first.py /exp/$I $f $CUT >/dev/null 2>&1 && { F=$f; break; }; done
[ -n "$F" ] || { echo "no proven critical part found"; exit 1; }; echo "critical part: first $F MiB (stock system uses $CUT MiB)"
echo "##### the Mac and Linux scripts"
IS=$(sum256 "$I" | cut -d' ' -f1)
python3 -I cold/mac/make.py >/dev/null; IMAGE_SHA=$IS IMAGE_FIRST=$F python3 -I flash/mac/make.py >/dev/null; bash -n flash/mac/run-flash-mac.sh
IMAGE_SHA=$IS IMAGE_FIRST=$F python3 -I flash/linux/make.py >/dev/null; bash -n flash/linux/run-install-linux.sh
rm -rf $B; mkdir -m 700 -p $B
cp out/ram-cold-PRIVATE.tgz $B/system.tgz; cp ram/ram-switch.sh cold/S000zcoldtest cold/cold-install.sh cold/cold-remove.sh flash/telstra-flash flash/flash-run flash/mac/run-flash-mac.sh flash/linux/run-install-linux.sh check-first.py $B/
cp "$K" $B/router_known_hosts; echo full > $B/mode; echo "SEC=1500; LATE=2100; GIVEUP=3000; WAITMIN=35; MAXDL=16; MIN5=6; MIN2=3; PINGS=30; MINPING=150" > $B/plan
gzip -9nc "$I" > $B/new.img.gz; echo "$IS" > $B/image.sum; echo $F > $B/image.first; chmod 700 $B/run-flash-mac.sh $B/run-install-linux.sh
(cd $B && sum256 system.tgz ram-switch.sh S000zcoldtest cold-install.sh cold-remove.sh router_known_hosts mode plan telstra-flash flash-run run-flash-mac.sh run-install-linux.sh new.img.gz image.sum image.first check-first.py > SHA256SUMS)
echo "bundle ready: $B (Mac: DRYRUN=1 $B/run-flash-mac.sh first. Linux: STAGE=dry $B/run-install-linux.sh first)"
