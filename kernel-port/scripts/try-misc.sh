#!/bin/bash
# iterate quickly on our vendor eCCCI/CCMNI subtree (same tree and config as build.sh)
set -uo pipefail
bash /p/scripts/prepare.sh || exit 1
cd /k/linux
make ARCH=arm64 -j"$(nproc)" drivers/misc/mediatek/ > /k/misc.log 2>&1
rc=$?
echo "--- error lines: $(grep -cE 'error:' /k/misc.log)"
grep -E "error:" /k/misc.log | sed 's|/k/linux/||' | sort | uniq -c | sort -rn | head -25
exit $rc
