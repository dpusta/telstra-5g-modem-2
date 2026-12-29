#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0
"""Take the GNSS chip code out of the router's own libmnl_gnss.so.0.

usage: extract-chip-code.py libmnl_gnss.so.0 <output directory>

The code belongs to MediaTek. Use the file from your own router and do not share the result."""
import hashlib
import pathlib
import sys

PARTS = (('gnss-l1.bin', 0x2ee1e8, 71140, 'fe8fabad678635b3d746ce3b78932c2150f44c32ab4fd6bd0fb66b9958bb8a72'),
         ('gnss-l5.bin', 0x435240, 36120, 'ab5cd086c3006b9d1e795b50189b17bbc44e239b7c166d49f9f28dd2636ed928'))


def main(lib, out):
    data = pathlib.Path(lib).read_bytes()
    out = pathlib.Path(out)
    parts = []
    for name, offset, size, digest in PARTS:
        part = data[offset:offset + size]
        if hashlib.sha256(part).hexdigest() != digest:
            sys.exit('%s: this is not the library version the program knows (firmware of the Telstra 5G Modem 2)' % lib)
        parts.append((name, part))
    out.mkdir(parents=True, exist_ok=True)
    for name, part in parts:
        (out / name).write_bytes(part)
        print(out / name, len(part))


if __name__ == '__main__':
    if len(sys.argv) != 3:
        sys.exit(__doc__)
    main(*sys.argv[1:])
