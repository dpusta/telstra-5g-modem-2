# Lists the original vendor programs for the 5G test and every library they need that our system lacks. Prints "sha256 path".
import subprocess, os, sys, hashlib, re
R, NEW = "/b/root", "/b/fin"
PROGS = ["usr/bin/nvram_daemon", "usr/bin/ccci_fsd", "usr/bin/ccci_mdinit", "usr/bin/mtk_netagent", "usr/bin/mipc_wan_cli"]
def needed(p): return re.findall(r"NEEDED.*\[(.*)\]", subprocess.run(["readelf", "-d", p], capture_output=True, text=True).stdout)
def find(root, n):
    for d in ("lib", "usr/lib"):
        if os.path.exists(f"{root}/{d}/{n}"): return f"{d}/{n}"
out, todo, same = {}, list(PROGS), set()
while todo:
    p = todo.pop()
    if p in out: continue
    out[p] = hashlib.sha256(open(os.path.join(R, p), "rb").read()).hexdigest()
    for n in needed(f"{R}/{p}"):
        if n in ("libc.so", "libgcc_s.so.1"): continue
        q = find(R, n)
        if not q: sys.exit(f"MISSING in the old system: {n} (needed by {p})")
        if find(NEW, n): same.add(n)
        todo.append(q)
for p in sorted(out): print(out[p], p)
print("# total bytes:", sum(os.path.getsize(os.path.join(R, p)) for p in out), file=sys.stderr)
print("# same file name also exists in our system (our own programs might pick up the old one):", sorted(same) or "none", file=sys.stderr)
