#!/bin/bash
. /exp/vmguard-lib.sh; truncate -s 0 serial.log; boot good.img
for i in $(seq 1 20); do r=$(timeout 10 ssh -i key -p 2301 -F /dev/null -o IdentitiesOnly=yes -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o ConnectTimeout=4 -o BatchMode=yes root@127.0.0.1 'echo up' 2>&1 </dev/null | grep -v 'Permanently added' | tail -2); [ "$r" = up ] && break; sleep 2; done
echo "SSH says: $r"; echo "records: $(rec good.img)"
echo "##### raw answers"; S 'echo "telstra-mode: [$(cat /etc/telstra-mode 2>/dev/null)]"; cat /proc/mounts | cut -c1-110; ls -la /etc/preinit /etc/preinit.openwrt /etc/rc.d/S99bootguard; ps w | grep -E "bootguard|preinit" | grep -v grep'
echo "##### my status check: [$(mode)]"
echo "##### messages"; tr -d '\r' < serial.log | grep -iE 'bootguard|rescue|mount_root|EXT4|overlay|dropbear|error|fail|not found' | cut -c1-140 | head -30
echo "##### first lines after the kernel starts our program"; tr -d '\r' < serial.log | sed -n '/Run \/etc\/preinit/,$p' | head -24 | cut -c1-130; off
