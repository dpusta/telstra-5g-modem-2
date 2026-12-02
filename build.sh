#!/bin/bash
# Build driver (host side, needs Docker). See docs/BUILD.md.
#   ./build.sh setup <rootfs_b.img> [<fg360-na firmware update.zip>]   once: build container, official OpenWrt tools/keys, YOUR router's vendor files, stub package,
#                                     official SDK build of the patched ubusd + telstra-at + telstra-gpio, official base system
#   ./build.sh image                  the flash image (out/telstra-image<V>-PRIVATE.img) and upgrade file (out/telstra-upgrade<V>-PRIVATE.bin)
#   ./build.sh shell                  a shell in the build container (repo at /exp, work folder /b)
# Optional: BUILD_CONTAINER, BUILD_IMAGE, WORK_VOLUME, SDK_VOLUME (names), VERSION (default 5),
# RESELLER_KERNEL=1 (include the router's own /bin/modem_status: needed while the reseller's kernel, which refuses to
# start without that file, is still in a boot slot; by default it is left out, for Fibocom's kernel in both slots).
# Outputs contain the router's own vendor files: keep them private, never publish them.
set -euo pipefail; cd "$(dirname "$0")"
C=${BUILD_CONTAINER:-telstra-build}; IMG=${BUILD_IMAGE:-telstra-builder}; WV=${WORK_VOLUME:-telstra-work}; SV=${SDK_VOLUME:-telstra-sdk}; V=${VERSION:-5}
usage(){ sed -n "2,9p" "$0"; exit 2; }
ensure(){ docker image inspect $IMG >/dev/null 2>&1 || docker build -t $IMG setup
	docker ps --format '{{.Names}}' | grep -qx $C || { docker rm -f $C >/dev/null 2>&1 || true; docker run -d --name $C -v "$PWD:/exp" -v $WV:/b $IMG sleep infinity >/dev/null; }; }
X(){ docker exec -i $C "$@"; }
case "${1:-}" in
setup)
	[ -f "${2:-}" ] || usage; ensure; mkdir -p out work
	docker cp "$2" $C:/b/rootfs_b.img
	X bash /exp/setup/fetch-tools.sh
	X bash /exp/setup/prepare-vendor.sh /b/rootfs_b.img
	if [ -n "${3:-}" ]; then docker cp "$3" $C:/b/fibocom-na.zip; X bash /exp/setup/prepare-fibocom.sh /b/fibocom-na.zip; fi
	bash setup/make-stub-apk.sh
	docker run --rm --platform linux/amd64 -v "$PWD:/exp" -v $SV:/s debian:trixie bash /exp/sdk-build.sh
	X bash /exp/build-base.sh
	X bash /exp/finalize.sh
	echo "SETUP FINISHED: now ./build.sh image" ;;
image)
	ensure; I=/exp/out/telstra-image$V-PRIVATE.img; U=/exp/out/telstra-upgrade$V-PRIVATE.bin
	NSF=1; [ "${RESELLER_KERNEL:-}" = 1 ] && NSF=0
	FB=$(X sh -c '[ -d /b/fibocom-root ] && echo 1 || echo 0')
	X bash -c "set -e; umask 022; export FIBOCOM=$FB; T=\$(mktemp -d /b/img.XXXXXX); bash /exp/build-full-base.sh \$T/r; NO_START_FILE=$NSF HWNAT=1 FLASHIMG=1 bash /exp/build-full-hw.sh \$T/r
		NO_START_FILE=$NSF VERSION=$V bash /exp/build-full-extra.sh \$T/r; rm -f $I $U; bash /exp/make-full-image.sh \$T/r $I; chmod 600 $I; VERSION=$V bash /exp/make-upgrade.sh $I $U; rm -rf \$T"
	echo "IMAGE FINISHED: out/telstra-image$V-PRIVATE.img (raw, for the first install) and out/telstra-upgrade$V-PRIVATE.bin (LuCI / sysupgrade)" ;;
shell) ensure; docker exec -it $C bash ;;
*) usage ;;
esac
