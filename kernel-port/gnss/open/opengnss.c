// SPDX-License-Identifier: GPL-2.0
/*
 * opengnss - GNSS receiver program for the MT6890 (FG360) CONSYS GNSS core.
 *
 * Loads the chip code, steers the L1 and L5 links over /dev/gpsdl0|1, decodes
 * the measurements and the satellites' own navigation data, computes the
 * position and writes NMEA. It needs no network and no other vendor program.
 *
 *   opengnss --serve <file> [--fw <dir>] [--record <file>] [--seconds <n>]
 *   opengnss --replay <recording>          NMEA of every second on stdout
 */
#define _GNU_SOURCE
#include <errno.h>
#include <fcntl.h>
#include <math.h>
#include <pthread.h>
#include <signal.h>
#include <stdarg.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/stat.h>
#include <time.h>
#include <unistd.h>

#include "chip.h"

#define C_LIGHT 299792458.0
#define OMEGA_E 7.2921151467e-5
#define WEEK 604800.0
#define F_L1 1575.42e6
#define DEG (M_PI / 180)

typedef uint8_t u8;
typedef uint16_t u16;
typedef uint32_t u32;
typedef uint64_t u64;

enum { GPS, GAL, BDS, GLO, NSYS };

static double p2(int n) { return ldexp(1.0, n); }
static u32 le16(const u8 *p) { return p[0] | p[1] << 8; }
static void put16(u8 *p, int v) { p[0] = v; p[1] = v >> 8; }
static double wrap(double t, double period) { return t - period * floor(t / period + 0.5); }

/* ---- navigation data ---- */

struct orbit {			/* GPS, Galileo, BeiDou: Kepler elements */
	int valid, health, iod;
	double toc, toe, af0, af1, af2, crs, crc, cus, cuc, cis, cic;
	double dn, m0, e, sqrta, omega0, i0, w, omegadot, idot, tgd;
};
struct glorbit {		/* GLONASS: state vector */
	int valid, health, slot;
	double tb, x[3], v[3], a[3], tau, gam;
};
struct partial {
	int have;
	u32 gps[4][10];
	u8 gal[6][16];
	u8 bds[4][300];
	int sow[4];
	unsigned __int128 glo[5];
};

static int plausible(const struct orbit *o);
static int glo_plausible(const struct glorbit *g);

static struct orbit orb[3][64];
static struct glorbit glo[16];
static struct partial part[NSYS][64];
static double klob[8] = { 5e-9 / 1e9 };	/* alpha, beta; zero alpha = the 5 ns floor */
static int leap = 18, gps_week = -1;
static double gps_week_at = -1;

static long sext(u32 v, int n) { return v >> (n - 1) & 1 ? (long)v - (1L << n) : (long)v; }

/* GPS: ten words of 24 data bits; bit a counts from the first bit of the word */
static u32 gw(const u32 *w, int i, int a, int n) { return w[i] >> (24 - a - n) & ((1u << n) - 1); }

static void gps_frame(int id, const u8 *p)
{
	struct partial *q = &part[GPS][id];
	struct orbit o = { 0 };
	u32 w[10];
	int i, n;

	for (i = 0; i < 10; i++) {
		const u8 *b = p + 6 + 4 * i;
		w[i] = b[0] << 16 | b[3] << 8 | b[2];
	}
	if (w[0] >> 16 != 0x8b)
		return;
	n = gw(w, 1, 19, 3);
	if (n == 4 && gw(w, 2, 2, 6) == 56) {	/* page 18: ionosphere and leap seconds */
		static const int ea[8] = { -30, -27, -24, -24, 11, 14, 16, 16 };
		static const u8 at[8][2] = { { 2, 8 }, { 2, 16 }, { 3, 0 }, { 3, 8 }, { 3, 16 }, { 4, 0 }, { 4, 8 }, { 4, 16 } };

		for (i = 0; i < 8; i++)
			klob[i] = sext(gw(w, at[i][0], at[i][1], 8), 8) * p2(ea[i]);
		i = sext(gw(w, 8, 0, 8), 8);
		if (i >= 18 && i < 40)
			leap = i;
	}
	if (n < 1 || n > 3)
		return;
	memcpy(q->gps[n], w, sizeof(w));
	q->have |= 1 << n;
	if (q->have != 14)
		return;
	{
		const u32 *a = q->gps[1], *b = q->gps[2], *c = q->gps[3];

		o.iod = gw(a, 2, 22, 2) << 8 | gw(a, 7, 0, 8);
		if ((o.iod & 255) != (int)gw(b, 2, 0, 8) || gw(b, 2, 0, 8) != gw(c, 9, 0, 8))
			return;
		o.health = gw(a, 2, 16, 6);
		o.tgd = sext(gw(a, 6, 16, 8), 8) * p2(-31);
		o.toc = gw(a, 7, 8, 16) * 16.0;
		o.af2 = sext(gw(a, 8, 0, 8), 8) * p2(-55);
		o.af1 = sext(gw(a, 8, 8, 16), 16) * p2(-43);
		o.af0 = sext(gw(a, 9, 0, 22), 22) * p2(-31);
		o.crs = sext(gw(b, 2, 8, 16), 16) * p2(-5);
		o.dn = sext(gw(b, 3, 0, 16), 16) * p2(-43) * M_PI;
		o.m0 = sext(gw(b, 3, 16, 8) << 24 | b[4], 32) * p2(-31) * M_PI;
		o.cuc = sext(gw(b, 5, 0, 16), 16) * p2(-29);
		o.e = (gw(b, 5, 16, 8) << 24 | b[6]) * p2(-33);
		o.cus = sext(gw(b, 7, 0, 16), 16) * p2(-29);
		o.sqrta = (gw(b, 7, 16, 8) << 24 | b[8]) * p2(-19);
		o.toe = gw(b, 9, 0, 16) * 16.0;
		o.cic = sext(gw(c, 2, 0, 16), 16) * p2(-29);
		o.omega0 = sext(gw(c, 2, 16, 8) << 24 | c[3], 32) * p2(-31) * M_PI;
		o.cis = sext(gw(c, 4, 0, 16), 16) * p2(-29);
		o.i0 = sext(gw(c, 4, 16, 8) << 24 | c[5], 32) * p2(-31) * M_PI;
		o.crc = sext(gw(c, 6, 0, 16), 16) * p2(-5);
		o.w = sext(gw(c, 6, 16, 8) << 24 | c[7], 32) * p2(-31) * M_PI;
		o.omegadot = sext(c[8], 24) * p2(-43) * M_PI;
		o.idot = sext(gw(c, 9, 8, 14), 14) * p2(-43) * M_PI;
		gps_week = gw(a, 2, 0, 10) + 2048;	/* 2019-04-07 .. 2038-11-20 */
		gps_week_at = (a[1] >> 7) * 6.0;
	}
	o.valid = plausible(&o);
	if (o.valid)
		orb[GPS][id] = o;
}

/* Galileo I/NAV word of 128 bits */
static u32 eb(const u8 *w, int o, int n)
{
	u64 v = 0;
	int i;

	for (i = o; i < o + n; i++)
		v = v << 1 | (w[i >> 3] >> (7 - (i & 7)) & 1);
	return v;
}

static void gal_word(int id, const u8 *p)
{
	struct partial *q = &part[GAL][id];
	struct orbit o = { 0 };
	u8 w[16];
	int i, n;

	for (i = 0; i < 16; i += 2) {
		w[i] = p[5 + i];
		w[i + 1] = p[4 + i];
	}
	n = eb(w, 0, 6);
	if (n < 1 || n > 5)
		return;
	memcpy(q->gal[n], w, 16);
	q->have |= 1 << n;
	if (q->have != 62)
		return;
	{
		const u8 *a = q->gal[1], *b = q->gal[2], *c = q->gal[3], *d = q->gal[4], *e = q->gal[5];

		o.iod = eb(a, 6, 10);
		if ((int)eb(b, 6, 10) != o.iod || (int)eb(c, 6, 10) != o.iod || (int)eb(d, 6, 10) != o.iod)
			return;
		o.toe = eb(a, 16, 14) * 60.0;
		o.m0 = sext(eb(a, 30, 32), 32) * p2(-31) * M_PI;
		o.e = eb(a, 62, 32) * p2(-33);
		o.sqrta = eb(a, 94, 32) * p2(-19);
		o.omega0 = sext(eb(b, 16, 32), 32) * p2(-31) * M_PI;
		o.i0 = sext(eb(b, 48, 32), 32) * p2(-31) * M_PI;
		o.w = sext(eb(b, 80, 32), 32) * p2(-31) * M_PI;
		o.idot = sext(eb(b, 112, 14), 14) * p2(-43) * M_PI;
		o.omegadot = sext(eb(c, 16, 24), 24) * p2(-43) * M_PI;
		o.dn = sext(eb(c, 40, 16), 16) * p2(-43) * M_PI;
		o.cuc = sext(eb(c, 56, 16), 16) * p2(-29);
		o.cus = sext(eb(c, 72, 16), 16) * p2(-29);
		o.crc = sext(eb(c, 88, 16), 16) * p2(-5);
		o.crs = sext(eb(c, 104, 16), 16) * p2(-5);
		o.cic = sext(eb(d, 22, 16), 16) * p2(-29);
		o.cis = sext(eb(d, 38, 16), 16) * p2(-29);
		o.toc = eb(d, 54, 14) * 60.0;
		o.af0 = sext(eb(d, 68, 31), 31) * p2(-34);
		o.af1 = sext(eb(d, 99, 21), 21) * p2(-46);
		o.af2 = sext(eb(d, 120, 6), 6) * p2(-59);
		o.tgd = sext(eb(e, 57, 10), 10) * p2(-32);
		o.health = eb(e, 69, 2) | eb(e, 72, 1);
		if (gps_week < 0) {
			gps_week = eb(e, 73, 12) + 1024;
			gps_week_at = eb(e, 85, 20);
		}
	}
	o.valid = plausible(&o);
	if (o.valid)
		orb[GAL][id] = o;
}

