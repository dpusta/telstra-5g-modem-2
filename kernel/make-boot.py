#!/usr/bin/env python3
"""Make a signed boot image for this router's boot_a/boot_b.

usage: make-boot.py <router boot.img> <Fibocom boot-verified.img> <SDK hsm_test_keys dir> <out.img>
       make-boot.py (--raw | --raw-aligned) <router boot.img> <arm64 Image> <dtb> <SDK hsm_test_keys dir> <out.img>
       make-boot.py --slot-b <6.12 boot image made for slot A> <SDK hsm_test_keys dir> <out.img>

Default mode: Fibocom's own kernel (no licence lock, no start check) + this router's own device tree.
--raw mode (for a self-built kernel, e.g. kernel-port/out/): the given uncompressed arm64 Image, gzip-compressed (LK
decompresses it), and the given flattened device tree wrapped in the same Android dt_table container as the router's
own. Checked against what LK does with it (from LK's own log): it decompresses the kernel into a fixed 40 MiB window at
the header's kernel_addr (0x40080000), which ends where its pstore reservation starts, so image_size must fit; it needs
/chosen, a /memory node and /reserved-memory in the tree. 6.x kernels have text_offset 0 and would like 2 MiB alignment,
so --raw-aligned adds a short branch and padding inside the gzip stream while retaining the stock load address.

* header, command line, load addresses and device tree: from the router's own boot image; only the kernel size and the
  mkbootimg id (SHA-1) change
* kernel: Fibocom's build, byte for byte
* cert1 (key chain, root -> image key): the router's own, unchanged
* cert2 (content certificate): the router's own, with the image hash and header hash replaced and signed again with
  the MediaTek SDK image key (RSASSA-PSS, SHA-256, MGF1-SHA-256, salt 32), exactly as the SDK's sign.py does
--slot-b mode: the same image for boot_b. The 6.12 device tree names its system partition (root=/dev/mmcblk0p28, slot A),
and LK only changes that by itself for the stock kernel's placeholder (mmcblk0p32). So the root argument becomes
/dev/mmcblk0p41 (rootfs_b); the kernel and everything else in the tree stay byte for byte the same.

Self-tests first: the image builder must rebuild both input images byte for byte, and the checker must accept both input
images. The output is checked with the same checker and written as a full 32 MiB partition image. Nothing is flashed.
Needs: python3, openssl.
"""
import gzip, hashlib, os, struct, subprocess, sys, tempfile

PART = 32 * 1024 * 1024
CERT_MAGIC = bytes.fromhex("88168858")
DT_TABLE_MAGIC = 0xD7B7AB1E
FDT_MAGIC = 0xD00DFEED
LK_KERNEL_ADDR = 0x40080000      # header kernel_addr, and LK's "mb_kernel" allocation start
LK_KERNEL_WINDOW = 0x2800000     # LK's "mb_kernel" allocation size; 0x40080000 + this = its pstore region (0x42880000)
LK_FDT_PATHS = ("/chosen", "/reserved-memory", "/reserved-memory/gps-reserve-memory",
                "/reserved-memory/wocpu0_emi@50000000", "/reserved-memory/wocpu1_emi@50040000",
                "/reserved-memory/wocpu_data@50100000")


def die(msg):
    sys.exit("STOPPED: " + msg)


def pad(x, a):
    return (x + a - 1) // a * a


def parse(d):
    ks, ka, rs, ra, ss, sa, ta, pg, hv, osv = struct.unpack_from("<10I", d, 8)
    rdtbo_size, rdtbo_off, hsize = struct.unpack_from("<IQI", d, 1632)
    dtb_size, dtb_addr = struct.unpack_from("<IQ", d, 1648)
    if d[:8] != b"ANDROID!" or hv != 2 or pg != 2048 or rs or ss or rdtbo_size:
        die("not the expected Android v2 boot image (kernel + dtb only)")
    kernel = d[pg:pg + ks]
    o = pg + pad(ks, pg)
    dtb = d[o:o + dtb_size]
    end = pad(o + pad(dtb_size, pg), 16)
    return dict(pg=pg, kernel=kernel, dtb=dtb, end=end, header=d[:pg])


def mkid(kernel, dtb):
    h = hashlib.sha1()
    for blob, size in ((kernel, len(kernel)), (b"", 0), (b"", 0), (b"", 0), (dtb, len(dtb))):
        h.update(blob)
        h.update(struct.pack("<I", size))
    return h.digest()


