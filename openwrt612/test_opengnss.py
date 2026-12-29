"""opengnss against made-up satellites over a made-up place: no real recording is needed."""
import importlib.util
import math
import pathlib
import random
import shutil
import struct
import subprocess
import sys
import tempfile
import time
import unittest

HERE = pathlib.Path(__file__).resolve().parent
OPEN = HERE.parent / 'kernel-port/gnss/open'
C, OM, MU, L1 = 299792458.0, 7.2921151467e-5, 3.986005e14, 1575.42e6
LAT, LON, HEIGHT = 10.0, 20.0, 100.0
WEEK, TOW, TOE = 2450, 200000, 201600


def load(name):
    spec = importlib.util.spec_from_file_location(name.replace('-', '_'), OPEN / (name + '.py'))
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def ecef(lat, lon, h):
    a, e2 = 6378137.0, 6.69437999014e-3
    la, lo = math.radians(lat), math.radians(lon)
    n = a / math.sqrt(1 - e2 * math.sin(la) ** 2)
    return ((n + h) * math.cos(la) * math.cos(lo), (n + h) * math.cos(la) * math.sin(lo),
            (n * (1 - e2) + h) * math.sin(la))


class Sat:
    """Whole-number fields as broadcast, and the orbit they stand for."""
    def __init__(self, prn, plane, slot, rng):
        self.prn = prn
        self.sqrta = round(5153.7 * 2 ** 19)
        self.e = round(rng.uniform(0.001, 0.015) * 2 ** 33)
        self.m0 = round(((slot * 72 + plane * 13) % 360 - 180) / 180 * (2 ** 31 - 1))
        self.w = round(rng.uniform(-0.9, 0.9) * 2 ** 31)
        self.i0 = round(55 / 180 * 2 ** 31)
        self.om0 = round((plane * 60 - 175) / 180 * 2 ** 31)
        self.omd = -22000
        self.af0 = round(rng.uniform(-3e-4, 3e-4) * 2 ** 31)
        self.iod = prn

    def frames(self):
        u = lambda v, n: v & ((1 << n) - 1)
        sub = {}
        for n in (1, 2, 3):
            w = [0] * 10
            w[0] = 0x8b << 16
            w[1] = ((TOW // 6) << 7) | n << 2
            sub[n] = w
        a, b, c = sub[1], sub[2], sub[3]
        a[2] = u(WEEK - 2048, 10) << 14
        a[7] = self.iod << 16 | TOE // 16
        a[9] = u(self.af0, 22) << 2
        b[2] = self.iod << 16
        b[3], b[4] = u(self.m0, 32) >> 24, u(self.m0, 24)
        b[5], b[6] = self.e >> 24, u(self.e, 24)
        b[7], b[8] = self.sqrta >> 24, u(self.sqrta, 24)
        b[9] = (TOE // 16) << 8
        c[2], c[3] = u(self.om0, 32) >> 24, u(self.om0, 24)
        c[4], c[5] = u(self.i0, 32) >> 24, u(self.i0, 24)
        c[6], c[7] = u(self.w, 32) >> 24, u(self.w, 24)
        c[8] = u(self.omd, 24)
        c[9] = self.iod << 16
        for w in (a, b, c):
            p = bytearray(46)
            p[2] = self.prn
            for i, x in enumerate(w):
                p[6 + 4 * i], p[9 + 4 * i], p[8 + 4 * i] = x >> 16, x >> 8 & 255, x & 255
            yield bytes(p)

    def state(self, t):
        a, e = (self.sqrta / 2 ** 19) ** 2, self.e / 2 ** 33
        pi31 = math.pi / 2 ** 31
        tk = t - TOE
        m = self.m0 * pi31 + math.sqrt(MU / a ** 3) * tk
        ea = m
        for _ in range(20):
            ea = m + e * math.sin(ea)
        u = 2 * math.atan2(math.sqrt(1 + e) * math.sin(ea / 2), math.sqrt(1 - e) * math.cos(ea / 2)) + self.w * pi31
        r, i = a * (1 - e * math.cos(ea)), self.i0 * pi31
        n = self.om0 * pi31 + (self.omd * math.pi / 2 ** 43 - OM) * tk - OM * TOE
        x, y = r * math.cos(u), r * math.sin(u)
        clock = self.af0 / 2 ** 31 - 4.442807633e-10 * e * math.sqrt(a) * math.sin(ea)
        return (x * math.cos(n) - y * math.cos(i) * math.sin(n),
                x * math.sin(n) + y * math.cos(i) * math.cos(n), y * math.sin(i)), clock

    def seen(self, place, t):
        """distance with a simple atmosphere, satellite clock and sine of the elevation"""
        up = [math.cos(math.radians(LAT)) * math.cos(math.radians(LON)),
              math.cos(math.radians(LAT)) * math.sin(math.radians(LON)), math.sin(math.radians(LAT))]
        tau = 0.075
        for _ in range(5):
            (x, y, z), clock = self.state(t - tau)
            k = OM * tau
            d = [x + y * k - x * k * k / 2 - place[0], y - x * k - y * k * k / 2 - place[1], z - place[2]]
            dist = math.sqrt(sum(v * v for v in d))
            tau = dist / C
        s = sum(a * b for a, b in zip(d, up)) / dist
        air = 2.4 / math.sqrt(0.002 + s * s) + 1.5 * (1 + 16 * (0.53 - math.asin(s) / math.pi) ** 3) if s > 0 else 0
        return dist + air, clock, s


def frame(kind, payload):
    plain = bytes(((b << 3 | b >> 5) & 255) ^ 0xca for b in payload)
    body = struct.pack('<HBB', len(plain) + 4, kind, 0xfe) + plain
    body += struct.pack('<H', sum(body) & 0xffff)
    return b'\xaa\xf0' + body.replace(b'\xde', b'\xde\xe0').replace(b'\xaa', b'\xde\xdf') + b'\xaa\x0f'


def recording(path, seconds, liar=None, noise=None):
    rng = random.Random(1)
    place = ecef(LAT, LON, HEIGHT)
    sats = [s for s in (Sat(1 + p * 5 + k, p, k, rng) for p in range(6) for k in range(5))
            if s.seen(place, TOW)[2] > math.sin(math.radians(12))]
    with open(path, 'wb') as out:
        def put(t, data):
            out.write(struct.pack('<QIBBH', round(t * 1e9), 0, 0, 0, len(data)) + data)
        for s in sats:
            for p in s.frames():
                put(1, frame(0x2b, p))
        for n in range(seconds):
            t, when = TOW + n + 0.0123, 100.0 + n
            for s in sats:
                r, clock, _ = s.seen(place, t)
                rate = s.seen(place, t + 0.5)[0] - s.seen(place, t - 0.5)[0]
                cr = C * (s.state(t - 0.07 + 0.5)[1] - s.state(t - 0.07 - 0.5)[1])
                r0 = s.seen(place, TOW + 0.0123)[0]
                own = t - r / C + clock + (400 / C if s.prn == liar else 0)
                whole = int(own // 1.5)
                chips = (own - whole * 1.5) * 1.023e6
                f = round((chips % 1) * 65536)
                chips = int(chips) + (f >> 16)
                dop = -(rate - cr) * L1 / C
                phase = round(((r - r0) * L1 / C) % 65536 * 65536) & 0xffffffff
                p = bytearray(67)
                p[1], p[2], p[3] = s.prn, 1, 42
                struct.pack_into('<HHHHH', p, 21, whole >> 16, whole & 0xffff, chips >> 16, chips & 0xffff, f & 0xffff)
                struct.pack_into('<hH', p, 31, math.floor(dop), int((dop % 1) * 65536))
                struct.pack_into('<I', p, 35, phase)
                struct.pack_into('<H', p, 45, 150)
                w = frame(0x29, bytes(p))
                if noise and noise.random() < 0.05:
                    w = bytearray(w)
                    w[noise.randrange(2, len(w) - 2)] ^= 1 << noise.randrange(8)
                put(when, bytes(w))
    return len(sats)


LISTS = r"""
#define main opengnss_main
#include "opengnss.c"
#undef main
static void show(void)
{
	u8 p[2 + 2 * CHIP_LIST_MAX];
	int i, n = make_list(0, p);

	for (i = 0; i < n; i++)
		printf("%c%d ", "GECR"[sysof(p[3 + 2 * i])], p[2 + 2 * i]);
	printf("\n");
}
int main(int argc, char **argv)
{
	show();			/* nothing known */
	timed = 5;
	show();			/* four satellites locked, still no position */
	load_coarse(argv[argc - 1]);
	leap = 18;
	show();			/* orbits and a rough place known */
	fix.ok = 1;
	fix.x[0] = 6378e3;
	seconds = 30;
	show();
	return 0;
}
"""


def positions(text):
    found = []
    for line in text.splitlines():
        body, _, check = line[1:].partition('*')
        x = 0
        for ch in body.encode():
            x ^= ch
        assert int(check, 16) == x, line
        f = body.split(',')
        if f[0].endswith('GGA') and f[2]:
            la = (int(f[2][:2]) + float(f[2][2:]) / 60) * (1 if f[3] == 'N' else -1)
            lo = (int(f[4][:3]) + float(f[4][3:]) / 60) * (1 if f[5] == 'E' else -1)
            found.append((f[1], math.hypot((la - LAT) * 110600, (lo - LON) * 111320 * math.cos(math.radians(LAT))),
                          float(f[9]) + float(f[11] or 0) - HEIGHT))
    return found


@unittest.skipUnless(sys.platform == 'linux' and shutil.which('gcc'), 'needs Linux and gcc')
class OpenGnss(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.tmp = tempfile.TemporaryDirectory()
        cls.dir = pathlib.Path(cls.tmp.name)
        cls.prog = cls.dir / 'opengnss'
        subprocess.run(['gcc', '-O2', '-Wall', '-Wextra', '-Werror', '-o', cls.prog,
                        OPEN / 'opengnss.c', '-lm', '-pthread'], check=True)

    @classmethod
    def tearDownClass(cls):
        cls.tmp.cleanup()

    def run_case(self, name, seconds=40, **kw):
        tap = self.dir / name
        count = recording(tap, seconds, **kw)
        done = subprocess.run([self.prog, '--replay', tap], capture_output=True, text=True, timeout=60)
        self.assertEqual(done.returncode, 0, done.stderr)
        return count, positions(done.stdout), done

    def test_finds_the_place(self):
        count, got, done = self.run_case('clean')
        self.assertGreaterEqual(count, 6)
        self.assertGreaterEqual(len(got), 38)
        self.assertLess(max(g[1] for g in got), 10)
        self.assertLess(max(abs(g[2]) for g in got), 20)
        self.assertIn(' 0 and 0 damaged', done.stderr)
        self.assertLess(float(done.stderr.split('speed ')[1].split()[0]), 0.1)
        # week 2450, second 200000 less 18 leap seconds
        rmc = [x.split(',') for x in done.stdout.splitlines() if 'RMC' in x][-1]
        self.assertEqual((rmc[2], rmc[9]), ('A', '221226'))
        self.assertTrue(rmc[1].startswith('0733') or rmc[1].startswith('0734'), rmc[1])

    def test_one_false_satellite(self):
        rng = random.Random(1)
        place = ecef(LAT, LON, HEIGHT)
        all_ = [Sat(1 + p * 5 + k, p, k, rng) for p in range(6) for k in range(5)]
        liar = max(all_, key=lambda s: s.seen(place, TOW)[2]).prn
        count, got, _ = self.run_case('liar', liar=liar)
        self.assertGreaterEqual(count, 7)
        self.assertGreaterEqual(len(got), 35)
        self.assertLess(max(g[1] for g in got), 25)

    def test_damaged_messages_are_dropped(self):
        _, got, done = self.run_case('noise', noise=random.Random(5))
        self.assertNotIn(' 0 and 0 damaged', done.stderr)
        self.assertGreaterEqual(len(got), 35)
        self.assertLess(max(g[1] for g in got), 15)

    def test_search_list(self):
        """Before the first position every GPS, GLONASS and moving BeiDou satellite has to be searched."""
        src, state = self.dir / 'lists.c', self.dir / 'state'
        src.write_text(LISTS)
        now = time.time() - 315964800 + 18
        # one satellite right overhead of 0, 0 and one on the other side of the earth
        state.write_text('P 0 0\n' + ''.join('E %d %d %.0f 29600000.0 0 0.9 0 0 0 %.7f 1e-9\n' % (n, n, now, m)
                                             for n, m in ((36, 0), (35, math.pi))))
        subprocess.run(['gcc', '-O1', '-w', '-I', OPEN, '-o', self.dir / 'lists', src, '-lm', '-pthread'], check=True)
        out = subprocess.run([self.dir / 'lists', state], capture_output=True, text=True, check=True).stdout
        lists = [line.split() for line in out.splitlines()]
        need = {'G%d' % i for i in range(1, 33)} | {'R%d' % i for i in range(1, 15)} | {'C%d' % i for i in range(6, 47)}
        for got in lists:
            self.assertEqual(len(got), len(set(got)))
            self.assertLessEqual(len(got), 101)
        for got in lists[:3]:
            self.assertEqual(need - set(got), set())
        self.assertEqual([x for x in lists[1] if x[0] == 'E'], [])
        self.assertEqual([x for x in lists[2] if x[0] == 'E'], ['E36'])
        self.assertEqual(lists[2][0], 'E36')
        self.assertGreater(len([x for x in lists[3] if x[0] == 'E']), 10)

    def test_no_satellites_no_position(self):
        tap = self.dir / 'empty'
        tap.write_bytes(b'')
        done = subprocess.run([self.prog, '--replay', tap], capture_output=True, text=True)
        self.assertEqual((done.returncode, positions(done.stdout)), (0, []))


class ChipCode(unittest.TestCase):
    def test_wrong_library_is_refused(self):
        with tempfile.TemporaryDirectory() as tmp:
            lib, out = pathlib.Path(tmp, 'lib'), pathlib.Path(tmp, 'chip')
            lib.write_bytes(bytes(0x440000))
            with self.assertRaises(SystemExit):
                load('extract-chip-code').main(lib, out)
            self.assertFalse(out.exists())


if __name__ == '__main__':
    unittest.main()