/* BeiDou D1: a subframe as 300 bits; fields may be split, numbering as in the ICD */
static u32 cb(const u8 *s, int a, int n)
{
	u64 v = 0;

	for (a--; n--; a++)
		v = v << 1 | s[a];
	return v;
}
static u32 cb2(const u8 *s, int a, int n, int b, int m) { return cb(s, a, n) << m | cb(s, b, m); }

static void bds_frame(int id, const u8 *p)
{
	struct partial *q = &part[BDS][id];
	struct orbit o = { 0 };
	u8 s[300];
	int i, k, n;

	for (i = 0; i < 10; i++) {
		const u8 *b = p + 7 + 4 * i;
		u32 w = (u32)b[1] << 24 | b[0] << 16 | b[3] << 8 | b[2];

		for (k = 0; k < 30; k++)
			s[30 * i + k] = w >> (29 - k) & 1;
	}
	if (cb(s, 1, 11) != 0x712)
		return;
	n = cb(s, 16, 3);
	if (n < 1 || n > 3)
		return;
	memcpy(q->bds[n], s, 300);
	q->sow[n] = cb2(s, 19, 8, 31, 12);
	q->have |= 1 << n;
	if (q->have != 14 || q->sow[2] != q->sow[1] + 6 || q->sow[3] != q->sow[2] + 6)
		return;
	{
		const u8 *a = q->bds[1], *b = q->bds[2], *c = q->bds[3];

		o.health = cb(a, 43, 1);
		o.toc = cb2(a, 74, 9, 91, 8) * 8.0;
		o.tgd = sext(cb(a, 99, 10), 10) * 1e-10;
		o.af2 = sext(cb(a, 215, 11), 11) * p2(-66);
		o.af0 = sext(cb2(a, 226, 7, 241, 17), 24) * p2(-33);
		o.af1 = sext(cb2(a, 258, 5, 271, 17), 22) * p2(-50);
		o.iod = cb(a, 288, 5);
		o.dn = sext(cb2(b, 43, 10, 61, 6), 16) * p2(-43) * M_PI;
		o.cuc = sext(cb2(b, 67, 16, 91, 2), 18) * p2(-31);
		o.m0 = sext(cb2(b, 93, 20, 121, 12), 32) * p2(-31) * M_PI;
		o.e = cb2(b, 133, 10, 151, 22) * p2(-33);
		o.cus = sext(cb(b, 181, 18), 18) * p2(-31);
		o.crc = sext(cb2(b, 199, 4, 211, 14), 18) * p2(-6);
		o.crs = sext(cb2(b, 225, 8, 241, 10), 18) * p2(-6);
		o.sqrta = cb2(b, 251, 12, 271, 20) * p2(-19);
		o.toe = (cb(b, 291, 2) << 15 | cb2(c, 43, 10, 61, 5)) * 8.0;
		o.i0 = sext(cb2(c, 66, 17, 91, 15), 32) * p2(-31) * M_PI;
		o.cic = sext(cb2(c, 106, 7, 121, 11), 18) * p2(-31);
		o.omegadot = sext(cb2(c, 132, 11, 151, 13), 24) * p2(-43) * M_PI;
		o.cis = sext(cb2(c, 164, 9, 181, 9), 18) * p2(-31);
		o.idot = sext(cb2(c, 190, 13, 211, 1), 14) * p2(-43) * M_PI;
		o.omega0 = sext(cb2(c, 212, 21, 241, 11), 32) * p2(-31) * M_PI;
		o.w = sext(cb2(c, 252, 11, 271, 21), 32) * p2(-31) * M_PI;
	}
	o.valid = plausible(&o);
	if (o.valid)
		orb[BDS][id] = o;
}

/* GLONASS string: bits counted from the end, as in the ICD; numbers are sign and magnitude */
static u32 rb(unsigned __int128 s, int hi, int lo) { return (u32)(s >> (lo - 1)) & (u32)((1ull << (hi - lo + 1)) - 1); }
static double rs(unsigned __int128 s, int hi, int lo, int e)
{
	double v = rb(s, hi - 1, lo) * p2(e);

	return rb(s, hi, hi) ? -v : v;
}

static void glo_string(int id, const u8 *p)
{
	struct partial *q = &part[GLO][id];
	unsigned __int128 s = p[3] & 15;
	struct glorbit g = { 0 };
	int i, n = p[3] & 15;

	for (i = 4; i < 14; i += 2)
		s = s << 16 | le16(p + i);
	if (n < 1 || n > 4)
		return;
	if (n == 1)
		q->have = 0;
	q->glo[n] = s;
	q->have |= 1 << n;
	if (q->have != 30)
		return;
	q->have = 0;
	for (i = 0; i < 3; i++) {
		g.x[i] = rs(q->glo[i + 1], 35, 9, -11) * 1e3;
		g.v[i] = rs(q->glo[i + 1], 64, 41, -20) * 1e3;
		g.a[i] = rs(q->glo[i + 1], 40, 36, -30) * 1e3;
	}
	g.tb = rb(q->glo[2], 76, 70) * 900.0;
	g.health = rb(q->glo[2], 80, 80);
	g.gam = rs(q->glo[3], 79, 69, -40);
	g.tau = rs(q->glo[4], 80, 59, -30);
	g.slot = rb(q->glo[4], 15, 11);
	if (g.slot < 1 || g.slot > 24)
		return;
	g.valid = glo_plausible(&g);
	if (g.valid)
		glo[id] = g;
}

/* ---- satellite positions ---- */

/* an orbit that no navigation satellite can have is a damaged one */
static int plausible(const struct orbit *o)
{
	return o->sqrta > 5000 && o->sqrta < 6600 && o->e < 0.05 && fabs(o->af0) < 0.02 &&
		fabs(o->i0) > 0.7 && fabs(o->i0) < 1.2 && o->toe < WEEK && o->toc < WEEK &&
		fabs(wrap(o->toe - o->toc, WEEK)) < 7300;
}

static int glo_plausible(const struct glorbit *g)
{
	double r = sqrt(g->x[0] * g->x[0] + g->x[1] * g->x[1] + g->x[2] * g->x[2]);
	double v = sqrt(g->v[0] * g->v[0] + g->v[1] * g->v[1] + g->v[2] * g->v[2]);

	return r > 24.5e6 && r < 26.5e6 && v > 1500 && v < 5000 && fabs(g->tau) < 0.002 && g->tb < 86400;
}

static void kepler_pos(int sys, const struct orbit *o, double t, double *x, double *clk)
{
	double mu = sys == GPS ? 3.986005e14 : 3.986004418e14;
	double om = sys == BDS ? 7.292115e-5 : OMEGA_E;
	double tk = wrap(t - o->toe, WEEK), a = o->sqrta * o->sqrta;
	double m = o->m0 + (sqrt(mu / (a * a * a)) + o->dn) * tk, ea = m, ph, s, c, u, r, i, w, xo, yo, dt;
	int n;

	for (n = 0; n < 12; n++)
		ea = m + o->e * sin(ea);
	ph = atan2(sqrt(1 - o->e * o->e) * sin(ea), cos(ea) - o->e) + o->w;
	s = sin(2 * ph);
	c = cos(2 * ph);
	u = ph + o->cus * s + o->cuc * c;
	r = a * (1 - o->e * cos(ea)) + o->crs * s + o->crc * c;
	i = o->i0 + o->idot * tk + o->cis * s + o->cic * c;
	w = o->omega0 + (o->omegadot - om) * tk - om * o->toe;
	xo = r * cos(u);
	yo = r * sin(u);
	x[0] = xo * cos(w) - yo * cos(i) * sin(w);
	x[1] = xo * sin(w) + yo * cos(i) * cos(w);
	x[2] = yo * sin(i);
	dt = wrap(t - o->toc, WEEK);
	*clk = o->af0 + o->af1 * dt + o->af2 * dt * dt - 4.442807633e-10 * o->e * o->sqrta * sin(ea);
}

static void glo_rate(const double *s, const double *acc, double *d)
{
	double r2 = s[0] * s[0] + s[1] * s[1] + s[2] * s[2], r = sqrt(r2), w = 7.292115e-5;
	double a = -3.986004418e14 / (r2 * r), b = 1.5 * 1.0826257e-3 * 3.986004418e14 * 6378136.0 * 6378136.0 / (r2 * r2 * r);
	double z = 5 * s[2] * s[2] / r2;

	d[0] = s[3];
	d[1] = s[4];
	d[2] = s[5];
	d[3] = a * s[0] - b * s[0] * (1 - z) + w * w * s[0] + 2 * w * s[4] + acc[0];
	d[4] = a * s[1] - b * s[1] * (1 - z) + w * w * s[1] - 2 * w * s[3] + acc[1];
	d[5] = a * s[2] - b * s[2] * (3 - z) + acc[2];
}

static void glo_pos(const struct glorbit *g, double t, double *x, double *clk)
{
	double dt = wrap(t - g->tb, 86400), s[6], k[4][6], q[6], h;
	int n = (int)(fabs(dt) / 60) + 1, i, j;

	h = dt / n;
	for (i = 0; i < 3; i++) {
		s[i] = g->x[i];
		s[i + 3] = g->v[i];
	}
	while (n--) {
		glo_rate(s, g->a, k[0]);
		for (j = 1; j < 4; j++) {
			for (i = 0; i < 6; i++)
				q[i] = s[i] + (j == 3 ? h : h / 2) * k[j - 1][i];
			glo_rate(q, g->a, k[j]);
		}
		for (i = 0; i < 6; i++)
			s[i] += h / 6 * (k[0][i] + 2 * k[1][i] + 2 * k[2][i] + k[3][i]);
	}
	memcpy(x, s, 3 * sizeof(double));
	*clk = -g->tau + g->gam * dt;
}

