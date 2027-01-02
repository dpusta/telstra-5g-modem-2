"""The automatic download limit against a simulated mobile link, tc and ip."""
import json
import os
from pathlib import Path
import shutil
import statistics
import subprocess
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
FILES = ROOT / 'openwrt612/files'

# tc and ip with their state in one JSON file; prints like the router's tc
NET = r'''#!%s
import json, os, pathlib, sys
d = pathlib.Path(os.environ['SIM']); db = json.load(open(d/'net.json')); a = sys.argv[1:]; rc = 0
tool = pathlib.Path(sys.argv[0]).name; line = ' '.join(a)
dev = a[a.index('dev') + 1] if 'dev' in a else ''
def need(ok):
    if not ok: sys.exit(2)
if tool == 'ip':
    if line.startswith('link add'): (d/'net'/a[2]).mkdir(); db['root'][a[2]] = ''
    elif line.startswith('link del'): (d/'net'/a[2]).rmdir(); db['root'].pop(a[2])
    elif line.startswith('link set'): need((d/'net'/a[2]).exists())
    else: sys.exit(9)
elif line.startswith('qdisc show'):
    if db['root'].get(dev): print('qdisc cake 8002: root refcnt 2 bandwidth ' + db['root'][dev])
    if dev in db['ingress']: print('qdisc ingress ffff: parent ffff:fff1 ----------------')
elif line.startswith('qdisc replace'):
    need(dev in db['root'])
    db['root'][dev] = a[a.index('bandwidth') + 1]; (d/'limit').write_text(db['root'][dev][:-4])
elif line.startswith('qdisc add') and a[-1] == 'ingress': need(dev not in db['ingress']); db['ingress'][dev] = []
elif line.startswith('qdisc del') and a[-1] == 'ingress': del db['ingress'][dev]
elif line.startswith('filter show'):
    for pref, to in db['ingress'].get(dev, []):
        print(f'filter protocol all pref {pref} matchall chain 0 handle 0x1 \n\taction order 1: mirred (Egress Redirect to device {to}) stolen')
elif line.startswith('filter add'): need(dev in db['ingress'] and a[-1] in db['root']); db['ingress'][dev].append([a[a.index('pref') + 1], a[-1]])
elif line.startswith('filter del'): db['ingress'][dev] = [f for f in db['ingress'][dev] if f[0] != a[a.index('pref') + 1]]
else: sys.exit(9)
json.dump(db, open(d/'net.json', 'w'))
''' % sys.executable

# 5 pings a second over a link with a queue; downloads take what the limit allows
FPING = r'''#!%s
import array, fcntl, os, pathlib, sys, termios, time
d = pathlib.Path(os.environ['SIM']); phases = eval((d/'world').read_text()); now = 1800000000.0; queue = total = 0
out = open(d/'log', 'w')
def follow():		# waits until the last line has been read, also on a slow machine
    for _ in range(2000):
        time.sleep(.003); n = array.array('i', [0])
        try: fcntl.ioctl(1, termios.FIONREAD, n)
        except OSError: return
        if not n[0]: return
for seconds, link, wanted in phases:		# Mbit/s
    for _ in range(seconds * 5):
        limit = int((d/'limit').read_text()) / 1000; rate = min(wanted, limit, link * 1.5)
        queue = min(max(0, queue + (rate - link) * .2), link * .4); got = min(rate, link) if queue == 0 else link
        total += got * 1e6 / 8 * .2; now += .2; ping = 20 + queue / link * 1000
        (d/'net/ccmni1/statistics/rx_bytes.new').write_text(str(int(total)))
        os.replace(d/'net/ccmni1/statistics/rx_bytes.new', d/'net/ccmni1/statistics/rx_bytes')
        print(f'[{now:.5f}] 1.1.1.1 : [0], 20 bytes, {ping:.1f} ms (20 avg, 0%% loss)', flush=True)
        print(now, ping, got, limit, file=out); follow()
out.close(); (d/'done').touch(); time.sleep(30)
''' % sys.executable


