"""Run the GNSS link recorder's buffer code (kernel-port/gnss/tap.patch) and its decoder on the build host."""
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

GNSS = Path(__file__).resolve().parent.parent / 'kernel-port/gnss'
HEADERS = ('ktime', 'miscdevice', 'module', 'mutex', 'spinlock', 'uaccess', 'vmalloc', 'wait', 'types', 'fs')
KERNEL = r'''
#pragma once
#include <errno.h>
#include <fcntl.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/types.h>
typedef uint8_t u8; typedef uint16_t u16; typedef uint32_t u32; typedef uint64_t u64;
typedef uint16_t __le16; typedef uint32_t __le32; typedef uint64_t __le64;
#define __packed __attribute__((packed))
#define __user
#define cpu_to_le16(x) (x)
#define cpu_to_le32(x) (x)
#define cpu_to_le64(x) (x)
#define le16_to_cpu(x) (x)
#define READ_ONCE(x) (x)
#define WRITE_ONCE(x, v) ((x) = (v))
#define min_t(t, a, b) ((t)(a) < (t)(b) ? (t)(a) : (t)(b))
#define min3(a, b, c) min_t(size_t, min_t(size_t, a, b), c)
#define DEFINE_SPINLOCK(x) int x
#define DEFINE_MUTEX(x) int x
#define DECLARE_WAIT_QUEUE_HEAD(x) int x
#define spin_lock_irqsave(l, f) ((void)(l), (f) = 0)
#define spin_unlock_irqrestore(l, f) ((void)(l), (void)(f))
#define mutex_lock_interruptible(l) ((void)(l), 0)
#define mutex_unlock(l) ((void)(l))
#define wake_up_interruptible(q) ((void)(q))
/* A wait either gets new data from the test or is interrupted. */
static int feed(void);
#define wait_event_interruptible(q, c) ((void)(q), feed() && (c) ? 0 : -EINTR)
#define ERESTARTSYS 512
typedef struct { int v; } atomic_t;
#define ATOMIC_INIT(x) { x }
static int atomic_cmpxchg(atomic_t *a, int o, int n) { int v = a->v; if (v == o) a->v = n; return v; }
#define atomic_set(a, x) ((a)->v = (x))
static u64 now;
#define ktime_get_ns() (now += 1000)
#define vmalloc malloc
#define vfree free
#define copy_to_user(d, s, n) (memcpy(d, s, n), 0)
#define THIS_MODULE 0
#define MISC_DYNAMIC_MINOR 255
struct inode { int x; };
struct file { int f_flags; };
struct file_operations { int owner; int (*open)(struct inode *, struct file *);
    ssize_t (*read)(struct file *, char *, size_t, loff_t *); int (*release)(struct inode *, struct file *); };
struct miscdevice { int minor; const char *name; const struct file_operations *fops; int mode; };
#define misc_register(m) ((void)(m), 0)
#define misc_deregister(m) ((void)(m))
'''
MAIN = r'''
#include "gps_dl_tap.c"
#include <assert.h>
static u8 data[60000];
static u32 sent, late;
static int feed(void) { if (!late) return 0; late--; gps_dl_tap_record(0, 0, "late", 4); return 1; }
static size_t payload(int link, u32 n) { return (n * 7919u + link * 31u) % 60000u + 1; }
static void send(int link, u32 n) { size_t i, l = payload(link, n); for (i = 0; i < l; i++) data[i] = n + i + link; gps_dl_tap_record(link, n & 1, data, l); }
int main(int argc, char **argv)
{
    static char buf[70000];
    struct file f = { O_NONBLOCK }, wait = { 0 };
    size_t chunk = atoi(argv[1]);
    FILE *out = fopen(argv[2], "wb");
    ssize_t n;
    u32 i;

    gps_dl_tap_record(0, 0, "x", 1); /* before init: ignored */
    assert(gps_tap_open(0, &f) == -ENODEV);
    assert(!gps_dl_tap_init() && !gps_dl_tap_init());
    assert(!gps_tap_open(0, &f) && gps_tap_open(0, &f) == -EBUSY);
    assert(gps_tap_read(&f, buf, chunk, 0) == -EAGAIN);
    assert(gps_tap_read(&wait, buf, chunk, 0) == -ERESTARTSYS);
    /* several times around the 4 MiB ring, always partly filled */
    for (i = 0; i < 1200; i++) {
        send(0, i); send(1, i);
        while (i % 5 == 4 && (n = gps_tap_read(&f, buf, chunk, 0)) > 0) fwrite(buf, 1, n, out);
    }
    /* overflow without a reader: whole records are lost, the rest stays intact */
    for (; i < 1500; i++) send(0, i);
    while ((n = gps_tap_read(&f, buf, chunk, 0)) > 0) fwrite(buf, 1, n, out);
    assert(n == -EAGAIN);
    gps_dl_tap_ioctl(1, 18, 0x1234);
    /* a blocking read waits for data and never reports end of file */
    late = 3;
    for (i = 0; i < 24 + 60; i += n) { n = gps_tap_read(&wait, buf, chunk < 5 ? chunk : 5, 0); assert(n > 0); fwrite(buf, 1, n, out); }
    fclose(out);
    /* a reader that stops inside a record: the next one starts at a header */
    gps_dl_tap_record(0, 0, "abcdef", 6); gps_dl_tap_record(0, 1, "next", 4);
    assert(gps_tap_read(&f, buf, 18, 0) == 18 && !gps_tap_release(0, &f) && !gps_tap_open(0, &f));
    for (i = 0; i < 20; i += n) { n = gps_tap_read(&f, buf + i, sizeof(buf) - i, 0); assert(n > 0); }
    assert(i == 20 && buf[13] == 1 && !memcmp(buf + 16, "next", 4));
    gps_dl_tap_exit(); assert(tap_ready); gps_dl_tap_exit(); assert(!tap_ready); gps_dl_tap_exit();
    gps_dl_tap_record(0, 0, "x", 1);
    return 0;
}
'''


