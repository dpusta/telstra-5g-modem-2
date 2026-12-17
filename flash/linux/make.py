# Makes flash/linux/run-install-linux.sh: the Mac installer (flash/mac/make.py, from the cold-start test that passed on
# the router) with the Wi-Fi steps replaced by the cable checks of ram/linux/run-test.sh, and run in stages:
#   STAGE=dry    copies and checks everything, writes nothing, restarts nothing
#   STAGE=cold   the cold start into memory and every check before the write, then back to the original system
#   STAGE=check  the same, plus the flasher's read-only check of the target partition
#   STAGE=flash  the same, then, only after you type FLASH, telstra-flash writes rootfs_b (p41) ONLY
# Every replacement must match exactly the number of times given. Needs IMAGE_SHA and IMAGE_FIRST, like flash/mac/make.py.
import os, subprocess, sys, tempfile
D = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "..") + "/"
t = tempfile.NamedTemporaryFile(delete=False); t.close()
subprocess.run([sys.executable, "-I", D + "flash/mac/make.py"], env=dict(os.environ, FLASH_OUT=t.name), check=True, stdout=subprocess.DEVNULL)
s = open(t.name).read(); os.unlink(t.name)

def r(a, b, n=1):
    global s
    assert s.count(a) == n, (s.count(a), n, a[:140]); s = s.replace(a, b)

def cut(a, z, b):  # replace from a up to (not including) z
    global s
    assert s.count(a) == 1, (s.count(a), a[:140]); i = s.index(a); j = s.index(z, i); s = s[:i] + b + s[j:]

# --- header, folder, stage
r("# FLASH: the tested cold start, then telstra-flash writes rootfs_b (p41) ONLY. Made by flash/mac/make.py from\n",
  "# INSTALL FROM LINUX, BY CABLE. Made by flash/linux/make.py from the Mac installer (flash/mac/make.py), which was made from\n")
r("# Mac version, made from ram/linux/run-test.sh: the same checks, but over Wi-Fi and without prompts (the owner is away and approved this run).\n",
  "# The same steps and checks as the Mac installer, over a network cable, in stages (run them in this order):\n"
  "#   STAGE=dry ./run-install-linux.sh     copies and checks everything, writes nothing, restarts nothing\n"
  "#   STAGE=cold ./run-install-linux.sh    cold start into memory, every check before the write, then back to the original system\n"
  "#   STAGE=check ./run-install-linux.sh   the same, plus the flasher's read-only check of rootfs_b. Nothing is written\n"
  "#   STAGE=flash ./run-install-linux.sh   the same, then, only after you type FLASH, writes rootfs_b (p41) ONLY\n")
r('cd "$(dirname "$0")" || exit 1', 'cd "$(dirname "$(readlink -f "$0")")" || exit 1')
r("IF=${WIFI_IF:-}; NET=OpenWrt; NETS='OpenWrt OpenWrt-24'; sha256sum(){ shasum -a 256 \"$@\"; }",
  "NET=OpenWrt; STAGE=${STAGE:-}; [ -n \"${DRYRUN:-}\" ] && STAGE=dry\n"
  "case \"$STAGE\" in dry|cold|check|flash) ;; *) echo \"Choose a stage: STAGE=dry, then STAGE=cold, STAGE=check and STAGE=flash (see the top of this file). Nothing was changed.\"; exit 1;; esac")
r("for c in ssh ssh-keygen shasum timeout networksetup dig curl awk grep; do",
  "for c in ssh ssh-keygen sha256sum timeout ip ping curl getent gzip tar awk grep; do")
cut("# the Mac's Wi-Fi port:", "shasum -a 256 -c SHA256SUMS", "")
r("shasum -a 256 -c SHA256SUMS >/dev/null", "sha256sum --quiet -c SHA256SUMS")
n = s.count("shasum -a 256"); assert n >= 3, n; s = s.replace("shasum -a 256", "sha256sum")