/* ---- measurements ---- */

struct meas {
	int sys, id, link, snr, lock;
	double own;		/* transmit time in the system's own time: week seconds, GLONASS day seconds */
	double tx;		/* the same as GPS week seconds */
	double dop, phase, lambda;
	/* filled by the solver */
	double range, rate, sat[3], vel[3], before[3], clk, drift, el, az;
	int orbit, used, phased;
};

struct track {			/* carrier smoothing */
	double tx, phase, smooth, when;
	int n, lock;
};

#define MAXM 96
static struct meas ms[MAXM];
static int nms;
static struct track trk[NSYS][64];

static int sysof(int code) { return code == 1 ? GPS : code == 4 ? GAL : code == 0x20 ? BDS : code == 0x10 ? GLO : -1; }

static void add_meas(int link, const u8 *p)
{
	static const double rate[NSYS] = { 1.023e6, 1.023e6, 2.046e6, 0.511e6 };
	struct meas m = { 0 };
	double whole = (double)(le16(p + 21) << 16 | le16(p + 23));
	double chips = (double)(le16(p + 25) << 16 | le16(p + 27)) + le16(p + 29) / 65536.0, f;

	m.sys = sysof(p[2]);
	m.id = p[1];
	if (m.sys < 0 || m.id < 1 || m.id > 63 || (m.sys == GLO && m.id > 14) || nms == MAXM)
		return;
	m.link = link;
	m.snr = p[3];
	m.lock = le16(p + 45);
	m.own = whole * (m.sys == GPS ? 1.5 : 1) + chips / (link ? 10.23e6 : rate[m.sys]);
	f = link ? 1176.45e6 : m.sys == BDS ? 1561.098e6 : m.sys == GLO ? 1602e6 + (m.id - 8) * 562500.0 : F_L1;
	m.lambda = C_LIGHT / f;
	m.dop = (int16_t)le16(p + 31) + le16(p + 33) / 65536.0;
	m.phase = (int32_t)(le16(p + 35) | le16(p + 37) << 16) / 65536.0;
	ms[nms++] = m;
}

/* ---- position ---- */

#define NX 7			/* x y z, clock, offsets of Galileo, BeiDou, GLONASS against GPS */
static double fix_since;
static double now(void);
static struct {
	int sure;	/* good enough to be shown */
	int ok, bad, used, stationary;
	double x[NX], P[NX][NX], trx, t, vel[3], hdop, pdop, vdop, tow, ferr;
} fix;

static void to_geo(const double *x, double *la, double *lo, double *h)
{
	const double a = 6378137.0, f = 1 / 298.257223563, e2 = f * (2 - f);
	double p = hypot(x[0], x[1]), n = a;
	int i;

	*la = atan2(x[2], p * (1 - e2));
	*h = 0;
	for (i = 0; i < 8; i++) {
		n = a / sqrt(1 - e2 * sin(*la) * sin(*la));
		*h = p / cos(*la) - n;
		*la = atan2(x[2], p * (1 - e2 * n / (n + *h)));
	}
	*lo = atan2(x[1], x[0]);
}

static void enu_axes(double la, double lo, double E[3][3])
{
	double m[3][3] = { { -sin(lo), cos(lo), 0 },
		{ -sin(la) * cos(lo), -sin(la) * sin(lo), cos(la) },
		{ cos(la) * cos(lo), cos(la) * sin(lo), sin(la) } };

	memcpy(E, m, sizeof(m));
}

/* Gauss-Jordan inverse of a symmetric n x n matrix */
static int invert(double *a, double *inv, int n)
{
	int i, j, k, p;

	for (i = 0; i < n; i++)
		for (j = 0; j < n; j++)
			inv[i * n + j] = i == j;
	for (i = 0; i < n; i++) {
		for (p = i, j = i + 1; j < n; j++)
			if (fabs(a[j * n + i]) > fabs(a[p * n + i]))
				p = j;
		if (fabs(a[p * n + i]) < 1e-14)
			return -1;
		for (k = 0; k < n; k++) {
			double t = a[i * n + k];

			a[i * n + k] = a[p * n + k];
			a[p * n + k] = t;
			t = inv[i * n + k];
			inv[i * n + k] = inv[p * n + k];
			inv[p * n + k] = t;
		}
		{
			double d = a[i * n + i];

			for (k = 0; k < n; k++) {
				a[i * n + k] /= d;
				inv[i * n + k] /= d;
			}
		}
		for (j = 0; j < n; j++)
			if (j != i) {
				double d = a[j * n + i];

				for (k = 0; k < n; k++) {
					a[j * n + k] -= d * a[i * n + k];
					inv[j * n + k] -= d * inv[i * n + k];
				}
			}
	}
	return 0;
}

static int cmpd(const void *a, const void *b) { double d = *(const double *)a - *(const double *)b; return (d > 0) - (d < 0); }
static double median(double *v, int n) { qsort(v, n, sizeof(*v), cmpd); return n & 1 ? v[n / 2] : (v[n / 2 - 1] + v[n / 2]) / 2; }

/* position, velocity and clock of the satellite when it sent the signal; 0 if no usable orbit */
static int sat_state(struct meas *m)
{
	double a[3], b[3], c, c2, unused, t = m->own;
	int i;

	if (m->sys == GLO) {
		const struct glorbit *g = &glo[m->id];

		if (!g->valid || g->health || fabs(wrap(t - g->tb, 86400)) > 2700)
			return 0;
		glo_pos(g, t, a, &c);
		t -= c;
		glo_pos(g, t, m->sat, &m->clk);
		glo_pos(g, t + 0.5, a, &c);
		glo_pos(g, t - 0.5, b, &c2);
		glo_pos(g, t - 1, m->before, &unused);
	} else {
		const struct orbit *o = &orb[m->sys][m->id];

		if (!o->valid || o->health || fabs(wrap(t - o->toe, WEEK)) > (m->sys == GAL ? 14400 : 7500))
			return 0;
		kepler_pos(m->sys, o, t, a, &c);
		t -= c;
		kepler_pos(m->sys, o, t, m->sat, &m->clk);
		kepler_pos(m->sys, o, t + 0.5, a, &c);
		kepler_pos(m->sys, o, t - 0.5, b, &c2);
		kepler_pos(m->sys, o, t - 1, m->before, &unused);
		m->clk -= o->tgd;
	}
	m->drift = c - c2;
	for (i = 0; i < 3; i++)
		m->vel[i] = a[i] - b[i];
	return 1;
}

/* geometry from x: modelled range without receiver clock, unit vector, elevation, azimuth */
static double model(const struct meas *m, const double *x, double *u, double *el, double *az, double tow)
{
	double tau = sqrt(pow(m->sat[0] - x[0], 2) + pow(m->sat[1] - x[1], 2) + pow(m->sat[2] - x[2], 2)) / C_LIGHT;
	double w = OMEGA_E * tau, q[3], r, la, lo, h, E[3][3], e[3], s, trop = 0, iono = 0;
	int i;

	q[0] = m->sat[0] * cos(w) + m->sat[1] * sin(w) - x[0];
	q[1] = -m->sat[0] * sin(w) + m->sat[1] * cos(w) - x[1];
	q[2] = m->sat[2] - x[2];
	r = sqrt(q[0] * q[0] + q[1] * q[1] + q[2] * q[2]);
	for (i = 0; i < 3; i++)
		u[i] = q[i] / r;
	to_geo(x, &la, &lo, &h);
	enu_axes(la, lo, E);
	for (i = 0; i < 3; i++)
		e[i] = E[i][0] * u[0] + E[i][1] * u[1] + E[i][2] * u[2];
	*el = asin(fmax(-1, fmin(1, e[2])));
	*az = atan2(e[0], e[1]);
	if (h > -1000 && h < 30000 && *el > 0) {
		/* troposphere: standard atmosphere, simple mapping; ionosphere: Klobuchar */
		double se = *el / M_PI, psi = 0.0137 / (se + 0.11) - 0.022, fi = la / M_PI + psi * cos(*az), li, fm, t, amp, per, f, hk = fmax(h, 0);

		s = sin(*el);
		trop = (2.312 * exp(-hk / 8000) + 0.1 * exp(-hk / 2500)) * 1.001 / sqrt(0.002001 + s * s);
		fi = fmax(-0.416, fmin(0.416, fi));
		li = lo / M_PI + psi * sin(*az) / cos(fi * M_PI);
		fm = fi + 0.064 * cos((li - 1.617) * M_PI);
		t = 43200 * li + tow;
		t -= 86400 * floor(t / 86400);
		amp = klob[0] + fm * (klob[1] + fm * (klob[2] + fm * klob[3]));
		per = fmax(72000, klob[4] + fm * (klob[5] + fm * (klob[6] + fm * klob[7])));
		f = 2 * M_PI * (t - 50400) / per;
		iono = 5e-9 + (fabs(f) < 1.57 ? fmax(amp, 0) * (1 - f * f / 2 + f * f * f * f / 24) : 0);
		iono *= (1 + 16 * pow(0.53 - se, 3)) * C_LIGHT * pow(F_L1 * m->lambda / C_LIGHT, 2);
	}
	return r - C_LIGHT * m->clk + trop + iono;
}

static double sigma(const struct meas *m, double el, int n)
{
	double noise = pow(10, (45 - fmin(m->snr, 45)) / 20.0) * 0.8 / sqrt(n);
	double s = 1.5 + noise + (n < 20 ? 2 : 0);

	return s * (m->sys == GLO ? 4 : 1) / fmax(sin(el), 0.1);
}

