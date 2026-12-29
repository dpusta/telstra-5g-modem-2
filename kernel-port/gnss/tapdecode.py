#!/usr/bin/env python3
"""Decode /dev/gpstap recordings (kernel-port/gnss/tap.patch).

Each record is struct { le64 ts_ns; le32 seq; u8 link; u8 dir; le16 len; } and
len bytes of payload. dir: 0 = chip to host, 1 = host to chip, 2 = ioctl
(le32 cmd, le32 arg). seq counts per link, so a gap means lost records.

Recordings contain the router's position and vendor code: do not publish them.
"""
import argparse
import collections
import struct

HEADER = struct.Struct('<QIBBH')
DIRECTIONS = {0: 'chip->host', 1: 'host->chip', 2: 'ioctl'}


def records(path):
    """Yields (time in ns, seq, link, dir, payload); stops at an unfinished last record."""
    with open(path, 'rb') as f:
        data = f.read()
    off = 0
    while off + HEADER.size <= len(data):
        ts, seq, link, direction, length = HEADER.unpack_from(data, off)
        if direction not in DIRECTIONS:
            raise ValueError('not a record at offset %d' % off)
        off += HEADER.size
        if off + length > len(data):
            return
        yield ts, seq, link, direction, data[off:off + length]
        off += length


def lost(items):
    """Lost records per link, from the gaps in seq."""
    last, missing = {}, collections.Counter()
    for _, seq, link, _, _ in items:
        missing[link] += seq - last.get(link, seq - 1) - 1
        last[link] = seq
    return dict(+missing)


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument('tap')
    ap.add_argument('--raw', action='store_true', help='list every record')
    ap.add_argument('--hex', action='store_true', help='with --raw: show the first payload bytes')
    ap.add_argument('--out', metavar='PREFIX', help='write the raw bytes to PREFIX.l<link>.<in|out>')
    args = ap.parse_args()

    items = list(records(args.tap))
    streams = {}
    for ts, seq, link, direction, payload in items:
        if args.out and direction < 2:
            name = '%s.l%d.%s' % (args.out, link, ('in', 'out')[direction])
            if name not in streams:
                streams[name] = open(name, 'wb')
            streams[name].write(payload)
        if args.raw:
            line = '%10.3f link%d %-10s seq=%d len=%d' % ((ts - items[0][0]) / 1e9, link, DIRECTIONS[direction], seq, len(payload))
            if direction == 2:
                line += ' cmd=%d arg=%#x' % struct.unpack('<II', payload)
            elif args.hex:
                line += ' ' + payload[:64].hex()
            print(line)
    for f in streams.values():
        f.close()
    for (link, direction), n in sorted(collections.Counter((r[2], r[3]) for r in items).items()):
        print('link%d %-10s %d records' % (link, DIRECTIONS[direction], n))
    for link, n in sorted(lost(items).items()):
        print('link%d lost %d records' % (link, n))


if __name__ == '__main__':
    main()