# --- Wi-Fi handling out, cable checks in (from ram/linux/run-test.sh)
lin = open(D + "ram/linux/run-test.sh").read()
a = lin.index("if [ -z \"$VM\" ]; then\n\troute=$(ip -o route get"); z = lin.index("fi\n", lin.index("say \"cable connection OK", a)) + 3
cable = lin[a:z]
cut("saved1(){", "OLD=(ssh -F /dev/null",
    "cleanup(){ ssh -F /dev/null -S \"$CTL\" -O exit x >/dev/null 2>&1; rm -rf \"$W\"; }\ntrap cleanup EXIT\n" + cable +
    "[ -n \"${AVOID_HOST:-}\" ] && ping -c 2 -W 1 \"$AVOID_HOST\" >/dev/null 2>&1 && stop \"$AVOID_HOST answers: turn it off first (AVOID_HOST is an optional safety check)\"\n"
    "# a cable needs no network switching: these do nothing here, so the shared steps read the same as in the Mac version\n"
    "join(){ :; }; forget(){ :; }; wifi_cycle(){ :; }; KEEPNET=\"\"\n"
    "# is the router reachable at all (used to see it go down for the restart); in the VM test, the forwarded SSH port\n"
    "alive(){ if [ -n \"$VM\" ]; then timeout 5 bash -c 'exec 3<>/dev/tcp/$0/$1 && head -c 4 <&3' $R $PORT 2>/dev/null | grep -q SSH-; else ping -c 1 -W 1 $R >/dev/null 2>&1; fi; }\n")
r("wifi_cycle(){ networksetup -setairportpower $IF off; sleep 2; networksetup -setairportpower $IF on; }\n", "")
r("networksetup -setairportpower $IF off; sleep 2; networksetup -setairportpower $IF on", "wifi_cycle", 2)
r("if ping -c 1 -W 1000 $R >/dev/null 2>&1; then pf=0;", "if alive; then pf=0;")
r("clock(){ date -r $((T0+$1)) +%H:%M:%S; }", 'clock(){ date -d "@$((T0+$1))" +%H:%M:%S; }')
r("-o ConnectTimeout=4 root@$R true 2>&1 </dev/null | grep -q 'Permission denied'; }",
  "-o ConnectTimeout=4 ${VM:+-o HostKeyAlgorithms=+ssh-rsa} root@$R true 2>&1 </dev/null | grep -q 'Permission denied'; }")
r("$(dig +short +time=5 +tries=2 openwrt.org @$R 2>/dev/null | grep -qE '^[0-9.]+$' && echo yes)", "$(getent ahostsv4 openwrt.org >/dev/null && echo yes)")
r("E(){ timeout ${ET:-25} ssh -q -F /dev/null -p 22 ", "E(){ timeout ${ET:-25} ssh -q -F /dev/null -p $PORT ")
r('say "this Mac stays on the open network $NET. Set a Wi-Fi password and an admin password soon"',
  'say "Wi-Fi is OPEN (no password) and there is no admin password yet: set both now in LuCI, http://$R"')
n = s.count("this Mac"); s = s.replace("this Mac", "this computer")

# --- things that are true of the author's router only
r('ck "the security fixes are still on (services off, rules)" "off off 4 4" "$(',
  'say "information only (settings of the author\'s own router): wfa_dut, modem_webapi, rules: $(')
r("B1=$(O 'cat /proc/sys/kernel/random/boot_id' </dev/null); [ -n \"$B1\" ] || stop \"could not read the router's status\"\n",
  "B1=$(O 'cat /proc/sys/kernel/random/boot_id' </dev/null); [ -n \"$B1\" ] || stop \"could not read the router's status\"\n"
  "MS0=$(O 'sha256sum /bin/modem_status 2>/dev/null | cut -d\" \" -f1' </dev/null)   # the router's own start file, which the image must carry\n")
r('"bc58ec4e923c7873bcd3759d67294e69a40dbcc9a5757d9a217113cd96b3edfd cannot-run none"', '"$MS0 cannot-run none"')

# --- stages
r('if [ -n "${DRYRUN:-}" ]; then O "$CLEANTMP"', 'if [ "$STAGE" = dry ]; then O "$CLEANTMP"')
r("inst=$(O 'sh /tmp/cold/cold-install.sh' </dev/null 2>&1)",
  "if [ -z \"$VM\" ]; then\n"
  "\techo; echo \"READY (stage $STAGE). The router restarts into a copy of our system that runs from memory only. Internet goes off, usually for 10-20 minutes (at most about $WAITMIN).\"\n"
  "\techo \"While our system runs, its Wi-Fi is OPEN with NO password: keep file shares and other sensitive devices off the network.$([ \"$STAGE\" = flash ] && echo ' You are asked once more before anything is written.' || echo ' Nothing is written in this stage.')\"\n"
  "\techo \"Do not unplug the power unless this script tells you to.\"\n"
  "\tread -r -p \"Type START to begin: \" a; [ \"$a\" = START ] || { O \"$CLEANTMP\" </dev/null; stop \"you chose not to start\"; }\n"
  "fi\n"
  "inst=$(O 'sh /tmp/cold/cold-install.sh' </dev/null 2>&1)")
