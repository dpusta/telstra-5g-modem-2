#!/usr/bin/env python3
"""Make a signed boot image: Fibocom's own kernel (no licence lock, no start check) + this router's own device tree.

usage: make-boot.py <router boot.img> <Fibocom boot-verified.img> <SDK hsm_test_keys dir> <out.img>

* header, command line, load addresses and device tree: from the router's own boot image; only the kernel size and the
  mkbootimg id (SHA-1) change
* kernel: Fibocom's build, byte for byte
* cert1 (key chain, root -> image key): the router's own, unchanged
* cert2 (content certificate): the router's own, with the image hash and header hash replaced and signed again with
  the MediaTek SDK image key (RSASSA-PSS, SHA-256, MGF1-SHA-256, salt 32), exactly as the SDK's sign.py does
Self-tests first: the image builder must rebuild both input images byte for byte, and the checker must accept both input
images. The output is checked with the same checker and written as a full 32 MiB partition image. Nothing is flashed.
Needs: python3, openssl.
"""
import hashlib, os, struct, subprocess, sys, tempfile

PART = 32 * 1024 * 1024
CERT_MAGIC = bytes.fromhex("88168858")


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


def main():
    if len(sys.argv) != 5:
        die(__doc__)
    router_fn, fib_fn, keys, out_fn = sys.argv[1:]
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
    if not all(8 <= i < 12 or 576 <= i < 608 for i in diff_hdr):
        die(f"header differs outside kernel size and id: {diff_hdr[:10]}")
    if op["kernel"] != fp["kernel"] or op["dtb"] != rp["dtb"] or oc["cert1"][2] != rc["cert1"][2]:
        die("output parts are not the expected ones")
    print(f"  header = router's except kernel size and id; kernel = Fibocom's ({len(fp['kernel'])} bytes, "
          f"sha256 {hashlib.sha256(fp['kernel']).hexdigest()[:16]}); device tree = router's; cert1 = router's")
    with open(out_fn, "wb") as f:
        f.write(img)
    os.chmod(out_fn, 0o600)
    print(f"written {out_fn} ({len(img)} bytes) sha256 {hashlib.sha256(img).hexdigest()}")


main()
