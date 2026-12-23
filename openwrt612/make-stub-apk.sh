#!/bin/bash
# On the host (needs Docker): an empty package that tells apk the router's 6.12 kernel already provides the built-in
# nftables, flow offload, iptables-compat, SQM/sched, WireGuard, 802.1Q and TUN drivers (checked in build-in-container.sh).
set -euo pipefail
cd "$(dirname "$0")"
mkdir -p work
docker run --rm --platform linux/arm64 -v "$PWD/work:/w" alpine:3.23 sh -c 'mkdir -p /tmp/empty; V=6.12.122
apk mkpkg --info name:telstra-kernel-612 --info version:$V-r4 --info arch:aarch64_cortex-a53 \
  --info "description:Stand-in for networking, nftables, SQM, PPPoE, WireGuard and TUN drivers built into the 6.12 kernel" \
  --info "license:none" \
  --info "provides:kmod-ppp=$V kmod-pppox=$V kmod-pppoe=$V kmod-slhc=$V kmod-lib-crc-ccitt=$V kmod-nft-core=$V kmod-nft-fib=$V kmod-nft-nat=$V kmod-nft-offload=$V kmod-nf-flow=$V kmod-nf-conntrack=$V kmod-nf-conntrack6=$V kmod-nf-nat=$V kmod-nf-log=$V kmod-nf-log6=$V kmod-nf-reject=$V kmod-nf-reject6=$V kmod-nfnetlink=$V kmod-nf-conntrack-netlink=$V kmod-lib-crc32c=$V kmod-ipt-core=$V kmod-ipt-conntrack=$V kmod-ipt-nat=$V kmod-ipt-ipopt=$V kmod-ip6tables=$V kmod-sched-core=$V kmod-sched-cake=$V kmod-ifb=$V kmod-wireguard=$V kmod-8021q=$V kmod-tun=$V" \
  --files /tmp/empty --output /w/telstra-kernel-612.apk'
ls -la work/telstra-kernel-612.apk