r('\tif [ $bad = 0 ]; then\n\t\tsay "copying the image and the flasher', '\tif [ $bad = 0 ] && [ "$STAGE" != cold ]; then\n\t\tsay "copying the image and the flasher')
r("\tif [ $bad = 0 ]; then\n\t\tN '/etc/init.d/telstra-modem stop'", "\tif [ $bad = 0 ] && [ \"$STAGE\" != cold ]; then\n\t\tN '/etc/init.d/telstra-modem stop'")
r('\tif [ $bad = 0 ]; then\n\t\tsay "flasher check (reads', '\tif [ $bad = 0 ] && [ "$STAGE" != cold ]; then\n\t\tsay "flasher check (reads')
r('\tif [ $bad = 0 ] && [ $(( SEC-$(el) )) -lt 400 ]; then',
  "\tstopped=\"\"; [ $bad = 0 ] && [ \"$STAGE\" != flash ] && { stopped=1; say \"STAGE $STAGE: every check before the write passed. Nothing was written; the router now restarts into the original system\"; }\n"
  "\tif [ $bad = 0 ] && [ -z \"$stopped\" ]; then\n"
  "\t\tif [ -n \"$VM\" ]; then a=${RAMTEST_ANSWER:-FLASH}\n"
  "\t\telse echo; echo \">>> Every check passed. Type FLASH within 5 minutes to write rootfs_b now. Anything else keeps the original system. <<<\"; a=\"\"; read -r -t 300 -p \"Type FLASH to write: \" a || true; echo; fi\n"
  "\t\t[ \"$a\" = FLASH ] || { stopped=1; say \"FLASH was not typed: nothing was written; the router now restarts into the original system\"; }\n"
  "\tfi\n"
  "\tif [ $bad = 0 ] && [ -z \"$stopped\" ] && [ $(( SEC-$(el) )) -lt 400 ]; then")
r('\tif [ $bad = 0 ]; then\n\t\tsay "FLASHING rootfs_b NOW', '\tif [ $bad = 0 ] && [ -z "$stopped" ]; then\n\t\tsay "FLASHING rootfs_b NOW')
r('say "RESULT: NOT FLASHED. The original system was kept"; bad=1',
  'if [ -n "${stopped:-}" ] && [ $bad = 0 ] && [ "$STAGE" != flash ]; then say "RESULT: STAGE $STAGE PASSED. Nothing was written; the original system is back"\n'
  'else say "RESULT: NOT FLASHED. The original system was kept"; bad=1; fi')

# --- the VM test (RAMTEST_VM=1) has no router hardware: these checks are reported as not checked there, and only there
import re
i = s.index('\nif [ -n "$up" ]; then\n\tsay "the new system answered')
s = s[:i] + '\nhw(){ if [ -n "$VM" ]; then say "VM: not checked (router hardware only): $1"; else ck "$@"; fi; }' + s[i:]
r('ck "our system loaded all ', 'hw "our system loaded all ')
r('ck "hw_nat is loaded"', 'hw "hw_nat is loaded"')
s, k = re.subn(r'ck "all (\d+) drivers are loaded, including hw_nat', r'hw "all \1 drivers are loaded, including hw_nat', s); assert k == 1, k
r('ck "the original system runs from its own partition, activation OK"', 'hw "the original system runs from its own partition, activation OK"')
for t in ('$1: modem data, mobile internet', '$1: all ', '$1: only our own partition', '$1: IMEI, calibration'):
    r('ck "' + t, 'hw "' + t)
r("grep -c 'checks passed: target mmcblk0p41,'", "grep -c \"checks passed: target $([ -n \"$VM\" ] && echo vda1 || echo mmcblk0p41),\"")

# --- internet checks go out through the cable to the router, not through another connection the computer may have
n1 = s.count("ping -n -c "); assert n1 == 2, n1; s = s.replace("ping -n -c ", "ping ${dev:+-I $dev} -n -c ")
n2 = s.count("curl -4 -s "); assert n2 == 1, n2; s = s.replace("curl -4 -s ", "curl ${dev:+--interface $dev} -4 -s ")