def build(header, kernel, dtb):
    """the boot image body (header page, kernel, dtb), as mkbootimg v2 lays it out"""
    pg = 2048
    h = bytearray(header)
    struct.pack_into("<I", h, 8, len(kernel))
    struct.pack_into("<I", h, 1648, len(dtb))
    h[576:608] = mkid(kernel, dtb) + b"\0" * 12
    body = bytes(h) + kernel + b"\0" * (pad(len(kernel), pg) - len(kernel)) + dtb + b"\0" * (pad(len(dtb), pg) - len(dtb))
    return body + b"\0" * (pad(len(body), 16) - len(body))


def tlv(d, o):
    t, l, h = d[o], d[o + 1], 2
    if l & 0x80:
        n = l & 0x7F
        l, h = int.from_bytes(d[o + 2:o + 2 + n], "big"), 2 + n
    return t, h, l


def certs(d, end):
    """the mkimage-wrapped certificates after the image: {name: (offset, header bytes, der bytes)}"""
    out, o = {}, end
    while d[o:o + 4] == CERT_MAGIC:
        size, = struct.unpack_from("<I", d, o + 4)
        name = d[o + 8:o + 40].rstrip(b"\0").decode()
        hsz, = struct.unpack_from("<I", d, o + 52)
        out[name] = (o, d[o:o + hsz], d[o + hsz:o + hsz + size])
        o = pad(o + hsz + size, 16)
    return out


def split_cert(der):
    _, h, l = tlv(der, 0)
    o = h
    _, h1, l1 = tlv(der, o)
    tbs = der[o:o + h1 + l1]
    o += h1 + l1
    _, h2, l2 = tlv(der, o)
    alg = der[o:o + h2 + l2]
    o += h2 + l2
    _, h3, l3 = tlv(der, o)
    return tbs, alg, der[o + h3 + 1:o + h3 + l3]


def openssl(args, data=None):
    return subprocess.run(["openssl"] + args, input=data, capture_output=True)


PSS = ["-sigopt", "rsa_padding_mode:pss", "-sigopt", "rsa_pss_saltlen:32", "-sigopt", "rsa_mgf1_md:sha256"]


def verify_sig(pub, tbs, sig):
    with tempfile.TemporaryDirectory() as t:
        open(t + "/tbs", "wb").write(tbs)
        open(t + "/sig", "wb").write(sig)
        r = openssl(["dgst", "-sha256", "-verify", pub] + PSS + ["-signature", t + "/sig", t + "/tbs"])
    return r.returncode == 0 and b"Verified OK" in r.stdout


def check(d, keys, label):
    """everything a verifier can check offline; returns the parsed image"""
    p = parse(d)
    c = certs(d, p["end"])
    if set(c) != {"cert1", "cert2"}:
        die(f"{label}: certificates found: {sorted(c)}")
    tbs1, _, sig1 = split_cert(c["cert1"][2])
    tbs2, _, sig2 = split_cert(c["cert2"][2])
    ok = {
        "mkbootimg id": d[576:596] == mkid(p["kernel"], p["dtb"]),
        "cert1 signed by root key": verify_sig(keys + "/root_pubk.pem", tbs1, sig1),
        "cert2 signed by image key": verify_sig(keys + "/img_pubk.pem", tbs2, sig2),
        "cert2 image hash": hashlib.sha256(d[p["pg"]:p["end"]]).digest() in tbs2,
        "cert2 header hash": hashlib.sha256(d[:p["pg"]]).digest() in tbs2,
        "nothing after cert2": not any(d[pad(c["cert2"][0] + len(c["cert2"][1]) + len(c["cert2"][2]), 16):]),
    }
    bad = [k for k, v in ok.items() if not v]
    print(f"  {label}: " + ("all checks pass (" + ", ".join(ok) + ")" if not bad else "FAILED: " + ", ".join(bad)))
    if bad:
        die(label + " did not pass the checks")
    return p, c


def dt_table_parse(blob):
    """Android dt_table (big-endian): header, entries, then the trees. Returns (header fields, [(entry fields, fdt)])"""
    if len(blob) < 32:
        die("device tree area too small")
    hdr = struct.unpack_from(">8I", blob, 0)
    magic, total, hsize, esize, count, eoff, page, ver = hdr
    if magic != DT_TABLE_MAGIC or total != len(blob) or hsize != 32 or esize != 32 or not count:
        die(f"not the expected dt_table container (magic {magic:#x}, total {total}, entries {count})")
    out = []
    for i in range(count):
        e = struct.unpack_from(">8I", blob, eoff + i * esize)
        out.append((e, blob[e[1]:e[1] + e[0]]))
    return hdr, out


