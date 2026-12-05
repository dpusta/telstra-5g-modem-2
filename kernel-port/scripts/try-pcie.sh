#!/bin/bash
# iterate quickly on the PCIe host + PHY overlays and the DT (same tree and config as build.sh)
set -uo pipefail
bash /p/scripts/prepare.sh || exit 1
cd /k/linux
make ARCH=arm64 -j"$(nproc)" drivers/pci/controller/ drivers/phy/mediatek/ dtbs > /k/pcie.log 2>&1
rc=$?
echo "--- error lines: $(grep -cE 'error:' /k/pcie.log)"
grep -E "error:" /k/pcie.log | sed 's|/k/linux/||' | sort | uniq -c | sort -rn | head -25
exit $rc
