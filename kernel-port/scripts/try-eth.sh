#!/bin/bash
# iterate quickly on Ethernet (mtk_eth_soc + MT6890 SGMII analog init), the MT7531 DSA switch, the PHYs and the DT (same tree and config as build.sh)
set -uo pipefail
bash /p/scripts/prepare.sh || exit 1
cd /k/linux
make ARCH=arm64 -j"$(nproc)" drivers/net/ethernet/mediatek/ drivers/net/dsa/ drivers/net/phy/ dtbs > /k/eth.log 2>&1
rc=$?
echo "--- error lines: $(grep -cE 'error:' /k/eth.log)"
grep -E "error:" /k/eth.log | sed 's|/k/linux/||' | sort | uniq -c | sort -rn | head -25
exit $rc
