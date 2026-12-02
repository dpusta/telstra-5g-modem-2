#!/bin/bash
# VM only: use the test kernel's own firewall drivers (separate files, like on the router). $1 = list of original files, $2 = our system
M=/exp/test-kernel/mods-TEST-ONLY; L=$2/etc/modules.d/10-telstra; cp "$L" "$2/ram/vm-full-driver-list"; : > "$L.n"; n=0
while read -r m; do
	[ -f "$M/$m.ko" ] || continue
	h=$(sha256sum "$M/$m.ko" | cut -d' ' -f1); sed -i -E "s#^[0-9a-f]{64} lib/modules/4.19.190/$m\.ko #$h lib/modules/4.19.190/$m.ko #" "$1"
	grep -q "^$h lib/modules/4.19.190/$m.ko " "$1" || { echo "driver $m was not put in the list"; exit 1; }
	echo "$m" >> "$L.n"; n=$((n+1))
done < "$L"
mv "$L.n" "$L"; echo "VM drivers that our system will load: $n ($(tr '\n' ' ' < "$L"))"
for m in x_tables ip_tables iptable_filter ip6_tables ip6table_filter nf_conntrack; do grep -qx $m "$L" || { echo "missing VM driver: $m"; exit 1; }; done