/*
 * How far the time of the other systems may be from GPS time, in metres. In all recordings
 * the difference was below 15 m, so few satellites of several systems are enough.
 */
static const double offset_sigma[NSYS] = { 0, 15, 15, 30 };

/* first position without any prior knowledge; skip = satellite to leave out, returns the misfit or -1 */
static double cold_try(double trx, double tow, int skip)
{
	double x[NX] = { 1, 1, 1 }, A[NX * NX], I[NX * NX], g[NX], res[MAXM], u[3], el, az;
	int it, i, j, k, n, drop[MAXM] = { 0 };
	double rms = 0;

	if (skip >= 0)
		drop[skip] = 1;
	for (it = 0; it < 25; it++) {
		double far = 0, worst = 0;
		int wi = -1;

		memset(A, 0, sizeof(A));
		memset(g, 0, sizeof(g));
		n = 0;
		for (i = 0; i < nms; i++) {
			struct meas *m = &ms[i];
			double h[NX] = { 0 }, w, r, rg;

			if (!m->orbit || drop[i])
				continue;
			rg = model(m, x, u, &el, &az, tow);
			if (it >= 8 && el < 8 * DEG)
				continue;
			r = C_LIGHT * (trx - m->tx) - rg - x[3] - (m->sys ? x[3 + m->sys] : 0);
			res[i] = r;
			for (k = 0; k < 3; k++)
				h[k] = -u[k];
			h[3] = 1;
			if (m->sys)
				h[3 + m->sys] = 1;
			w = it < 8 ? 1 : 1 / sigma(m, el, 1);
			w *= w;
			n++;
			for (j = 0; j < NX; j++) {
				g[j] += w * h[j] * r;
				for (k = 0; k < NX; k++)
					A[j * NX + k] += w * h[j] * h[k];
			}
			if (it > 8 && fabs(r) > worst) {
				worst = fabs(r);
				wi = i;
			}
			far += r * r;
		}
		if (n < 6)		/* two spare satellites, so a false one shows */
			return -1;
		if (wi >= 0 && worst > 60 && it % 3 == 0) {
			drop[wi] = 1;
			continue;
		}
		for (i = GAL; i < NSYS; i++) {
			double w = (it < 8 ? 25 : 1) / (offset_sigma[i] * offset_sigma[i]);

			A[(3 + i) * NX + 3 + i] += w;
			g[3 + i] -= w * x[3 + i];
		}
		if (invert(A, I, NX))
			return -1;
		{
			double step = 0;

			for (j = 0; j < NX; j++) {
				double d = 0;

				for (k = 0; k < NX; k++)
					d += I[j * NX + k] * g[k];
				x[j] += d;
				if (j < 3)
					step += d * d;
			}
			if (it > 18 && step > 1)
				return -1;
		}
	}
	{
		double la, lo, h;

		n = 0;
		for (i = 0; i < nms; i++)
			if (ms[i].orbit && !drop[i]) {
				rms += res[i] * res[i];
				n++;
			}
		to_geo(x, &la, &lo, &h);
		rms = sqrt(rms / n);
		if (rms > 40 || h < -1000 || h > 20000)
			return -1;
	}
	memset(&fix, 0, sizeof(fix));
	memcpy(fix.x, x, sizeof(x));
	fix.trx = trx;
	/* the uncertainty this geometry really gives, doubled: range errors last for many seconds */
	for (i = 0; i < NX; i++)
		for (k = 0; k < NX; k++)
			fix.P[i][k] = 4 * I[i * NX + k];
	fix.ok = 1;
	fix_since = now();
	return rms;
}

static int cold_start(double trx, double tow)
{
	double best = 15, rms;
	int i, pick = -1;

	if (cold_try(trx, tow, -1) >= 0)
		return 1;
	/* one false satellite can hide behind few others: see whether they agree without it */
	for (i = 0; i < nms; i++) {
		if (!ms[i].orbit)
			continue;
		rms = cold_try(trx, tow, i);
		if (rms >= 0 && rms < best) {
			best = rms;
			pick = i;
		}
	}
	fix.ok = 0;
	return pick >= 0 && cold_try(trx, tow, pick) >= 0;
}


/* velocity and receiver frequency error from the carrier rates */
static double distance(const double *a, const double *b)
{
	return sqrt(pow(a[0] - b[0], 2) + pow(a[1] - b[1], 2) + pow(a[2] - b[2], 2));
}

static void velocity(void)
{
	double A[16] = { 0 }, I[16], g[4] = { 0 }, v[MAXM], r[MAXM], u[3], el, az, mid;
	int i, j, k, n = 0;

	for (i = 0; i < nms; i++) {
		struct meas *m = &ms[i];

		if (!m->used)
			continue;
		model(m, fix.x, u, &el, &az, 0);
		if (m->phased)		/* the carrier gives the mean over the last second */
			r[i] = m->rate - distance(m->sat, fix.x) + distance(m->before, fix.x) + C_LIGHT * m->drift;
		else
			r[i] = m->rate - (u[0] * m->vel[0] + u[1] * m->vel[1] + u[2] * m->vel[2]) + C_LIGHT * m->drift;
		v[n++] = r[i];
	}
	if (n < 6)
		return;
	mid = median(v, n);
#ifdef DEBUG
	for (i = 0; i < nms; i++)
		if (ms[i].used)
			fprintf(stderr, "V %.0f %c%02d %d %.3f\n", fix.t, "GECR"[ms[i].sys], ms[i].id, ms[i].phased, r[i] - mid);
#endif
	for (n = i = 0; i < nms; i++) {
		struct meas *m = &ms[i];
		double h[4], w = m->phased ? 1 : 0.01;

		if (!m->used || fabs(r[i] - mid) > 100)
			continue;
		model(m, fix.x, u, &el, &az, 0);
		for (k = 0; k < 3; k++)
			h[k] = -u[k];
		h[3] = 1;
		n++;
		for (j = 0; j < 4; j++) {
			g[j] += w * h[j] * (r[i] - mid);
			for (k = 0; k < 4; k++)
				A[j * 4 + k] += w * h[j] * h[k];
		}
	}
	if (n < 6 || invert(A, I, 4))
		return;
	for (j = 0; j < 4; j++) {
		double d = 0;

		for (k = 0; k < 4; k++)
			d += I[j * 4 + k] * g[k];
		if (j < 3)
			fix.vel[j] = d;
		else
			fix.ferr = (d + mid) / C_LIGHT * 1e6;
	}
}

/*
 * Carrier smoothing; also carries the receive time from one second to the next.
 * The chip applies the oscillator correction (in Hz, right for the GPS band) unchanged to
 * every band, so the carrier of BeiDou and GLONASS runs off by the difference.
 */
static double applied_hz;	/* correction in use, reported by the chip */

static double band_error(const struct meas *m)
{
	double f = C_LIGHT / m->lambda;

	return applied_hz * (f - F_L1) / F_L1 * m->lambda;
}

static double smooth_ranges(double now_s, double guess)
{
	double d[MAXM], trx = guess;
	int i, n = 0;

	for (i = 0; i < nms; i++) {
		struct meas *m = &ms[i];
		struct track *t = &trk[m->sys][m->id];
		double dt = now_s - t->when, step = m->tx - t->tx, dp, dopp;

		m->phased = 0;
		m->range = 0;
		m->rate = -m->dop * m->lambda - band_error(m);
		if (!t->n || dt > 1.6 || dt <= 0 || fabs(step - dt) > 0.5)
			continue;
		dopp = -m->dop * step;
		dp = wrap(m->phase - t->phase, 65536);
		m->phased = m->lock >= 100 && t->lock >= 100 && fabs(dp - dopp) < 8;
		if (m->phased)
			m->rate = dp * m->lambda / step - band_error(m);
		m->range = m->rate * step;		/* change of the distance */
		if (m->lock >= 20)
			d[n++] = step + m->range / C_LIGHT;
	}
	if (n >= 4 && fix.trx) {
		trx = fix.trx + median(d, n);
	} else {
		memset(trk, 0, sizeof(trk));
	}
	for (i = 0; i < nms; i++) {
		struct meas *m = &ms[i];
		struct track *t = &trk[m->sys][m->id];
		double code = C_LIGHT * (trx - m->tx), pred = t->smooth + m->range;
		int most = !m->phased ? 15 : 100;

		if (t->n && m->range && fabs(code - pred) < 30 + 100.0 / t->n) {
			t->n = t->n < most ? t->n + 1 : most;
			t->smooth = pred + (code - pred) / t->n;
		} else {
			t->n = 1;
			t->smooth = code;
		}
		t->tx = m->tx;
		t->phase = m->phase;
		t->lock = m->lock;
		t->when = now_s;
		m->range = t->smooth;
	}
	return trx;
}

/* how the geometry spreads range errors; the offsets between the systems count as unknowns too */
static void dops(void)
{
	double A[NX * NX] = { 0 }, I[NX * NX], u[3], el, az, la, lo, h, E[3][3];
	int i, j, k;

	to_geo(fix.x, &la, &lo, &h);
	enu_axes(la, lo, E);
	fix.hdop = fix.vdop = fix.pdop = 99.99;
	for (i = 0; i < nms; i++) {
		double e[NX] = { 0 };

		if (!ms[i].used)
			continue;
		model(&ms[i], fix.x, u, &el, &az, 0);
		for (j = 0; j < 3; j++)
			e[j] = E[j][0] * u[0] + E[j][1] * u[1] + E[j][2] * u[2];
		e[3 + ms[i].sys] = 1;
		for (j = 0; j < NX; j++)
			for (k = 0; k < NX; k++)
				A[j * NX + k] += e[j] * e[k];
	}
	for (i = GAL; i < NSYS; i++)	/* for range errors of about 5 m */
		A[(3 + i) * (NX + 1)] += 25 / (offset_sigma[i] * offset_sigma[i]);
	if (invert(A, I, NX))
		return;
	fix.hdop = fmin(99.99, sqrt(I[0] + I[NX + 1]));
	fix.vdop = fmin(99.99, sqrt(I[2 * (NX + 1)]));
	fix.pdop = fmin(99.99, sqrt(I[0] + I[NX + 1] + I[2 * (NX + 1)]));
}

