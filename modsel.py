# Works out the smallest set of the router's own drivers for the full build, with everything they need, in load order.
import subprocess, re, os, sys
os.chdir("/b/root/lib/modules/4.19.190")
def section(f, n):
    subprocess.run(["objcopy", "-O", "binary", "--only-section=" + n, "--set-section-flags", n + "=alloc", f, "/tmp/sec.bin"], capture_output=True)
    try: d = open("/tmp/sec.bin", "rb").read(); os.remove("/tmp/sec.bin"); return d
    except FileNotFoundError: return b""
have = {f[:-3] for f in os.listdir(".") if f.endswith(".ko")}
canon = {h.replace("-", "_"): h for h in have}
exp, und = {}, {}
for m in have:
    for s in section(m + ".ko", "__ksymtab_strings").split(b"\0"):
        if re.fullmatch(rb"[A-Za-z_]\w*", s): exp.setdefault(s.decode(), m)
K = {x[1] for x in re.finditer(r" __ksymtab_(\S+)", open("/b/ksyms.txt").read())}
if len(exp) < 500 or len(K) < 5000: sys.exit("STOPPED: export lists look incomplete")
def deps(m):
    d = {canon[x] for i in section(m + ".ko", ".modinfo").split(b"\0") if i.startswith(b"depends=") for x in i[8:].decode().replace("-", "_").split(",") if x in canon}
    for l in subprocess.run(["nm", "-u", m + ".ko"], capture_output=True, text=True).stdout.splitlines():
        s = l.split()[-1] if l.split() else ""
        if s and s not in K:
            if s in exp:
                if exp[s] != m: d.add(exp[s])
            else: print("MISSING SYMBOL", s, "needed by", m)
    return d
want = """conninfra wifi_md_coex mtk_warp mt_wifi mtk_warp_proxy
x_tables ip_tables iptable_filter iptable_nat iptable_mangle iptable_raw ip6_tables ip6table_filter ip6table_mangle ip6table_nat nf_conntrack nf_nat nf_nat_ipv4 nf_nat_ipv6
ipt_REJECT ip6t_REJECT ipt_MASQUERADE ip6t_MASQUERADE xt_conntrack xt_state xt_tcpudp xt_multiport xt_limit xt_comment xt_mark xt_mac xt_time xt_nat xt_REDIRECT xt_TCPMSS xt_LOG xt_CT nf_log_ipv4 nf_log_ipv6 nf_reject_ipv4 nf_reject_ipv6""".split()
want = [canon.get(w.replace("-", "_"), w) for w in want]
miss = [w for w in want if w not in have]
if miss: print("NOT FOUND as separate drivers:", miss)
order, seen = [], set()
def add(m, st=()):
    if m in st: sys.exit("dependency loop: " + m)
    if m in seen: return
    for x in sorted(deps(m)): add(x, st + (m,))
    seen.add(m); order.append(m)
for w in want:
    if w in have: add(w)
print("load order (%d drivers):" % len(order), " ".join(order))
print("total size: %.1f MiB" % (sum(os.path.getsize(m + ".ko") for m in order) / 1048576))
print("added because something needs them:", [m for m in order if m not in want] or "none")
open("/b/modules.order", "w").write("\n".join(order) + "\n")
