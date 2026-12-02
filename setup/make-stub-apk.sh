#!/bin/bash
# On the host (needs Docker): an empty package that tells apk the router's kernel already provides the iptables drivers.
set -euo pipefail; cd "$(dirname "$0")/.."; mkdir -p work
docker run --rm --platform linux/arm64 -v "$PWD/work:/w" alpine:3.23 sh -c 'mkdir -p /tmp/empty; V=4.19.190
apk mkpkg --info name:telstra-vendor-kernel --info version:$V-r2 --info arch:aarch64_cortex-a53 --info "description:Stand-in for firewall drivers already supplied by the router kernel" --info "license:none" --info "provides:kmod-ipt-core=$V kmod-ipt-conntrack=$V kmod-ipt-nat=$V kmod-nf-conntrack6=$V kmod-ip6tables=$V kmod-nf-conntrack-netlink=$V" --files /tmp/empty --output /w/telstra-vendor-kernel.apk'
ls -la work/telstra-vendor-kernel.apk