static void solve(double now_s)
{
	double t[MAXM], med, trx, u[3], speed, dt, inn[MAXM], c;
	int i, j, k, n = 0, used = 0, cand = 0;

	/* L1 only, one record per satellite, whole seconds settled against the others */
	for (i = j = 0; i < nms; i++) {
		for (k = 0; k < j; k++)
			if (ms[k].sys == ms[i].sys && ms[k].id == ms[i].id)
				break;
		if (ms[i].link || ms[i].snr < 18 || ms[i].lock < 1)
			continue;
		if (k < j) {
			if (ms[i].lock > ms[k].lock)
				ms[k] = ms[i];
			continue;
		}
		ms[j++] = ms[i];
	}
	nms = j;
	for (i = 0; i < nms; i++) {
		ms[i].tx = ms[i].own + (ms[i].sys == BDS ? 14 : 0);
		if (ms[i].sys != GLO)
			t[n++] = ms[i].tx;
	}
	if (n)
		med = median(t, n);
	else if (fix.ok)
		med = fix.trx + (now_s - fix.t) - 0.08;
	else
		goto lost;
	for (i = 0; i < nms; i++) {
		struct meas *m = &ms[i];

		if (m->sys == GLO)	/* Moscow day second to GPS week second, on the day of the others */
			m->tx = med + wrap(m->own - 10800 + leap - med, 86400);
		k = (int)lround(wrap(m->tx - med, WEEK));
		m->tx = med + wrap(m->tx - med, WEEK) - k;
		m->own -= k;
		m->orbit = sat_state(m);
	}
	trx = smooth_ranges(now_s, med + 0.08);
	fix.trx = trx;
	if (fix.ok && now_s - fix.t > 30)
		fix.ok = 0;
	if (!fix.ok && !cold_start(trx, med))
		goto lost;
	dt = fmin(30, fmax(0.5, now_s - fix.t));

	/* predict */
	speed = sqrt(fix.vel[0] * fix.vel[0] + fix.vel[1] * fix.vel[1] + fix.vel[2] * fix.vel[2]);
	fix.stationary = speed < 0.7 ? fix.stationary + 1 : 0;
	for (i = 0; i < 3; i++) {
		if (fix.stationary < 5)
			fix.x[i] += fix.vel[i] * dt;
		fix.P[i][i] += (fix.stationary < 5 ? 1.0 : 0.0004) * dt;
	}
	for (i = 4; i < NX; i++)
		fix.P[i][i] += 0.0025 * dt;
	/* the clock is free every second: start it at the median of what the satellites say */
	n = 0;
	for (i = 0; i < nms; i++) {
		struct meas *m = &ms[i];

		if (!m->orbit)
			continue;
		inn[i] = m->range - model(m, fix.x, u, &m->el, &m->az, med) - (m->sys ? fix.x[3 + m->sys] : 0);
		if (m->el > 8 * DEG)
			t[n++] = inn[i];
	}
	if (n < 4)
		goto lost;
	fix.x[3] = median(t, n);
	for (i = 0; i < NX; i++)
		fix.P[3][i] = fix.P[i][3] = 0;
	fix.P[3][3] = 900;
	/* update with one satellite at a time */
	for (i = 0; i < nms; i++) {
		struct meas *m = &ms[i];
		double h[NX] = { 0 }, ph[NX], s, v, r;

		if (!m->orbit)
			continue;
		v = m->range - model(m, fix.x, u, &m->el, &m->az, med) - fix.x[3] - (m->sys ? fix.x[3 + m->sys] : 0);
		if (m->el < 8 * DEG)
			continue;
		cand++;
		for (k = 0; k < 3; k++)
			h[k] = -u[k];
		h[3] = 1;
		if (m->sys)
			h[3 + m->sys] = 1;
		r = sigma(m, m->el, trk[m->sys][m->id].n);
		s = r * r;
		for (j = 0; j < NX; j++) {
			ph[j] = 0;
			for (k = 0; k < NX; k++)
				ph[j] += fix.P[j][k] * h[k];
		}
		for (j = 0; j < NX; j++)
			s += h[j] * ph[j];
		if (v * v > 16 * s)
			continue;
		m->used = 1;
		used++;
		for (j = 0; j < NX; j++)
			fix.x[j] += ph[j] / s * v;
		for (j = 0; j < NX; j++)
			for (k = 0; k < NX; k++)
				fix.P[j][k] -= ph[j] * ph[k] / s;
	}
	/* the ranges of one satellite err the same way for many seconds, so never trust the filter fully */
	for (i = 0; i < 3; i++)
		fix.P[i][i] = fmax(fix.P[i][i], 0.25);
	fix.used = used;
	fix.bad = used < 4 || used * 2 < cand ? fix.bad + 1 : 0;
	if (fix.bad > 4) {
		fix.ok = fix.bad = 0;
		memset(trk, 0, sizeof(trk));
		goto lost;
	}
	fix.t = now_s;
	c = trx - fix.x[3] / C_LIGHT;
	fix.tow = c - WEEK * floor(c / WEEK);
	velocity();
	dops();
	fix.sure = fix.hdop < 8;	/* a bad geometry can hide errors of 100 m */
	return;
lost:
	fix.used = fix.sure = 0;
}

/* ---- NMEA ---- */

static char nmea[8192];
static size_t nlen;
static double geoid;

static void sentence(const char *fmt, ...)
{
	char b[256];
	va_list ap;
	unsigned x = 0, i;

	va_start(ap, fmt);
	vsnprintf(b, sizeof(b), fmt, ap);
	va_end(ap);
	for (i = 0; b[i]; i++)
		x ^= (u8)b[i];
	if (nlen < sizeof(nmea) - 300)
		nlen += sprintf(nmea + nlen, "$%s*%02X\r\n", b, x);
}

static int nmea_id(const struct meas *m) { return m->sys == GLO ? (glo[m->id].valid ? 64 + glo[m->id].slot : 0) : m->id; }

static void write_nmea(void)
{
	static const char *talk[NSYS] = { "GP", "GA", "GB", "GL" };
	static const int sysid[NSYS] = { 1, 3, 4, 2 }, sig[NSYS] = { 1, 7, 1, 1 };
	int valid = fix.ok && fix.sure && fix.used >= 4, i, s, n, k;
	double la = 0, lo = 0, h = 0, E[3][3], ve = 0, vn = 0, kn, crs;
	char pos[80] = ",,,", tod[24] = "", date[16] = "", b[200];

	nlen = 0;
	if (valid) {
		double am, om, sec = fix.tow - leap;
		struct tm tm;
		time_t day;
		int ms10, week = gps_week;

		to_geo(fix.x, &la, &lo, &h);
		enu_axes(la, lo, E);
		ve = E[0][0] * fix.vel[0] + E[0][1] * fix.vel[1] + E[0][2] * fix.vel[2];
		vn = E[1][0] * fix.vel[0] + E[1][1] * fix.vel[1] + E[1][2] * fix.vel[2];
		if (fix.stationary >= 5)
			ve = vn = 0;
		am = fabs(la) / DEG;
		om = fabs(lo) / DEG;
		/* round to 1e-5 minutes first, so 59.999999 cannot print as 60 */
		{
			long a = lround(am * 6e6), o = lround(om * 6e6);

			snprintf(pos, sizeof(pos), "%02ld%08.5f,%c,%03ld%08.5f,%c", a / 6000000, a % 6000000 / 1e5, la < 0 ? 'S' : 'N',
				o / 6000000, o % 6000000 / 1e5, lo < 0 ? 'W' : 'E');
		}
		if (week >= 0) {
			if (fix.tow - gps_week_at < -WEEK / 2)
				week++;		/* the week rolled over since it was received */
			else if (fix.tow - gps_week_at > WEEK / 2)
				week--;
		}
		ms10 = (int)lround((sec - floor(sec)) * 1000);
		day = 315964800 + (time_t)(week < 0 ? 0 : week) * 604800 + (time_t)floor(sec) + ms10 / 1000;
		ms10 %= 1000;
		gmtime_r(&day, &tm);
		snprintf(tod, sizeof(tod), "%02d%02d%02d.%03d", tm.tm_hour, tm.tm_min, tm.tm_sec, ms10);
		if (week >= 0)
			snprintf(date, sizeof(date), "%02d%02d%02d", tm.tm_mday, (tm.tm_mon + 1) % 100, tm.tm_year % 100);
	}
	if (valid)
		sentence("GNGGA,%s,%s,1,%02d,%.2f,%.1f,M,%.1f,M,,", tod, pos, fix.used, fix.hdop, h - geoid, geoid);
	else
		sentence("GNGGA,,,,,,0,00,,,M,,M,,");
	for (s = 0; s < NSYS; s++) {
		n = snprintf(b, sizeof(b), "GNGSA,A,%d", valid ? 3 : 1);
		for (i = k = 0; i < nms && k < 12; i++)
			if (valid && ms[i].used && ms[i].sys == s) {
				n += snprintf(b + n, sizeof(b) - n, ",%02d", nmea_id(&ms[i]));
				k++;
			}
		for (; k < 12; k++)
			n += snprintf(b + n, sizeof(b) - n, ",");
		if (valid)
			sentence("%s,%.2f,%.2f,%.2f,%d", b, fix.pdop, fix.hdop, fix.vdop, sysid[s]);
		else
			sentence("%s,99.99,99.99,99.99,%d", b, sysid[s]);
	}
	for (s = 0; s < NSYS; s++) {
		int total = 0, done = 0;

		for (i = 0; i < nms; i++)
			total += ms[i].sys == s && nmea_id(&ms[i]);
		if (!total)
			continue;
		n = 0;
		for (i = 0; i < nms; i++) {
			struct meas *m = &ms[i];

			if (m->sys != s || !nmea_id(m))
				continue;
			if (done % 4 == 0)
				n = snprintf(b, sizeof(b), "%sGSV,%d,%d,%02d", talk[s], (total + 3) / 4, done / 4 + 1, total);
			if (valid && m->orbit && m->el > 0)
				n += snprintf(b + n, sizeof(b) - n, ",%02d,%02d,%03d,%02d", nmea_id(m), (int)(m->el / DEG + .5), (int)(fmod(m->az / DEG + 360.5, 360)), m->snr);
			else
				n += snprintf(b + n, sizeof(b) - n, ",%02d,,,%02d", nmea_id(m), m->snr);
			if (++done % 4 == 0 || done == total)
				sentence("%s,%d", b, sig[s]);
		}
	}
	kn = hypot(ve, vn) / 0.514444;
	crs = fmod(atan2(ve, vn) / DEG + 360, 360);
	if (valid)
		sentence("GNRMC,%s,A,%s,%.3f,%.2f,%s,,,A,V", tod, pos, kn, crs, date);
	else
		sentence("GNRMC,,V,,,,,,,,,,N,V");
	sentence("GNVTG,%.2f,T,,M,%.3f,N,%.3f,K,%c", crs, kn, kn * 1.852, valid ? 'A' : 'N');
}