# --- the internet check right after the mobile connection comes up: same rule (at least 8 of 10 answers in one round),
# but more rounds for up to 60 s, because the link can still be settling. If it never passes, save what the router sees.
r("""		ck "this computer has internet through our system" yes "$(ping ${dev:+-I $dev} -n -c 10 -i 0.5 1.1.1.1 2>/dev/null | awk '/packets transmitted/{print ($4>=8) ? "yes" : "no: " $4 " of " $1}')"
""", """		inet(){ ping ${dev:+-I $dev} -n -c 10 -i 0.5 1.1.1.1 2>/dev/null | awk '/packets transmitted/{print ($4>=8) ? "yes" : "no: " $4 " of " $1}'; }
		t2=$(el); net=$(inet)
		while [ "$net" != yes ] && [ $(( $(el)-t2 )) -lt 60 ]; do say "no internet through our system yet ($net), trying again (up to 60s)"; sleep 5; net=$(inet); done
		[ "$net" = yes ] && [ $(( $(el)-t2 )) -ge 10 ] && say "internet through our system worked after $(( $(el)-t2 ))s"
		if [ "$net" != yes ]; then
			N 'd=$(ubus call network.interface.wan status | jsonfilter -e @.l3_device); echo "## wan up=$(ubus call network.interface.wan status | jsonfilter -e @.up) device=$d data=$([ -e /tmp/telstra/OK ] && echo ok || echo not-ok)"; echo "## addresses and routes"; ip -4 addr; ip -4 route; echo "## the router itself, over the mobile link"; ping -c 5 -W 2 ${d:+-I $d} 1.1.1.1 2>&1 | tail -n 3; echo "## forwarding"; cat /proc/sys/net/ipv4/ip_forward; iptables -L FORWARD -v -n 2>&1 | head -n 25; echo "## NAT"; iptables -t nat -L POSTROUTING -v -n 2>&1 | head -n 25; echo "## connections"; cat /proc/sys/net/netfilter/nf_conntrack_count 2>&1; echo "## system log"; logread 2>&1 | tail -n 80; echo "## kernel log"; dmesg | tail -n 40' > "$OUT/internet-check-PRIVATE.txt"
			say "what the router saw is in internet-check-PRIVATE.txt (it contains the mobile addresses; check before sharing)"
		fi
		ck "this computer has internet through our system" yes "$net"
""")

# --- while waiting after the restart: what this computer sees on the cable, every ~15 s (real router only), so a run where
# nothing answers shows whether the cable link, this computer's address, ping or the SSH port was the missing part
r("REL='sed -n", """nl=-99; netlog(){ [ -z "$VM" ] || return 0; [ $(( $(el)-nl )) -ge 15 ] || return 0; nl=$(el)
	echo "$(date +%H:%M:%S) +$(el)s link=$(cat /sys/class/net/$dev/carrier 2>/dev/null) addr=$(ip -4 -o addr show dev $dev 2>/dev/null | awk '{printf "%s,", $4}') ping=$(ping -I $dev -c 1 -W 1 $R >/dev/null 2>&1 && echo yes || echo no) ssh=$(timeout 5 bash -c 'exec 3<>/dev/tcp/$0/22 && head -c 4 <&3' $R 2>/dev/null | grep -q SSH- && echo yes || echo no) neigh=$(ip neigh show $R dev $dev 2>/dev/null | awk '{print $NF}')" >> "$OUT/network-wait-PRIVATE.txt"; }
netsum(){ [ -z "$VM" ] && [ -s "$OUT/network-wait-PRIVATE.txt" ] || return 0; local f="$OUT/network-wait-PRIVATE.txt"
	say "this computer's side while waiting ($(wc -l < "$f") checks): cable link up $(grep -c ' link=1 ' "$f"), with a 192.168.1.x address $(grep -c ' addr=192\\.168\\.1\\.' "$f"), ping answered $(grep -c ' ping=yes ' "$f"), SSH port answered $(grep -c ' ssh=yes ' "$f"). Details: network-wait-PRIVATE.txt"; }
REL='sed -n""")
r('while [ "$(el)" -lt 420 ]; do\n', 'while [ "$(el)" -lt 420 ]; do\n\t[ -z "$lost" ] || netlog\n')
r('then say "NOT PROVEN our system never answered, so the reason for the restart is unknown"; bad=1\n', 'then say "NOT PROVEN our system never answered, so the reason for the restart is unknown"; bad=1; [ -n "$up" ] || netsum\n')
r('while [ -z "$back" ] && [ "$(el)" -lt $GIVEUP ]; do\n', 'while [ -z "$back" ] && [ "$(el)" -lt $GIVEUP ]; do\n\t[ -n "$seen" ] && [ $(( $(el)-seen )) -lt 25 ] || netlog\n')
r('else say "FAIL neither system answered within 7 minutes. Still watching for the original system"; bad=1; fi\n',
  'else say "FAIL neither system answered within 7 minutes. Still watching for the original system"; bad=1; netsum; fi\n')

for w in ("networksetup", "system_profiler", "route -n get", "date -r ", "shasum", " dig ", "$IF", "-W 1000", "DRYRUN:-}\" ]; then"):
    assert w not in s, w
open(D + "flash/linux/run-install-linux.sh", "w").write(s); os.chmod(D + "flash/linux/run-install-linux.sh", 0o755)
print("written:", len(s.splitlines()), "lines; 'this Mac' replaced:", n, "| 'Mac' left:", s.count("Mac"))