def dt_table_build(template_hdr, template_entry, fdt):
    """one-entry dt_table laid out like the router's: header, entry, tree right after (no padding)"""
    _, _, _, _, _, _, page, ver = template_hdr
    off = 64
    e = (len(fdt), off) + tuple(template_entry[2:])
    return struct.pack(">8I", DT_TABLE_MAGIC, off + len(fdt), 32, 32, 1, 32, page, ver) + struct.pack(">8I", *e) + fdt


def fdt_nodes(fdt):
    """{path: {property: value}} from a flattened device tree"""
    magic, total, ostruct, ostr = struct.unpack_from(">4I", fdt, 0)
    if magic != FDT_MAGIC or total != len(fdt):
        die("not a valid flattened device tree")
    o, path, nodes = ostruct, [], {}
    while True:
        tok, = struct.unpack_from(">I", fdt, o)
        o += 4
        if tok == 1:
            end = fdt.index(b"\0", o)
            name = fdt[o:end].decode()
            o = pad(end + 1, 4)
            path.append(name)
            nodes["/" + "/".join(path[1:])] = {}
        elif tok == 2:
            path.pop()
        elif tok == 3:
            ln, noff = struct.unpack_from(">II", fdt, o)
            o += 8
            pname = fdt[ostr + noff:fdt.index(b"\0", ostr + noff)].decode()
            nodes["/" + "/".join(path[1:])][pname] = fdt[o:o + ln]
            o = pad(o + ln, 4)
        elif tok == 4:
            continue
        elif tok == 9:
            return nodes
        else:
            die(f"bad token {tok} in the device tree")


# LK jumps to the first instruction at 0x40080000. Leave that address
# alone and branch over zero padding to the unchanged, aligned Image.
ALIGN_PAD = (-LK_KERNEL_ADDR) % 0x200000


