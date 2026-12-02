#!/bin/bash
# Inside the build container (optional). usage: prepare-fibocom.sh "<fg360-na firmware update.zip>"
# Unpacks Fibocom's own FG360 NA system image to /b/fibocom-root, so the build can use Fibocom's builds of the few vendor
# files that the router's reseller firmware had rebuilt (data/fibocom-na.list pins each file). Never redistribute them.
set -euo pipefail
Z=$1; [ "$(sha256sum < "$Z" | cut -d' ' -f1)" = d563ed21a5bd88ad11b7f0825ee48634bd9944d4daedede13120aa0cc18ee610 ] || { echo "not the expected FG360-NA package"; exit 1; }
T=$(mktemp -d); python3 -I -c 'import zipfile,sys; z=zipfile.ZipFile(sys.argv[1]); z.extract("FG360-NA/root.squashfs", sys.argv[2])' "$Z" $T
rm -rf /b/fibocom-root; unsquashfs -q -n -no-xattrs -d /b/fibocom-root $T/FG360-NA/root.squashfs >/dev/null; rm -rf $T
while read -r h p; do [ "$(sha256sum < /b/fibocom-root/$p | cut -d' ' -f1)" = "$h" ] || { echo "Fibocom file differs from the pinned one: $p"; exit 1; }; done < /exp/data/fibocom-na.list
echo "Fibocom files ready in /b/fibocom-root"
