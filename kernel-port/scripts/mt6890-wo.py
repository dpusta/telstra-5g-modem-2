#!/usr/bin/env python3
"""Copy the two known MT6890 WO images from a local, uncompressed WARP module."""
import argparse
import hashlib
from pathlib import Path
import tempfile

SIZE = 745168
IMAGES = (
    (0xfc745a72, '59af1d1062945e1551bb81dd677c355becf435702e00fbe604b3ae812fa67866'),
    (0x7429a7d5, 'ad41e597e1cba44f829b16954c87a2d3c7d9debfbd438b408d9b7f4e54c88a1b'),
)


def extract(data):
    pair = []
    for index, (crc, digest) in enumerate(IMAGES):
        end = data.find(crc.to_bytes(4, 'little')) + 4
        if end < SIZE or data.find(crc.to_bytes(4, 'little'), end) >= 0:
            raise ValueError(f'WO{index} missing or ambiguous')
        blob = data[end - SIZE:end]
        if hashlib.sha256(blob).hexdigest() != digest:
            raise ValueError(f'WO{index} firmware mismatch')
        pair.append(blob)
    return pair


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('module', type=Path)
    parser.add_argument('destination', type=Path, help='new directory for both images')
    args = parser.parse_args()
    pair = extract(args.module.read_bytes())
    if args.destination.exists():
        parser.error('destination already exists')
    with tempfile.TemporaryDirectory(dir=args.destination.parent) as tmp:
        folder = Path(tmp) / 'pair'
        folder.mkdir()
        for i, blob in enumerate(pair):
            (folder / f'mt6890_wo{i}.bin').write_bytes(blob)
        folder.rename(args.destination)


if __name__ == '__main__':
    main()
