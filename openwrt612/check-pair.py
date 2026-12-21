"""Offline preflight for locally built Meteor2 boot and raw rootfs images."""
import argparse
import gzip
import hashlib
import io
from pathlib import Path
import re
import struct
import subprocess


def require(ok, message):
    if not ok:
        raise SystemExit(message)


def checked(path, mib):
    require(path.stat().st_size == mib * 1024**2, f'Wrong size: {path}')
    with path.open('rb') as stream:
        digest = hashlib.sha256()
        for block in iter(lambda: stream.read(1024**2), b''):
            digest.update(block)
    expected = Path(str(path) + '.sha256').read_text().strip()
    require(digest.hexdigest() == expected, f'Checksum mismatch: {path}')


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    for name in ('boot', 'rootfs', 'notes'):
        parser.add_argument(name, type=Path)
    args = parser.parse_args()
    checked(args.boot, 32)
    checked(args.rootfs, 256)
    boot = args.boot.read_bytes()
    size, address, ramdisk = struct.unpack_from('<III', boot, 8)
    require(boot[:8] == b'ANDROID!' and address == 0x40080000 and not ramdisk
            and struct.unpack_from('<II', boot, 36) == (2048, 2)
            and 0 < size < len(boot) - 2048, 'Unexpected boot header')
    require(b'telstra,meteor2' in boot[2048 + size:], 'Missing Meteor2 DTB')
    with gzip.GzipFile(fileobj=io.BytesIO(boot[2048:2048 + size])) as stream:
        kernel = stream.read(40 * 1024**2 + 1)
    require(len(kernel) <= 40 * 1024**2 and kernel[56:60] == b'ARMd'
            and re.search(rb'Linux version 6\.12\.122[ -]', kernel), 'Unexpected kernel')
    notes = args.notes.read_bytes()
    require(notes.startswith(struct.pack('<III', 4, 20, 3) + b'GNU\0')
            and len(notes) >= 36 and notes in kernel, 'Wrong kernel.notes for boot')

    def read(name):
        return subprocess.check_output(['unsquashfs', '-cat', str(args.rootfs), name])

    require(read('etc/telstra-kernel.sha256').strip() == hashlib.sha256(notes).hexdigest().encode(),
            'Rootfs was built for a different kernel')
    require(b'OpenWrt 25.12.7, Linux 6.12.122' in read('etc/telstra-build')
            and b'bootguard' in read('etc/preinit'), 'Unexpected system or missing bootguard')
    for module in ('mt76', 'mt76-connac-lib', 'mt7915e'):
        name = module + '.ko'
        expected = (args.notes.parent / 'modules' / name).read_bytes()
        require(expected.startswith(b'\x7fELF') and read('lib/modules/6.12.122/' + name) == expected,
                f'Wi-Fi module mismatch: {name}')
    print('Checksums, board, kernel notes, rootfs and Wi-Fi modules match.')


if __name__ == '__main__':
    main()
