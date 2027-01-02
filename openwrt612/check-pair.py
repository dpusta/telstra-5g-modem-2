"""Offline preflight for locally built Meteor2 boot and raw rootfs images."""
import argparse
import gzip
import hashlib
import io
import os
from pathlib import Path
import re
import runpy
import struct
import subprocess


def require(ok, message):
    if not ok:
        raise SystemExit(message)


def backports(rootfs, config):
    names = ['compat', 'cfg80211', 'mac80211']
    if 'CONFIG_CFG80211_HEADERS=y' in config:
        return names
    # Extra modules can switch telstra-wifi to the backports loader.
    folder = 'lib/modules/6.12.122'
    listing = subprocess.check_output(['unsquashfs', '-l', str(rootfs), folder], text=True)
    for name in names:
        require(not any(line.endswith('/' + folder + '/' + name + '.ko')
                        for line in listing.splitlines()), 'Unexpected backport: ' + name)
    return []


def check_band_tools(rootfs):
    for name in ('usr/sbin/telstra-bands', 'usr/libexec/telstra/telstra-bands'):
        entries = subprocess.check_output(['unsquashfs', '-ll', str(rootfs), name], text=True)
        require(any(line.startswith('-rwx') and line.endswith('/' + name)
                    for line in entries.splitlines()), f'Missing or non-executable {name}')


def checked(path, mib):
    require(path.stat().st_size == mib * 1024**2, f'Wrong size: {path}')
    with path.open('rb') as stream:
        digest = hashlib.sha256()
        for block in iter(lambda: stream.read(1024**2), b''):
            digest.update(block)
    expected = Path(str(path) + '.sha256').read_text().strip()
    require(digest.hexdigest() == expected, f'Checksum mismatch: {path}')


BOOT = runpy.run_path(str(Path(__file__).resolve().parents[1] / 'kernel/make-boot.py'))


ROOTS = {'a': '/dev/mmcblk0p28', 'b': '/dev/mmcblk0p41'}


def check_tree(boot, slot='a', lk_slot_root=False):
    """Check the DTB actually selected by LK, not strings in unused padding."""
    try:
        table = BOOT['parse'](boot)['dtb']
        _, entries = BOOT['dt_table_parse'](table)
        require(len(entries) == 1, 'Expected one device tree')
        nodes = BOOT['fdt_nodes'](entries[0][1])
        require(all(name in nodes for name in BOOT['LK_FDT_PATHS']), 'Missing LK device tree nodes')
        require(any(name == '/memory' or name.startswith('/memory@') for name in nodes),
                'Missing memory node')
        require(b'telstra,meteor2' in nodes['/']['compatible'].split(b'\0'), 'Wrong board')
        raw = nodes['/chosen']['bootargs']
        require(raw.endswith(b'\0') and b'\0' not in raw[:-1], 'Malformed bootargs')
        args = raw[:-1].decode('ascii').split()
    except (KeyError, ValueError, IndexError, struct.error) as error:
        raise SystemExit('Malformed boot device tree') from error
    root = ROOTS[slot]
    if lk_slot_root:
        # LK supplies bootslot and replaces the eMMC placeholder once.
        root = '/dev/mmcblk0p32'
        require(raw.count(b'mmcblk0p32') == 1 and
                not any(arg.partition('=')[0] == 'bootslot' for arg in args),
                'Expected one LK root placeholder and no preset bootslot')
    for name, value in (('root', root), ('rootfstype', 'squashfs'),
                        ('init', '/etc/preinit'), ('panic', '10')):
        require([arg for arg in args if arg.partition('=')[0] == name] == [name + '=' + value],
                f'Wrong or duplicate boot argument for slot {slot.upper()}: {name}')
    require('rootwait' in args and 'ro' in args and 'rw' not in args and '--' not in args
            and not any(arg.partition('=')[0] in ('rdinit', 'meteor2_ramlog') for arg in args),
            'Expected read-only boot without bring-up options')


def native_image(kernel, source):
    # Older --raw builds start with the kernel's own NOP, B sequence.
    if kernel[:4] == struct.pack('<I', 0xd503201f) and kernel[7] & 0xfc == 0x14:
        return kernel
    require(source.is_file(), 'Keep Image alongside kernel.notes for aligned builds')
    native = source.read_bytes()
    require(kernel == BOOT['aligned_image'](native), 'Incorrect alignment stub or embedded Image')
    return native


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--slot', choices=ROOTS, default='a', help='the slot the boot image is for (default: a)')
    parser.add_argument('--boot-only', action='store_true', help='only check the device tree of the boot image')
    parser.add_argument('boot', type=Path)
    for name in ('rootfs', 'notes'):
        parser.add_argument(name, type=Path, nargs='?')
    args = parser.parse_args()
    mode = os.environ.get('LK_SLOT_ROOT', '0')
    if mode not in ('0', '1'):
        parser.error('LK_SLOT_ROOT must be 0 or 1')
    if args.boot_only:
        check_tree(args.boot.read_bytes(), args.slot, mode == '1')
        return
    if not args.notes:
        parser.error('rootfs and notes are required')
    checked(args.boot, 32)
    checked(args.rootfs, 256)
    boot = args.boot.read_bytes()
    size, address, ramdisk = struct.unpack_from('<III', boot, 8)
    require(boot[:8] == b'ANDROID!' and address == 0x40080000 and not ramdisk
            and struct.unpack_from('<II', boot, 36) == (2048, 2)
            and 0 < size < len(boot) - 2048, 'Unexpected boot header')
    check_tree(boot, args.slot, mode == '1')
    with gzip.GzipFile(fileobj=io.BytesIO(boot[2048:2048 + size])) as stream:
        kernel = stream.read(40 * 1024**2 + 1)
    require(len(kernel) <= 40 * 1024**2 and kernel[56:60] == b'ARMd'
            and re.search(rb'Linux version 6\.12\.122[ -]', kernel), 'Unexpected kernel')
    kernel = native_image(kernel, args.notes.parent / 'Image')
    notes = args.notes.read_bytes()
    require(notes.startswith(struct.pack('<III', 4, 20, 3) + b'GNU\0')
            and len(notes) >= 36 and notes in kernel, 'Wrong kernel.notes for boot')

    def read(name):
        return subprocess.check_output(['unsquashfs', '-cat', str(args.rootfs), name])

    check_band_tools(args.rootfs)
    require(read('etc/telstra-kernel.sha256').strip() == hashlib.sha256(notes).hexdigest().encode(),
            'Rootfs was built for a different kernel')
    require(b'OpenWrt 25.12.7, Linux 6.12.122' in read('etc/telstra-build')
            and b'bootguard' in read('etc/preinit'), 'Unexpected system or missing bootguard')
    modules = ['mt76', 'mt76-connac-lib', 'mt7915e']
    config = (args.notes.parent / 'config').read_text().splitlines()
    modules.extend(backports(args.rootfs, config))
    if 'CONFIG_NFT_FLOW_OFFLOAD=m' in config:
        modules.append('nft_flow_offload')
        require(read('etc/modules.d/25-nft-offload').strip() == b'nft_flow_offload',
                'Missing flow offload autoload entry')
    else:
        require('CONFIG_NFT_FLOW_OFFLOAD=y' in config, 'Missing flow offload support')
    for module in modules:
        name = module + '.ko'
        expected = (args.notes.parent / 'modules' / name).read_bytes()
        require(expected.startswith(b'\x7fELF') and read('lib/modules/6.12.122/' + name) == expected,
                f'Kernel module mismatch: {name}')
    print('Checksums, board, kernel notes, rootfs and kernel modules match.')


if __name__ == '__main__':
    main()