class Tap(unittest.TestCase):
    def test_records_survive_wrapping_and_short_reads(self):
        with tempfile.TemporaryDirectory() as tmp:
            tmp = Path(tmp)
            patch = (GNSS / 'tap.patch').read_text().split('--- /dev/null\n')[1:]
            self.assertEqual(len(patch), 2)
            for part in patch:
                name, hunk, *lines = part.splitlines()
                self.assertEqual(hunk, '@@ -0,0 +1,%d @@' % len(lines))
                self.assertTrue(all(line.startswith('+') for line in lines))
                (tmp / name.rsplit('/', 1)[1]).write_text(''.join(line[1:] + '\n' for line in lines))
            self.assertNotIn('EXPORT_SYMBOL', (tmp / 'gps_dl_tap.c').read_text())
            (tmp / 'linux').mkdir()
            for name in HEADERS:
                (tmp / 'linux' / (name + '.h')).write_text('#include "../kernel.h"\n')
            (tmp / 'kernel.h').write_text(KERNEL)
            (tmp / 'main.c').write_text(MAIN)
            subprocess.run(['gcc', '-D_GNU_SOURCE', '-Wall', '-Werror', '-Wno-unused-variable', '-Wno-unused-but-set-variable',
                            '-I', tmp, '-o', tmp / 'tap', tmp / 'main.c'], check=True)
            sys.path.insert(0, str(GNSS))
            self.addCleanup(sys.path.remove, str(GNSS))
            import tapdecode
            for chunk in (7, 4096, 65536):
                recording = tmp / ('%d.tap' % chunk)
                subprocess.run([tmp / 'tap', str(chunk), recording], check=True)
                records = list(tapdecode.records(recording))
                self.assertEqual(sum(16 + len(r[4]) for r in records), recording.stat().st_size)
                seqs = {link: [r[1] for r in records if r[2] == link] for link in (0, 1)}
                self.assertEqual(seqs[0][:1200], list(range(1200)))
                self.assertEqual(seqs[1], list(range(1201)))
                self.assertEqual(seqs[0], sorted(set(seqs[0])))
                self.assertLess(len(seqs[0]), 1503)  # the overflow lost some, and the gap shows it
                for _, seq, link, direction, payload in records:
                    if seq < 1200:
                        self.assertEqual((direction, len(payload)), (seq & 1, (seq * 7919 + link * 31) % 60000 + 1))
                        self.assertEqual(payload[:300], bytes((seq + i + link) & 255 for i in range(len(payload[:300]))))
                        self.assertEqual(payload[-1], (seq + len(payload) - 1 + link) & 255)
                self.assertEqual([r[4] for r in records[-4:]].count(b'late'), 3)
                lost = tapdecode.lost(records)
                self.assertEqual(lost, {0: 1503 - len(seqs[0])})


if __name__ == '__main__':
    unittest.main()
