# Which modules depend on which (read from the router's own driver files), and does every needed symbol exist?
import subprocess, re, os, sys
os.chdir("/b/root/lib/modules/4.19.190")
want = ["conninfra", "mtk_warp", "hw_nat", "mt_wifi", "mtk_warp_proxy", "wifi_md_coex"]
def run(*a): return subprocess.run(a, capture_output=True)
def section(f, name):
    run("objcopy", "-O", "binary", "--only-section=" + name, "--set-section-flags", name + "=alloc", f, "/tmp/sec.bin")
    try: d = open("/tmp/sec.bin", "rb").read(); os.remove("/tmp/sec.bin"); return d
    except FileNotFoundError: return b""
exp = {}
for f in sorted(os.listdir(".")):
    if f.endswith(".ko"):
        for s in section(f, "__ksymtab_strings").split(b"\0"):
            if re.fullmatch(rb"[A-Za-z_]\w*", s): exp.setdefault(s.decode(), f[:-3])
K = {m[1] for m in re.finditer(r" __ksymtab_(\S+)", open("/b/ksyms.txt").read())}
print("kernel exports:", len(K), "| module exports:", len(exp))
if len(exp) < 100 or len(K) < 5000: sys.exit("STOPPED: export lists look incomplete, no conclusion")
files = {"filp_open", "kernel_read", "kernel_write", "vfs_read", "vfs_write", "request_firmware", "request_firmware_nowait", "call_usermodehelper", "kernel_read_file_from_path"}
for w in want:
    info = [x.decode("latin1") for x in section(w + ".ko", ".modinfo").split(b"\0")]
    u = {l.split()[-1] for l in run("nm", "-u", w + ".ko").stdout.decode().splitlines() if l.strip()}
    by, miss = {}, []
    for s in u:
        if s in K: continue
        if s in exp:
            if exp[s] != w: by.setdefault(exp[s], []).append(s)
        else: miss.append(s)
    print(f"-- {w}:", [i for i in info if i.startswith(("depends=", "vermagic="))])
    print("   uses other modules:", {k: len(v) for k, v in by.items()} or "none", "| missing everywhere:", miss[:8] or "none", "| symbols checked:", len(u))
    print("   file access functions:", sorted(u & files) or "none")
