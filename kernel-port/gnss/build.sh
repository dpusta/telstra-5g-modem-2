#!/bin/bash
# Run in a disposable Linux 6.12.122 tree after the MT6890 port patches.
set -euo pipefail
W=$(cd "$(dirname "$0")" && pwd)
A=${SDK_MTK:?use an unpacked scratch SDK release_sdk/mtk directory}/package/kernel/connectivity
E=$SDK_MTK/ext_kernel-4.19
export ARCH=arm64 CROSS_COMPILE=${CROSS_COMPILE:-aarch64-linux-gnu-}
test -f .config
test "$(make -s kernelversion)" = 6.12.122
test -n "${OUTPUT:?set a private output directory}"
mkdir -p "$OUTPUT"
patch -p1 < "$W/kernel.patch"
patch -d "$A" -p1 < "$W/connectivity.patch"
patch -d "$A" -p1 < "$W/ready.patch"
if [ "${TRACE:-0}" = 1 ]; then patch -d "$A" -p1 < "$W/trace.patch"; fi
cp -r "$W/overlay/." .
test -s .config
make olddefconfig
make -j8 Image modules mediatek/mt6890-meteor2.dtb
test -s Module.symvers
for m in conninfra gps; do
X=""; if [ "$m" = gps ]; then X=$A/conninfra/Module.symvers; fi; make KBUILD_EXTRA_SYMBOLS="$X" -j6 M=$A/$m GPS_SRC_FOLDER=$A/gps CONNINFRA_SRC_FOLDER=$A/conninfra MTK_PLATFORM=mt6880 CONFIG_MTK_COMBO_CHIP='"CONSYS_6880"' KCFLAGS="-DMTK_CONNINFRA_CLOCK_BUFFER_API_AVAILABLE=1 -I$A/conninfra/debug_utility -I$A/conninfra/conf/include -I$E/drivers/misc/mediatek/connectivity/common -I$E/drivers/misc/mediatek/include/mt-plat -I$E/include -I$E/drivers -include $W/compat.h -I$A/gps/data_link/hw/inc/mt6880 -I$A/gps/data_link/hw/inc/mt6880/coda_gen -I$A/conninfra/include -I$A/conninfra -I$A/conninfra/platform/include -I$A/conninfra/base/include -I$A/conninfra/core/include -I$A/conninfra/platform/mt6880/include" modules
done
mkdir -p "$OUTPUT/power"
cp "$W/vcn18.c" "$OUTPUT/power/"
echo 'obj-m := vcn18.o' > "$OUTPUT/power/Makefile"
make M="$OUTPUT/power" modules
for f in "$A/conninfra/conninfra.ko" "$A/gps/gps_drv.ko" "$OUTPUT/power/vcn18.ko"; do
 scripts/sign-file sha256 certs/signing_key.pem certs/signing_key.x509 "$f"
done
# The module ABI alone cannot identify built-in USB or PPP drivers.
objcopy=$(command -v aarch64-linux-gnu-objcopy || command -v objcopy)
"$objcopy" -j .notes -O binary vmlinux "$OUTPUT/kernel.notes"
test -s "$OUTPUT/kernel.notes"
cp arch/arm64/boot/{Image,dts/mediatek/mt6890-meteor2.dtb} $A/{gps/gps_drv,conninfra/conninfra}.ko "$OUTPUT/"