/* ---- messages from the chip ---- */

static double epoch_start;
static void (*publish)(void);

static void remember_heard(void);

static void finish_epoch(double t)
{
	if (!epoch_start || t - epoch_start < 0.3)
		return;
	solve(epoch_start);
	remember_heard();
	write_nmea();
	publish();
	nms = 0;
	epoch_start = 0;
}

static void chip_message(double t, int link, int type, const u8 *p, int n)
{
	finish_epoch(t);
	if (type == 0x29 && n == 67) {
		if (!epoch_start)
			epoch_start = t;
		if (!link)
			add_meas(link, p);
	} else if (!link && type == 0x2b && n == 46 && !p[0] && !p[1] && p[2] >= 1 && p[2] <= 32) {
		gps_frame(p[2], p);
	} else if (!link && type == 0x4b && n == 47 && !p[0] && !p[1] && p[3] >= 6 && p[3] <= 58) {
		bds_frame(p[3], p);
	} else if (!link && type == 0x41 && n == 20 && !p[3] && p[0] >= 1 && p[0] <= 36) {
		gal_word(p[0], p);
	} else if (!link && type == 0x3b && n == 14 && !p[1] && p[0] >= 1 && p[0] <= 14) {
		glo_string(p[0], p);
	}
}

/* ---- link: aa f0 | escaped(length, type, fe, payload, sum) | aa 0f ---- */

struct parser { int esc, k; u8 b[4096]; unsigned good, bad; };

/* returns the length of a complete valid body in s->b, else 0 */
static int feed(struct parser *s, u8 c)
{
	if (s->esc) {
		int e = s->esc;

		s->esc = 0;
		if (e == 1) {
			int n = s->k, len, i;
			unsigned sum = 0;

			s->k = -1;
			if (c == 0xf0)
				s->k = 0;
			if (c != 0x0f || n < 6)
				return 0;
			len = le16(s->b) & 0xfff;
			if (len != n - 2) {
				s->bad++;
				return 0;
			}
			for (i = 0; i < len; i++)
				sum += s->b[i];
			if ((sum & 0xffff) != le16(s->b + len)) {
				s->bad++;
				return 0;
			}
			s->good++;
			return len;
		}
		c = c == 0xdf ? 0xaa : c == 0xe0 ? 0xde : c;
	} else if (c == 0xaa) {
		s->esc = 1;
		return 0;
	} else if (c == 0xde && s->k >= 0) {
		s->esc = 2;
		return 0;
	}
	if (s->k >= 0) {
		if (s->k == (int)sizeof(s->b))
			s->k = -1;
		else
			s->b[s->k++] = c;
	}
	return 0;
}

static struct parser par[2] = { { .k = -1 }, { .k = -1 } };
static pthread_mutex_t mx = PTHREAD_MUTEX_INITIALIZER;
static int fd[2] = { -1, -1 }, rec = -1;
static u32 rec_seq;
static size_t rec_total;
static volatile sig_atomic_t stop;
static volatile int started[2], acked[2], tick[2], temp, dead;
static volatile unsigned tick_ms[2];

static double now(void)
{
	struct timespec t;

	clock_gettime(CLOCK_MONOTONIC, &t);
	return t.tv_sec + t.tv_nsec / 1e9;
}

/* call with mx held */
static void record(double t, int link, int dir, const u8 *p, int n)
{
	struct { u64 ts; u32 seq; u8 link, dir; u16 len; } __attribute__((packed)) h = { t * 1e9, rec_seq++, link, dir, n };

	if (rec < 0)
		return;
	rec_total += n + sizeof(h);
	if (rec_total > 32u << 20 || write(rec, &h, sizeof(h)) != sizeof(h) || write(rec, p, n) != n) {
		close(rec);
		rec = -1;
	}
}

static void body(double t, int link, u8 *b, int len)
{
	int i, type = b[2], n = len - 4;
	u8 *p = b + 4;

	if (n < 0)
		return;
	if (type == 0x31 && n >= 1) {		/* the only two that are not scrambled */
		started[link] = 1;
		return;
	}
	if (type == 0x32 && n >= 2) {
		acked[link] = le16(p);
		return;
	}
	for (i = 0; i < n; i++) {
		u8 y = p[i] ^ 0xca;

		p[i] = y >> 3 | y << 5;
	}
	if (type == 0x42 && n >= 14 && !link && le16(p + 12)) {
		temp = le16(p + 12);
		applied_hz = (int32_t)(le16(p + 4) << 16 | le16(p + 6));
	}
	if (type == 0x4e && n >= 4) {
		tick_ms[link] = le16(p) << 16 | le16(p + 2);
		tick[link]++;
	}
	chip_message(t, link, type, p, n);
}

static void *reader(void *arg)
{
	int link = (int)(long)arg, i, n;
	static u8 buf[2][2048];
	u8 *r = buf[link];

	while (!stop) {
		n = read(fd[link], r, sizeof(buf[0]));
		if (n < 0 && errno == EINTR)
			continue;
		if (n < 0)
			break;
		if (!n) {
			usleep(1000);
			continue;
		}
		pthread_mutex_lock(&mx);
		record(now(), link, 0, r, n);
		for (i = 0; i < n; i++) {
			int len = feed(&par[link], r[i]);

			if (len)
				body(now(), link, par[link].b, len);
		}
		pthread_mutex_unlock(&mx);
	}
	if (!stop)
		dead = 1;
	return NULL;
}

/* builds the frame for the link in w, returns its length */
static int pack(int type, const u8 *p, int n, u8 *w)
{
	u8 b[1600];
	int i, k = 0, len = n + 4;
	unsigned s = 0;

	put16(b, len);
	b[2] = type;
	b[3] = 0xfe;
	if (n)
		memcpy(b + 4, p, n);
	for (i = 0; i < len; i++)
		s += b[i];
	put16(b + len, s);
	w[k++] = 0xaa;
	w[k++] = 0xf0;
	for (i = 0; i < len + 2; i++) {
		if (b[i] == 0xaa || b[i] == 0xde) {
			w[k++] = 0xde;
			w[k++] = b[i] == 0xaa ? 0xdf : 0xe0;
		} else {
			w[k++] = b[i];
		}
	}
	w[k++] = 0xaa;
	w[k++] = 0x0f;
	return k;
}

static int send_msg(int link, int type, const u8 *p, int n)
{
	u8 w[3300];
	int k = pack(type, p, n, w);

	if (rec >= 0) {
		pthread_mutex_lock(&mx);
		record(now(), link, 1, w, k);
		pthread_mutex_unlock(&mx);
	}
	return write(fd[link], w, k) == k ? 0 : -1;
}

static int wait_for(volatile int *v, int want, double secs)
{
	double end = now() + secs;

	while (*v != want) {
		if (now() > end || stop || dead)
			return -1;
		usleep(200);
	}
	return 0;
}

static u8 *load(const char *dir, const char *name, int want)
{
	char path[256];
	FILE *f;
	u8 *b = malloc(want + 1);

	snprintf(path, sizeof(path), "%s/%s", dir, name);
	f = fopen(path, "rb");
	if (!f || !b || (int)fread(b, 1, want + 1, f) != want) {
		fprintf(stderr, "opengnss: %s is missing or has the wrong size\n", path);
		exit(1);
	}
	fclose(f);
	return b;
}

static double line_hz[2] = { -0.61646, -0.45836 }, line_zero = 40591;