def aligned_image(image):
    if len(image) < 64 or image[56:60] != b"ARMd":
        die("expected an arm64 Image")
    offset, size, flags = struct.unpack_from("<QQQ", image, 8)
    if offset or not 64 <= len(image) <= size <= LK_KERNEL_WINDOW - ALIGN_PAD:
        die("alignment requires a zero-offset Image fitting the remaining LK window")
    if image[:4] != b"\x1f\x20\x03\xd5" or image[7] & 0xfc != 0x14:
        die("expected the native arm64 NOP and B entry sequence")
    # PC-relative B preserves x0 (FDT), x1-x3 and the CPU state.
    branch = 0x14000000 | (ALIGN_PAD // 4)
    header = struct.pack("<IIQQQ24x4sI", branch, 0xd503201f, 0x80000,
                         size + ALIGN_PAD, flags, b"ARMd", 0)
    return header.ljust(ALIGN_PAD, b"\0") + image


def raw_kernel(image):
    """checks the arm64 Image header against LK's window; returns (gzip bytes, text_offset, image_size)"""
    if len(image) < 64 or image[56:60] != b"ARMd":
        die("not an arm64 Image (no ARMd magic at offset 56)")
    text_off, size, flags = struct.unpack_from("<QQQ", image, 8)
    if size > LK_KERNEL_WINDOW:
        die(f"image_size {size:#x} does not fit LK's {LK_KERNEL_WINDOW:#x} kernel window (it would overrun LK's pstore "
            "and ATF reservations)")
    if text_off % 0x200000 and text_off != 0x80000:
        die(f"unexpected text_offset {text_off:#x}")
    # STOCK_TEXT_OFFSET=1: declare text_offset 0x80000 in the header, as the stock 4.19 Image does, so a loader that
    # computes its jump as "2 MiB base + text_offset" (base 0x40000000 for kernel_addr 0x40080000) still enters the
    # kernel where it was put. Only the header field changes; a 6.x kernel never reads it (RELOCATABLE takes the real
    # placement from where it runs).
    if os.environ.get("STOCK_TEXT_OFFSET") == "1" and text_off == 0:
        image = image[:8] + struct.pack("<Q", 0x80000) + image[16:]
        text_off = 0x80000
    gz = bytearray(gzip.compress(image, 9, mtime=0))
    gz[9] = 3   # OS = Unix, as in the stock kernel's gzip header (Python writes 255); not covered by the CRC
    gz = bytes(gz)
    if gzip.decompress(gz) != image:
        die("gzip round trip failed")
    return gz, text_off, size


def finish(R, rp, rc, keys, body, out_fn, allowed_hdr, what):
    """cert1 unchanged, cert2 re-signed over the new body, 32 MiB partition image, checked and written"""
    # cert1: unchanged block from the router image
    o1, h1, der1 = rc["cert1"]
    blob = body + h1 + der1
    blob += b"\0" * (pad(len(blob), 16) - len(blob))
    # cert2: the router's tbs with both hashes replaced, signed again
    o2, h2, der2 = rc["cert2"]
    tbs, alg, _ = split_cert(der2)
    old_img, old_hdr = hashlib.sha256(R[2048:rp["end"]]).digest(), hashlib.sha256(R[:2048]).digest()
    new_img, new_hdr = hashlib.sha256(body[2048:]).digest(), hashlib.sha256(body[:2048]).digest()
    if tbs.count(old_img) != 1 or tbs.count(old_hdr) != 1:
        die("hash fields not found exactly once in cert2")
    tbs_new = tbs.replace(old_img, new_img).replace(old_hdr, new_hdr)
    with tempfile.TemporaryDirectory() as t:
        open(t + "/tbs", "wb").write(tbs_new)
        r = openssl(["dgst", "-sha256", "-sign", keys + "/img_prvk.pem"] + PSS + ["-out", t + "/sig", t + "/tbs"])
        if r.returncode:
            die("signing failed: " + r.stderr.decode())
        sig = open(t + "/sig", "rb").read()
    if len(sig) != 256:
        die("unexpected signature length")
    der_new = der2.replace(tbs, tbs_new)
    der_new = der_new[:len(der_new) - 256] + sig
    if len(der_new) != len(der2) or der_new[:len(der_new) - 256].replace(tbs_new, tbs) != der2[:len(der2) - 256]:
        die("cert2 layout changed")
    blob += h2 + der_new
    img = blob + b"\0" * (PART - len(blob))

    print("output:")
    op, oc = check(img, keys, "new boot image")
    diff_hdr = [i for i in range(2048) if img[i] != R[i]]
    if not all(any(a <= i < b for a, b in allowed_hdr) for i in diff_hdr):
        die(f"header differs outside the expected fields: {diff_hdr[:10]}")
    if oc["cert1"][2] != rc["cert1"][2]:
        die("cert1 changed")
    print("  " + what(op))
    with open(out_fn, "wb") as f:
        f.write(img)
    os.chmod(out_fn, 0o600)
    print(f"written {out_fn} ({len(img)} bytes) sha256 {hashlib.sha256(img).hexdigest()}")
    return op


def main_fibocom(router_fn, fib_fn, keys, out_fn):
    R = open(router_fn, "rb").read()
    F = open(fib_fn, "rb").read()
    print("self-tests:")
    rp, rc = check(R, keys, "router boot image")
    fp, fc = check(F, keys, "Fibocom boot image")
    for label, x, p in (("router", R, rp), ("Fibocom", F, fp)):
        if build(p["header"], p["kernel"], p["dtb"]) != x[:p["end"]]:
            die(f"the builder does not reproduce the {label} image")
    print("  the builder reproduces both images byte for byte")
    if rc["cert1"][2] != fc["cert1"][2]:
        die("router and Fibocom cert1 differ")
    print("  router and Fibocom use the same cert1")
    body = build(rp["header"], fp["kernel"], rp["dtb"])

    def what(op):
        if op["kernel"] != fp["kernel"] or op["dtb"] != rp["dtb"]:
            die("output parts are not the expected ones")
        return (f"header = router's except kernel size and id; kernel = Fibocom's ({len(fp['kernel'])} bytes, "
                f"sha256 {hashlib.sha256(fp['kernel']).hexdigest()[:16]}); device tree = router's; cert1 = router's")
    finish(R, rp, rc, keys, body, out_fn, ((8, 12), (576, 608)), what)


def main_raw(router_fn, image_fn, dtb_fn, keys, out_fn, aligned=False):
    R = open(router_fn, "rb").read()
    image = open(image_fn, "rb").read()
    fdt = open(dtb_fn, "rb").read()
    print("self-tests:")
    rp, rc = check(R, keys, "router boot image")
    if build(rp["header"], rp["kernel"], rp["dtb"]) != R[:rp["end"]]:
        die("the builder does not reproduce the router image")
    print("  the builder reproduces the router image byte for byte")
    thdr, entries = dt_table_parse(rp["dtb"])
    if len(entries) != 1 or dt_table_build(thdr, entries[0][0], entries[0][1]) != rp["dtb"]:
        die("the dt_table builder does not reproduce the router's device tree container")
    rnodes = fdt_nodes(entries[0][1])
    print(f"  the dt_table builder reproduces the router's container byte for byte; its tree has {len(rnodes)} nodes")
    ka, = struct.unpack_from("<I", rp["header"], 12)
    if ka != LK_KERNEL_ADDR:
        die(f"router header kernel_addr is {ka:#x}, not {LK_KERNEL_ADDR:#x}: LK's window would be elsewhere")

    print("inputs:")
    if aligned:
        image = aligned_image(image)
    gz, text_off, size = raw_kernel(image)
    print(f"  Image: {len(image)} bytes, text_offset {text_off:#x}, image_size {size:#x} ({size / 2**20:.1f} MiB) of "
          f"LK's {LK_KERNEL_WINDOW / 2**20:.0f} MiB window at {LK_KERNEL_ADDR:#x}; gzip {len(gz)} bytes")
    nodes = fdt_nodes(fdt)
    missing = [p for p in LK_FDT_PATHS if p not in nodes]
    if not any(p == "/memory" or p.startswith("/memory@") for p in nodes):
        missing.append("/memory")
    if missing:
        die("device tree lacks nodes LK needs: " + ", ".join(missing))
    args = nodes["/chosen"].get("bootargs", b"").rstrip(b"\0").decode()
    print(f"  device tree: {len(fdt)} bytes, {len(nodes)} nodes, LK's nodes present; bootargs: {args}")
    dtb = dt_table_build(thdr, entries[0][0], fdt)
    body = build(rp["header"], gz, dtb)
    if len(body) + 2 * 4096 > PART:
        die("does not fit the 32 MiB boot partition")

    def what(op):
        if op["kernel"] != gz or op["dtb"] != dtb:
            die("output parts are not the expected ones")
        return (f"header = router's except kernel size, dtb size and id; kernel = the given Image, gzip "
                f"(Image sha256 {hashlib.sha256(image).hexdigest()[:16]}); device tree = the given one in the router's "
                f"dt_table container (dtb sha256 {hashlib.sha256(fdt).hexdigest()[:16]}); cert1 = router's")
    finish(R, rp, rc, keys, body, out_fn, ((8, 12), (576, 608), (1648, 1652)), what)


def slot_b_tree(fdt):
    """the tree with root=/dev/mmcblk0p41 instead of p28: same length, nothing else changes"""
    old, new = b"root=/dev/mmcblk0p28", b"root=/dev/mmcblk0p41"
    nodes = fdt_nodes(fdt)
    args = nodes.get("/chosen", {}).get("bootargs", b"")
    roots = [x for x in args.rstrip(b"\0").split() if x.startswith(b"root=")]
    if roots != [old] or args.count(old) != 1 or fdt.count(args) != 1:
        die("expected exactly one root=/dev/mmcblk0p28 (a 6.12 boot image for slot A)")
    out = fdt.replace(args, args.replace(old, new))
    nodes["/chosen"]["bootargs"] = args.replace(old, new)
    if len(out) != len(fdt) or fdt_nodes(out) != nodes:
        die("the device tree changed in other places")
    return out


def main_slot_b(src_fn, keys, out_fn):
    R = open(src_fn, "rb").read()
    print("self-tests:")
    rp, rc = check(R, keys, "slot A boot image")
    if build(rp["header"], rp["kernel"], rp["dtb"]) != R[:rp["end"]]:
        die("the builder does not reproduce the slot A image")
    thdr, entries = dt_table_parse(rp["dtb"])
    if len(entries) != 1 or dt_table_build(thdr, entries[0][0], entries[0][1]) != rp["dtb"]:
        die("the dt_table builder does not reproduce the image's device tree container")
    print("  the builder reproduces the slot A image byte for byte")
    dtb = dt_table_build(thdr, entries[0][0], slot_b_tree(entries[0][1]))

    def what(op):
        if op["kernel"] != rp["kernel"] or op["dtb"] != dtb:
            die("output parts are not the expected ones")
        return "for slot B: root=/dev/mmcblk0p41; kernel and the rest of the device tree = the slot A image's"
    finish(R, rp, rc, keys, build(rp["header"], rp["kernel"], dtb), out_fn, ((576, 608),), what)


def main():
    a = sys.argv[1:]
    if len(a) == 6 and a[0] in ("--raw", "--raw-aligned"):
        main_raw(*a[1:], aligned=a[0] == "--raw-aligned")
    elif len(a) == 4 and a[0] == "--slot-b":
        main_slot_b(*a[1:])
    elif len(a) == 4:
        main_fibocom(*a)
    else:
        die(__doc__)


if __name__ == "__main__":
    main()
