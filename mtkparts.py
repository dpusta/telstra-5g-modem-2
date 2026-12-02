# Offline: list the parts inside a MediaTek image (header magic 0x58881688) and save each one. usage: mtkparts.py <image> <out prefix>
import sys, struct, re
d = open(sys.argv[1], "rb").read(); pre = sys.argv[2]; o = 0; n = 0
while o + 512 <= len(d) and struct.unpack_from("<I", d, o)[0] == 0x58881688:
    size = struct.unpack_from("<I", d, o + 4)[0]; name = d[o+8:o+40].split(b"\0")[0].decode("latin1")
    addr, mode, ext, hs, hv, it, end, align = struct.unpack_from("<IIIIIIII", d, o + 40)
    hi = struct.unpack_from("<I", d, o + 76)[0] if ext == 0x58891689 else 0
    if hs < 512 or hs > 4096: hs = 512
    body = d[o+hs:o+hs+size]; safe = re.sub(r"[^A-Za-z0-9_]", "_", name)
    open(f"{pre}.{n}.{safe}", "wb").write(body)
    print(f"part {n}: name={name!r} at {o:#x} header={hs} size={size:#x} load={addr:#x} type={it:#x} first={body[:16].hex()}")
    a = align if 0 < align <= 65536 else 16
    o = (o + hs + size + a - 1) // a * a; n += 1
    if n > 30: break
print("parts:", n, "| next bytes:", d[o:o+8].hex(), "at", hex(o), "of", hex(len(d)))