class Autorate(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.d = d = Path(tmp.name)
        for p in ('bin', 'net/ccmni1/statistics', 'net/ccmni2/statistics', 'run'):
            (d/p).mkdir(parents=True)
        (d/'net/ccmni1/statistics/rx_bytes').write_text('0')
        (d/'limit').write_text('0')
        self.net(dict(root={}, ingress={}))
        self.tool('ip', NET)
        self.tool('net', NET)	# a change of the limit is the one call that has to be quick
        self.tool('tc', '''#!/bin/sh
case "$1 $2" in 'qdisc change') r=${8%kbit}; echo $r > "$SIM/limit.new" && mv "$SIM/limit.new" "$SIM/limit";; *) exec net "$@";; esac
''')
        if not shutil.which('pgrep'):
            self.tool('pgrep', '''#!/bin/sh
for s in /proc/[0-9]*/stat; do read -r l < $s && set -- $1 $2 ${l##*)} && [ "$4" = "$2" ] && echo $s | tr -dc '0-9\n'; done 2>/dev/null
''')
        self.tool('fping', FPING)
        self.tool('uci', '#!/bin/sh\ncase "$*" in *wan.autorate) cat "$SIM/on";; *autorate_max) cat "$SIM/max" 2>/dev/null;; '
                         '"set network.wan.autorate="*) echo "${2#*=}" > "$SIM/on";; esac\n')
        self.tool('ubus', '#!/bin/sh\n')
        self.tool('jsonfilter', '#!/bin/sh\necho ccmni1\n')
        self.tool('logger', '#!/bin/sh\necho "$3" >> "$SIM/messages"\n')
        self.tool('ping', '#!/bin/sh\n')
        self.tool('init', '#!/bin/sh\necho "$1" >> "$SIM/init"\n')
        if not shutil.which('timeout'):
            self.tool('timeout', '#!/bin/sh\nshift; exec "$@"\n')
        if Path(shutil.which('awk')).resolve().name == 'mawk':		# it reads in large blocks otherwise
            self.tool('awk', '#!/bin/sh\nexec mawk -W interactive "$@"\n')
        (d/'on').write_text('1')
        src = (FILES/'usr/sbin/telstra-autorate').read_text()
        for a, b in [('/sys/class/net', str(d/'net')), ('/tmp/telstra', str(d/'run')), ('/etc/init.d/telstra-autorate', 'init'),
                     ('/usr/libexec/telstra/health.sh', str(FILES/'usr/libexec/telstra/health.sh'))]:
            self.assertIn(a, src)
            src = src.replace(a, b)
        (d/'autorate').write_text(src)
        self.env = {**os.environ, 'PATH': f'{d}/bin:' + os.environ['PATH'], 'SIM': str(d)}

    def tool(self, name, text):
        (self.d/'bin'/name).write_text(text)
        (self.d/'bin'/name).chmod(0o755)

    def net(self, db=None):
        if db is not None:
            (self.d/'net.json').write_text(json.dumps(db))
        return json.loads((self.d/'net.json').read_text())

    def cmd(self, *args):
        r = subprocess.run(['sh', './autorate', *args], cwd=self.d, env=self.env, text=True, capture_output=True, timeout=30)
        self.assertEqual((r.returncode, r.stderr), (0, ''))
        return r.stdout

    def run_link(self, *phases, until='done'):
        """Runs the service over (seconds, link speed, wanted speed). Returns per phase the lists of ping, speed and limit."""
        (self.d/'world').write_text(repr(phases))
        (self.d/'done').unlink(missing_ok=True)
        p = subprocess.Popen(['sh', './autorate'], cwd=self.d, env=self.env, stderr=subprocess.PIPE, text=True)
        try:
            for _ in range(600):
                if (self.d/until).exists() or p.poll() is not None:
                    break
                try:
                    p.wait(.1)
                except subprocess.TimeoutExpired:
                    pass
            self.assertTrue((self.d/until).exists(), 'did not finish')
        finally:
            p.terminate()
            err = p.communicate(timeout=5)[1]
        self.assertEqual(err, '')
        rows = [list(map(float, l.split())) for l in (self.d/'log').read_text().splitlines()] if until == 'done' else []
        out = []
        for seconds, *_ in phases:
            part, rows = rows[:seconds * 5], rows[seconds * 5:]
            out.append([list(c) for c in zip(*part)][1:])
        return out

    def test_slow_link(self):
        ping, speed, limit = self.run_link((90, 18, 999))[0]
        self.assertLess(statistics.median(ping[100:]), 40)
        self.assertLess(sorted(ping[100:])[-len(ping[100:]) // 20], 200)
        self.assertGreater(statistics.mean(speed[100:]), 18 * .75)

    def test_fast_link_is_found_quickly(self):
        ping, speed, limit = self.run_link((60, 300, 999))[0]
        self.assertGreater(statistics.mean(speed[200:]), 300 * .75)
        self.assertLess(statistics.median(ping[200:]), 40)
        self.assertEqual((self.d/'run/autorate.rate').read_text().split()[1], '1')

    def test_link_gets_slower_then_idle(self):
        fast, slow, idle = self.run_link((40, 40, 999), (40, 12, 999), (40, 12, 0))
        self.assertLess(statistics.median(slow[0][50:]), 50)
        self.assertGreater(statistics.mean(slow[1][50:]), 12 * .7)
        self.assertTrue(8 < idle[2][-1] < 13, idle[2][-1])

    def test_highest_limit(self):
        (self.d/'max').write_text('50')
        self.assertLessEqual(max(self.run_link((40, 300, 999))[0][2]), 50)

    def test_set_up_and_taken_away(self):
        before = dict(root={}, ingress={'ccmni2': [['10', 'ifb0']]})
        self.net(before)
        self.run_link((1, 20, 0))
        self.assertEqual(self.net()['ingress'], {'ccmni1': [['4700', 'telstra-dl']], 'ccmni2': [['10', 'ifb0']]})
        self.assertEqual(json.loads(self.cmd('--status')), dict(enabled=True, state='active', limit=20000))
        self.run_link((1, 20, 0))	# a second start finds everything in place
        self.assertEqual(self.net()['ingress']['ccmni1'], [['4700', 'telstra-dl']])
        self.cmd('--clean')
        self.assertEqual(self.net(), before)
        self.assertEqual(sorted(p.name for p in (self.d/'net').iterdir()), ['ccmni1', 'ccmni2'])
        self.cmd('--clean')

    def test_leaves_other_limits_alone(self):
        before = dict(root={}, ingress={'ccmni1': [['49152', 'ifb4ccmni1']]})
        self.net(before)
        self.run_link((1, 20, 0), until='run/autorate.state')
        self.assertEqual((self.net(), json.loads(self.cmd('--status'))['state']), (before, 'other'))
        (self.d/'on').write_text('0')
        self.assertIn('another download limit', json.loads(self.cmd('--enable'))['error'])
        self.assertEqual((self.d/'on').read_text(), '0')
        self.cmd('--clean')
        self.assertEqual(self.net(), before)

    def test_switch(self):
        (self.d/'on').write_text('0')
        self.assertIn('is off', self.cmd())
        self.assertEqual(json.loads(self.cmd('--status')), dict(enabled=False, state='waiting', limit=0))
        self.assertEqual(json.loads(self.cmd('--enable')), dict(ok=True))
        self.assertEqual((self.d/'on').read_text().strip(), '1')
        self.assertEqual(json.loads(self.cmd('--disable')), dict(ok=True))
        self.assertEqual((self.d/'on').read_text().strip(), '0')
        self.assertEqual((self.d/'init').read_text().split(), ['enable', 'restart', 'stop'])

    @unittest.skipUnless(shutil.which('node'), 'needs node')
    def test_page(self):
        r = subprocess.run(['node', '-e', r'''
const code = require('fs').readFileSync(process.argv[1], 'utf8'), out = [];
String.prototype.format = function(v) { return this.replace('%s', v); };
const E = (tag, attr, kids) => ({ tag, attr, kids });
new Function('view', 'rpc', 'poll', 'ui', 'dom', 'E', '_', 'out', code.replace('return view.extend', 'out.push(downloadLimit); return view.extend'))(
  { extend: x => x }, { declare: () => {} }, {}, { createHandlerFn() {} }, {}, E, x => x, out);
for (const a of JSON.parse(process.argv[2])) { const p = out[0](a).kids[1].kids; console.log(p[0].kids[0] + '|' + p[2].kids); }
''', ROOT/'full/cell/www/luci-static/resources/view/telstra/cellular.js', json.dumps([
            dict(enabled=False, state='waiting', limit=0), dict(enabled=True, state='active', limit=20472),
            dict(enabled=True, state='other', limit=0), dict(enabled=True, state='waiting', limit=0)])],
            text=True, capture_output=True, check=True)
        lines = r.stdout.splitlines()
        self.assertEqual(lines[:2], ['Off: downloads are not limited.|Switch on', 'On: the limit is 20.5 Mbit/s right now.|Switch off'])
        self.assertIn('another download limit', lines[2])
        self.assertIn('waiting for the mobile connection', lines[3])


if __name__ == '__main__':
    unittest.main()
