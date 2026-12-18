#!/bin/bash
# Build only patched packages with the official OpenWrt 25.12.6 SDK (x86_64 container)
set -euo pipefail; export DEBIAN_FRONTEND=noninteractive FORCE_UNSAFE_CONFIGURE=1
apt-get update -qq >/dev/null; apt-get install -y -qq build-essential clang flex bison g++ gawk gettext git libncurses-dev libssl-dev python3 python3-setuptools rsync swig unzip zlib1g-dev file wget curl zstd ca-certificates xz-utils >/dev/null
N=openwrt-sdk-25.12.6-mediatek-filogic_gcc-14.3.0_musl.Linux-x86_64; U=https://downloads.openwrt.org/releases/25.12.6/targets/mediatek/filogic
mkdir -p /s /exp/sdk-out /exp/out && cd /s; [ -s sdk.tar.zst ] || curl -fsSL "$U/$N.tar.zst" -o sdk.tar.zst; curl -fsSL "$U/sha256sums" -o sums
W=$(awk -v f="*$N.tar.zst" '$2==f{print $1}' sums); [ -n "$W" ] && [ "$W" = "$(sha256sum sdk.tar.zst | cut -d' ' -f1)" ] && echo "official SDK checksum OK" || { echo "SDK checksum MISMATCH"; exit 1; }
[ -d $N ] || tar --zstd -xf sdk.tar.zst; cd $N; echo "base feed: $(grep -E '^src-git.* base ' feeds.conf.default)"
./scripts/feeds update base >/s/feeds.log 2>&1 || { tail -15 /s/feeds.log; exit 1; }
D=feeds/base/package/system/ubus; [ -d $D ] || D=$(dirname "$(grep -rl '^PKG_NAME:=ubus$' feeds/base --include=Makefile | head -1)")
echo "package folder: $D"; grep -E '^PKG_(SOURCE_VERSION|SOURCE_DATE|RELEASE|MIRROR_HASH|ABI)' $D/Makefile
grep -q 'PKG_SOURCE_VERSION:=24864e78' $D/Makefile || { echo "SOURCE VERSION DIFFERS FROM THE ONE WE PATCHED"; exit 1; }
mkdir -p $D/patches && cp /exp/patches/ubus/*.patch $D/patches/
sed -i -E 's/^PKG_RELEASE:=.*/PKG_RELEASE:=99/' $D/Makefile
./scripts/feeds install ubus >>/s/feeds.log 2>&1; make defconfig >/s/def.log 2>&1
make package/ubus/compile -j1 V=s > /exp/sdk-out/build.log 2>&1 || { L=$(grep -nE "\*\*\* \[|[^a-z]error:|undefined reference|cannot find|No such file" /exp/sdk-out/build.log | head -1 | cut -d: -f1); echo "##### first failure (line $L)"; sed -n "$((L>6?L-6:1)),$((L+4))p" /exp/sdk-out/build.log | cut -c1-220; echo "##### messages only"; grep -vE "^(aarch64-openwrt|/s/|gcc|ccache|make|cp |install |find |touch )" /exp/sdk-out/build.log | grep -iE "error|fail|undefined|cannot|not found|killed|signal|segmentation|No such" | head -12 | cut -c1-200; exit 1; }

grep -E 'Applying .*900-urandom|patching file ubusd_id.c' /exp/sdk-out/build.log | head -3; grep -E 'warning: .*ubusd_id' /exp/sdk-out/build.log | head || true
rm -f /exp/sdk-out/ubus*.apk; find bin -name 'ubusd-*.apk' -exec cp {} /exp/sdk-out/ \;; ls -la /exp/sdk-out; sha256sum /exp/sdk-out/*.apk; echo "UBUSD BUILD FINISHED"
# our modem tools (full/at/), with the same SDK's aarch64 musl compiler
export STAGING_DIR=$PWD/staging_dir; CC=$(ls $STAGING_DIR/toolchain-aarch64_cortex-a53_*_musl/bin/aarch64-openwrt-linux-musl-gcc)
$CC -Os -Wall -Wextra -o /exp/out/telstra-at /exp/full/at/telstra-at.c -ldl && ${CC%gcc}strip /exp/out/telstra-at
sha256sum < /exp/full/at/telstra-at.c | cut -d' ' -f1 > /exp/out/telstra-at.src-sha256; file /exp/out/telstra-at; echo "TELSTRA-AT BUILD FINISHED"
$CC -Os -Wall -Wextra -o /exp/out/telstra-bands /exp/full/at/telstra-bands.c -ldl
${CC%gcc}strip /exp/out/telstra-bands
$CC -Os -Wall -Wextra -o /exp/out/telstra-gpio /exp/full/gpio/telstra-gpio.c && ${CC%gcc}strip /exp/out/telstra-gpio && echo "TELSTRA-GPIO BUILD FINISHED"
