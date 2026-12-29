#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0
"""Coarse orbits for opengnss from a public RINEX 3 broadcast file (GPS, Galileo, BeiDou, GLONASS).

usage: make-almanac.py BRDC....rnx > almanac.txt
The result only tells which satellites are up. It stays useful for months."""
import datetime
import math
import sys

OM = 7.2921151467e-5
MU = 3.986004418e14


def num(s):
    s = s.strip().replace('D', 'E')
    return float(s) if s else 0.0


def main(path):
    recs, rec, header = {}, None, True
    for line in open(path, errors='replace'):
        line = line.rstrip('\n')
        if header:
            header = 'END OF HEADER' not in line
            continue
        if line[:1] != ' ':
            ep = datetime.datetime(*[int(x) for x in line[4:23].split()])
            rec = [(ep - datetime.datetime(1980, 1, 6)).total_seconds()] + [num(line[23 + 19 * i:42 + 19 * i]) for i in range(3)]
            recs.setdefault(line[:3].replace(' ', '0'), []).append(rec)
        elif rec is not None:
            rec += [num(line[4 + 19 * i:23 + 19 * i]) for i in range(4)]
    for sat, r in sorted(recs.items()):
        sys_, n = sat[0], int(sat[1:])
        if sys_ not in 'GECR' or n > 63:
            continue
        v = max(r, key=lambda x: x[0])
        t, v = v[0], v[1:]
        if sys_ == 'R':
            x, vel, code = [v[3] * 1e3, v[7] * 1e3, v[11] * 1e3], [v[4] * 1e3, v[8] * 1e3, v[12] * 1e3], int(v[10]) + 8
            if not 1 <= code <= 14 or v[6]:
                continue
            vx, vy, vz = vel[0] - OM * x[1], vel[1] + OM * x[0], vel[2]
            h = (x[1] * vz - x[2] * vy, x[2] * vx - x[0] * vz, x[0] * vy - x[1] * vx)
            i = math.acos(h[2] / math.sqrt(sum(a * a for a in h)))
            node = math.atan2(h[0], -h[1])
            m = math.atan2(x[2] / math.sin(i), x[0] * math.cos(node) + x[1] * math.sin(node))
            out = (t + 18, 25508e3, 0, i, node, -OM - 6.8e-9, 0, m, 2 * math.pi / 40544)
        else:
            if v[24]:
                continue
            a, toe, code = v[10] ** 2, v[11], n
            ref = t + (toe - t % 604800 + 302400) % 604800 - 302400
            out = (ref, a, v[8], v[15], math.remainder(v[13] - OM * toe, 2 * math.pi), v[18] - OM, v[17], v[6],
                   math.sqrt(MU / a ** 3) + v[5])
        print('%s %d %d %.0f %.1f %.6f %.7f %.7f %.9e %.7f %.7f %.10e' % ((sys_, n, code) + out))


if __name__ == '__main__':
    main(sys.argv[1])