static void steer(int link, unsigned next)
{
	struct timespec ts;
	int i, t0 = temp ? temp : 40850;
	unsigned z;
	u8 p[25] = { 0 };

	put16(p, next >> 16);
	put16(p + 2, next);
	send_msg(link, 0x00, p, 4);
	/* frequency error of the oscillator around the present temperature */
	memset(p, 0, sizeof(p));
	p[0] = 1;
	for (i = 0; i < 3; i++) {
		int t = t0 + 200 * (i - 1), v = (int)lround(line_hz[link] * (t - line_zero));

		put16(p + 1 + 8 * i, t);
		put16(p + 5 + 8 * i, v >> 16);
		put16(p + 7 + 8 * i, v);
	}
	send_msg(link, 0x10, p, 25);
	memset(p, 0, sizeof(p));
	send_msg(link, 0x11, p, 11);
	clock_gettime(CLOCK_REALTIME, &ts);
	z = (unsigned)(((ts.tv_sec + leap - 315964800) % 604800) / 1.5);
	put16(p + 4, link ? 0x14af : 0x1bb4);
	put16(p + 10, z >> 16);
	put16(p + 12, z);
	send_msg(link, 0x01, p, 18);
}

/* ---- which satellites are up: coarse orbits, good for weeks ---- */

struct coarse {
	double t;		/* reference, GPS seconds; 0 = empty */
	double a, e, i, node, rate, w, m, n;	/* node: longitude at t, rate: over the ground */
	int code_id;		/* id the chip uses (GLONASS: frequency number + 8) */
};
static struct coarse coarse[NSYS][64];
static double rough_lat, rough_lon;
static int rough_known;
static const char *state_path;
static const u8 sys_code[NSYS] = { 0x01, 0x04, 0x20, 0x10 };

static double gps_now(void)
{
	time_t t = time(NULL);

	if (fix.ok && gps_week >= 0)
		return gps_week * WEEK + fix.tow;
	return t > 1767225600 ? t - 315964800.0 + leap : 0;	/* a clock before 2026 is not set */
}

static double near_time(double tow, double period, double ref) { return ref + wrap(tow - ref, period); }

static void update_coarse(void)
{
	double ref = gps_now();
	int s, i;

	if (!ref)
		return;
	for (s = 0; s < 3; s++)
		for (i = 1; i < 64; i++) {
			const struct orbit *o = &orb[s][i];
			struct coarse *c = &coarse[s][i];

			if (!o->valid)
				continue;
			c->t = near_time(o->toe, WEEK, ref);
			c->a = o->sqrta * o->sqrta;
			c->e = o->e;
			c->i = o->i0;
			c->node = remainder(o->omega0 - OMEGA_E * o->toe, 2 * M_PI);
			c->rate = o->omegadot - OMEGA_E;
			c->w = o->w;
			c->m = o->m0;
			c->n = sqrt(3.986004418e14 / (c->a * c->a * c->a)) + o->dn;
			c->code_id = i;
		}
	for (i = 1; i < 16; i++) {
		const struct glorbit *g = &glo[i];
		struct coarse *c;
		double vx, vy, vz, hx, hy, hz;

		if (!g->valid)
			continue;
		c = &coarse[GLO][g->slot];
		vx = g->v[0] - OMEGA_E * g->x[1];
		vy = g->v[1] + OMEGA_E * g->x[0];
		vz = g->v[2];
		hx = g->x[1] * vz - g->x[2] * vy;
		hy = g->x[2] * vx - g->x[0] * vz;
		hz = g->x[0] * vy - g->x[1] * vx;
		c->t = near_time(g->tb - 10800 + leap, 86400, ref);
		c->a = 25508e3;
		c->e = c->w = 0;
		c->i = acos(hz / sqrt(hx * hx + hy * hy + hz * hz));
		c->node = atan2(hx, -hy);
		c->m = atan2(g->x[2] / sin(c->i), g->x[0] * cos(c->node) + g->x[1] * sin(c->node));
		c->n = 2 * M_PI / 40544;
		c->rate = -OMEGA_E - 6.8e-9;
		c->code_id = i;
	}
}

/* elevation in degrees at the rough or known place, -99 without data */
static double coarse_elevation(const struct coarse *c, double t)
{
	double la, lo, h, x[3], r[3], d = 0, u, m, n, dt = t - c->t;
	int i;

	if (!c->t || fabs(dt) > 180 * 86400.0)
		return -99;
	if (fix.ok) {
		to_geo(fix.x, &la, &lo, &h);
	} else {
		la = rough_lat * DEG;
		lo = rough_lon * DEG;
	}
	m = c->m + c->n * dt;
	u = m + c->w + 2 * c->e * sin(m);
	n = c->node + c->rate * dt;
	x[0] = c->a * (cos(u) * cos(n) - sin(u) * cos(c->i) * sin(n));
	x[1] = c->a * (cos(u) * sin(n) + sin(u) * cos(c->i) * cos(n));
	x[2] = c->a * sin(u) * sin(c->i);
	r[0] = cos(la) * cos(lo);
	r[1] = cos(la) * sin(lo);
	r[2] = sin(la);
	for (h = 0, i = 0; i < 3; i++) {
		double q = x[i] - 6371e3 * r[i];

		h += q * r[i];
		d += q * q;
	}
	return asin(h / sqrt(d)) / DEG;
}

static void load_coarse(const char *path)
{
	FILE *f = path ? fopen(path, "r") : NULL;
	char l[400], k;

	if (!f)
		return;
	while (fgets(l, sizeof(l), f)) {
		struct coarse c = { 0 };
		int id, s;

		if (sscanf(l, "P %lf %lf", &rough_lat, &rough_lon) == 2) {
			rough_known = fabs(rough_lat) <= 90 && fabs(rough_lon) <= 180;
			continue;
		}
		if (sscanf(l, "%c %d %d %lf %lf %lf %lf %lf %lf %lf %lf %lf", &k, &id, &c.code_id, &c.t,
			   &c.a, &c.e, &c.i, &c.node, &c.rate, &c.w, &c.m, &c.n) != 12)
			continue;
		s = k == 'G' ? GPS : k == 'E' ? GAL : k == 'C' ? BDS : k == 'R' ? GLO : -1;
		if (s < 0 || id < 1 || id > 63 || c.code_id < 1 || c.code_id > 63 || c.a < 2e7 || c.a > 5e7 || c.e < 0 || c.e > 0.1)
			continue;
		if (c.t > coarse[s][id].t)
			coarse[s][id] = c;
	}
	fclose(f);
}

/* the place is stored in whole degrees only */
static void save_coarse(void)
{
	double la, lo, h;
	char tmp[300];
	FILE *f;
	int s, i, ok;

	if (!state_path || !fix.ok)
		return;
	to_geo(fix.x, &la, &lo, &h);
	snprintf(tmp, sizeof(tmp), "%s.new", state_path);
	f = fopen(tmp, "w");
	if (!f)
		return;
	fchmod(fileno(f), 0600);
	fprintf(f, "P %.0f %.0f\n", la / DEG, lo / DEG);
	for (s = 0; s < NSYS; s++)
		for (i = 1; i < 64; i++) {
			const struct coarse *c = &coarse[s][i];

			if (c->t)
				fprintf(f, "%c %d %d %.0f %.1f %.6f %.7f %.7f %.9e %.7f %.7f %.10e\n", "GECR"[s], i, c->code_id, c->t,
					c->a, c->e, c->i, c->node, c->rate, c->w, c->m, c->n);
		}
	ok = !ferror(f);
	if (fclose(f) || !ok || rename(tmp, state_path))
		unlink(tmp);
}

/* satellites heard in the last second come first, so the chip keeps them */
static struct { u8 id, code; } heard[CHIP_LIST_MAX];
static int nheard, timed, seconds;

static void remember_heard(void)
{
	int i, locked = 0;

	nheard = 0;
	for (i = 0; i < nms && nheard < CHIP_LIST_MAX; i++) {
		heard[nheard].id = ms[i].id;
		heard[nheard++].code = sys_code[ms[i].sys];
		locked += ms[i].lock >= 20;
	}
	timed = locked >= 4 ? timed + 1 : timed;
	if (++seconds % 30 == 0)
		update_coarse();
}

static int list_add(u8 *p, int n, int id, int code)
{
	int i;

	for (i = 0; i < n; i++)
		if (p[2 + 2 * i] == id && p[3 + 2 * i] == code)
			return n;
	if (n == CHIP_LIST_MAX)
		return n;
	p[2 + 2 * n] = id;
	p[3 + 2 * n] = code;
	return n + 1;
}

struct up { double el; u8 id, code; };
static int cmpup(const void *a, const void *b) { double d = ((const struct up *)b)->el - ((const struct up *)a)->el; return (d > 0) - (d < 0); }

static int make_list(int link, u8 *p)
{
	struct up up[NSYS * 64];
	int i, s, n = 0, k = 0;
	/* wrong clock or place: without a position, every other half minute is searched blindly */
	int predict = fix.ok || (rough_known && (seconds < 60 || seconds / 30 % 2));
	double t = gps_now();

	for (i = 0; i < nheard; i++)
		if (!link || heard[i].code != 0x10)
			n = list_add(p, n, heard[i].id, heard[i].code);
	for (s = 0; s < NSYS && t && predict; s++) {
		/* Galileo joins once the others are running, as with the vendor's program */
		if ((s == GAL && timed < 5) || (s == GLO && link))
			continue;
		for (i = 1; i < 64; i++) {
			double el = coarse_elevation(&coarse[s][i], t);

			if (el > 3 && !(s == BDS && i < 6))
				up[k++] = (struct up){ el, coarse[s][i].code_id, sys_code[s] };
		}
	}
	qsort(up, k, sizeof(up[0]), cmpup);
	for (i = 0; i < k; i++)
		n = list_add(p, n, up[i].id, up[i].code);
	/*
	 * Then everything else, the systems taking turns. All of them do not fit: unpredicted
	 * Galileo waits for the first position and then gets every other half minute.
	 */
	for (i = 1; i <= 46; i++) {
		if (i <= 32)
			n = list_add(p, n, i, 0x01);
		if (i <= 14 && !link)
			n = list_add(p, n, i, 0x10);
		if (i >= 6)
			n = list_add(p, n, 52 - i, 0x20);
		if (i <= 36 && fix.ok && seconds / 30 % 2)
			n = list_add(p, n, i, 0x04);
	}
	p[0] = 1;
	p[1] = n;
	return n;
}

