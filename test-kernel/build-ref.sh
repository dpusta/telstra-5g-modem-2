#!/bin/bash
# ANALYSIS ONLY: official Linux 4.19.190 with the router kernel's own settings, to compare functions. Never run or flash it.
set -euo pipefail
export DEBIAN_FRONTEND=noninteractive
apt-get update -qq >/dev/null; apt-get install -y -qq build-essential gcc-11 bc bison flex libssl-dev libelf-dev python3 curl xz-utils ca-certificates kmod >/dev/null
mkdir -p /k && cd /k; V=4.19.190; BASE=https://cdn.kernel.org/pub/linux/kernel/v4.x
curl -fsSL "$BASE/linux-$V.tar.xz" -o l.tar.xz; curl -fsSL "$BASE/sha256sums.asc" -o sums
[ "$(awk -v f="linux-$V.tar.xz" '$2==f{print $1}' sums)" = "$(sha256sum l.tar.xz | cut -d' ' -f1)" ] && echo "kernel source checksum OK" || { echo MISMATCH; exit 1; }
tar -xf l.tar.xz; cd linux-$V; M='make ARCH=arm64 CC=gcc-11 HOSTCC=gcc-11 KCFLAGS=-w'
cp /out/config-vendor-4.19.190 .config
./scripts/config -d DEBUG_INFO -d WERROR -d MTK_WERROR -d LTO -d CFI --set-str INITRAMFS_SOURCE "" --set-str EXTRA_FIRMWARE "" --set-str LOCALVERSION "" -d LOCALVERSION_AUTO
$M -s olddefconfig
echo "settings kept the same as the router's: $(comm -12 <(grep -E '^CONFIG_' /out/config-vendor-4.19.190 | sort) <(grep -E '^CONFIG_' .config | sort) | wc -l) of $(grep -cE '^CONFIG_' /out/config-vendor-4.19.190)"
$M -j"$(nproc)" vmlinux > /k/b.log 2>&1 || { grep -E 'error|Error' /k/b.log | head -12; echo "BUILD FAILED"; exit 1; }
cp vmlinux /out/vmlinux-REF-ANALYSIS-ONLY; cp .config /out/config-REF-ANALYSIS-ONLY
mkdir -p /out/ref-src; cp -r init fs/squashfs fs/exec.c fs/open.c fs/namei.c fs/binfmt_elf.c fs/binfmt_script.c fs/namespace.c kernel/reboot.c kernel/panic.c /out/ref-src/ 
ls -la /out/vmlinux-REF-ANALYSIS-ONLY; echo "REFERENCE BUILD FINISHED"