static void search_list(int link)
{
	static const u8 zero[2];
	u8 p[2 + 2 * CHIP_LIST_MAX];
	int n;

	pthread_mutex_lock(&mx);
	n = make_list(link, p);
	pthread_mutex_unlock(&mx);
	send_msg(link, 0x03, zero, 2);
	send_msg(link, 0x03, p, 2 + 2 * n);
}

static int boot_chip(const char *dir)
{
	static const u8 go[2] = { 0x29 };
	int link, i, j;
	pthread_t th;

	for (link = 0; link < 2; link++) {
		/* the 1.8 V rail may still be rising: the driver then answers "busy" */
		for (i = 0; i < 5; i++) {
			fd[link] = open(link ? "/dev/gpsdl1" : "/dev/gpsdl0", O_RDWR | O_CLOEXEC);
			if (fd[link] >= 0)
				break;
			usleep(400000);
		}
		if (fd[link] < 0) {
			perror("opengnss: /dev/gpsdl");
			return -1;
		}
	}
	ioctl(fd[0], 11, 0);
	ioctl(fd[0], 10, 0);
	for (link = 0; link < 2; link++)
		if (pthread_create(&th, NULL, reader, (void *)(long)link))
			return -1;
	for (link = 1; link >= 0; link--) {
		int size = chip_code[link].size, off = 0, idx = 0, n, half = 0;
		u8 *code = load(dir, chip_code[link].name, size), p[1500], w[3300];

		send_msg(link, 0x08, chip_start[link], sizeof(chip_start[link]));
		if (wait_for(&started[link], 1, 1)) {
			fprintf(stderr, "opengnss: link %d does not answer\n", link);
			return -1;
		}
		while (off < size) {
			n = size - off < 1400 ? size - off : 1400;
			put16(p, ++idx);
			memcpy(p + 2, code + off, n);
			if (half)
				half = 0;
			else
				half = n > 700 && pack(0x0c, p, n + 2, w) > CHIP_FRAME_MAX;
			if (n > 700 && (half || off % 1400))
				n = 700;
			if (send_msg(link, 0x0c, p, n + 2) || wait_for(&acked[link], idx, 1)) {
				fprintf(stderr, "opengnss: link %d: code fragment %d not confirmed\n", link, idx);
				return -1;
			}
			off += n;
		}
		free(code);
	}
	pthread_mutex_lock(&mx);	/* nothing before the start counts */
	nms = 0;
	epoch_start = 0;
	pthread_mutex_unlock(&mx);
	usleep(90000);
	for (link = 0; link < 2; link++)
		for (j = 0; j < (int)(sizeof(chip_setup) / sizeof(chip_setup[0])); j++)
			if (chip_setup[j].links & (1 << link))
				send_msg(link, 0x05, chip_setup[j].data, chip_setup[j].len);
	steer(0, 1019);
	steer(1, 1019);
	usleep(50000);
	for (link = 0; link < 2; link++) {
		static const u8 a[4] = { 0x10, 0, 0x10, 0 }, b[2] = { 0x18 };
		u8 mask[32];

		memset(mask, 0xff, sizeof(mask));
		mask[31] = 0x3f;
		search_list(link);
		send_msg(link, 0x04, mask, link ? 28 : 32);
		send_msg(link, 0x08, a, 4);
		send_msg(link, 0x1c, NULL, 0);
		send_msg(link, 0x05, go, 2);
		if (!link)
			send_msg(link, 0x08, b, 2);
	}
	return 0;
}

static const char *serve;

static void publish_file(void)
{
	static double logged;
	char tmp[300];
	int f;

	if (!serve)
		return;
	snprintf(tmp, sizeof(tmp), "%s.new", serve);
	f = open(tmp, O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC, 0600);
	if (f >= 0) {
		int ok = write(f, nmea, nlen) == (ssize_t)nlen;

		close(f);
		if (!ok || rename(tmp, serve))
			unlink(tmp);
	}
	if (now() - logged > 60) {	/* no position in the log */
		logged = now();
		fprintf(stderr, "opengnss: %d satellites heard, %d used, %s, oscillator %.3f ppm off at %d\n",
			nms, fix.used, fix.ok && fix.sure ? "position valid" : "no position", fix.ferr, temp);
	}
}

static void publish_stdout(void) { fwrite(nmea, 1, nlen, stdout); }

static int replay(const char *path)
{
	struct { u64 ts; u32 seq; u8 link, dir; u16 len; } __attribute__((packed)) h;
	static u8 b[65536];
	FILE *f = fopen(path, "rb");
	int i;

	if (!f) {
		perror(path);
		return 1;
	}
	publish = publish_stdout;
	while (fread(&h, sizeof(h), 1, f) == 1 && fread(b, 1, h.len, f) == h.len) {
		if (h.dir || h.link > 1)
			continue;
		for (i = 0; i < h.len; i++) {
			int len = feed(&par[h.link], b[i]);

			if (len)
				body(h.ts / 1e9, h.link, par[h.link].b, len);
		}
	}
	finish_epoch(1e18);
	fprintf(stderr, "speed %.2f m/s, frequency error %.4f ppm\n", sqrt(fix.vel[0] * fix.vel[0] + fix.vel[1] * fix.vel[1] + fix.vel[2] * fix.vel[2]), fix.ferr);
	fprintf(stderr, "messages: %u and %u valid, %u and %u damaged\n", par[0].good, par[1].good, par[0].bad, par[1].bad);
	fclose(f);
	return 0;
}

static int state_fresh(void)
{
	struct stat st;

	return state_path && !stat(state_path, &st) && labs((long)(time(NULL) - st.st_mtime)) < 86400 && rough_known;
}

static void on_signal(int s) { (void)s; stop = 1; }

int main(int argc, char **argv)
{
	const char *dir = "/opt/fg360-gnss/chip", *rec_path = NULL;
	double limit = 0, start = now(), saved = 0;
	int i, link, seen[2], silent = 0, first = 1;

	for (i = 1; i + 1 < argc; i += 2) {
		if (!strcmp(argv[i], "--serve"))
			serve = argv[i + 1];
		else if (!strcmp(argv[i], "--fw"))
			dir = argv[i + 1];
		else if (!strcmp(argv[i], "--record"))
			rec_path = argv[i + 1];
		else if (!strcmp(argv[i], "--seconds"))
			limit = atof(argv[i + 1]);
		else if (!strcmp(argv[i], "--almanac"))
			load_coarse(argv[i + 1]);
		else if (!strcmp(argv[i], "--state"))
			state_path = argv[i + 1];
		else if (!strcmp(argv[i], "--geoid"))
			geoid = atof(argv[i + 1]);
		else if (!strcmp(argv[i], "--line")) {
			if (sscanf(argv[i + 1], "%lf,%lf", &line_hz[0], &line_zero) != 2)
				goto usage;
			line_hz[1] = line_hz[0] * 1176.45e6 / F_L1;
		} else if (!strcmp(argv[i], "--replay"))
			return replay(argv[i + 1]);
		else
			goto usage;
	}
	if (i < argc || !serve)
		goto usage;
	signal(SIGTERM, on_signal);
	signal(SIGINT, on_signal);
	signal(SIGPIPE, SIG_IGN);
	publish = publish_file;
	load_coarse(state_path);
	if (rec_path)
		rec = open(rec_path, O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC, 0600);
	if (boot_chip(dir))
		return 1;
	seen[0] = tick[0];
	seen[1] = tick[1];
	while (!stop && !dead && (!limit || now() - start < limit)) {
		static const u8 go[2] = { 0x29 }, a[4] = { 0x10, 0, 0x10, 0 };
		double end = now() + 1.5;

		while (!stop && !dead && (tick[0] == seen[0] || tick[1] == seen[1]) && now() < end)
			usleep(2000);
		silent = tick[0] == seen[0] ? silent + 1 : 0;
		if (silent > 5) {
			fprintf(stderr, "opengnss: the chip went silent\n");
			return 1;
		}
		seen[0] = tick[0];
		seen[1] = tick[1];
		usleep(12000);
		for (link = 0; link < 2; link++)
			steer(link, tick_ms[link] + 1000);
		usleep(50000);
		for (link = 0; link < 2; link++) {
			search_list(link);
			if (first)
				send_msg(link, 0x08, a, 4);
			send_msg(link, 0x1c, NULL, 0);
			send_msg(link, 0x05, go, 2);
		}
		first = 0;
		pthread_mutex_lock(&mx);
		finish_epoch(now());
		/* one write to flash per day at most */
		if (fix.ok && now() - fix_since > 180 && (!saved || now() - saved > 86400)) {
			saved = now();
			update_coarse();
			if (!state_fresh())
				save_coarse();
		}
		pthread_mutex_unlock(&mx);
	}
	if (serve)
		unlink(serve);
	if (dead)
		fprintf(stderr, "opengnss: reading from the chip failed\n");
	fprintf(stderr, "opengnss: stopped, %u and %u messages, %u and %u damaged\n", par[0].good, par[1].good, par[0].bad, par[1].bad);
	fflush(stderr);
	_exit(dead ? 1 : 0);	/* the readers may sit in a blocking read */
usage:
	fprintf(stderr, "usage: opengnss --serve <file> [--fw <dir>] [--record <file>] [--seconds <n>] [--state <file>] [--almanac <file>] [--geoid <m>] [--line <hz>,<zero>] | --replay <recording>\n");
	return 2;
}
