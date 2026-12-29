"""First-start defaults, storage locks, network mode and the kernel check, without a router."""
import gzip
import os
from pathlib import Path
import struct
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
FILES = ROOT / 'openwrt612/files'
DEFAULTS = FILES / 'etc/uci-defaults'
LAN, WAN = '02:00:00:00:00:01', '02:00:00:00:00:02'

# the part of uci the scripts use; one JSON file, sections in order
UCI = r'''#!/usr/bin/env python3
import json, os, re, shlex, sys
path = os.environ['UCI']; db = json.load(open(path))
def find(name):
    config, sec, *opt = name.split('.', 2)
    items = db.setdefault(config, [])
    m = re.fullmatch(r'@(\w+)\[(\d+)\]', sec)
    if m:
        same = [s for s in items if s['type'] == m[1]]
        hit = same[int(m[2])] if int(m[2]) < len(same) else None
    else: hit = next((s for s in items if s['name'] == sec), None)
    return items, sec, hit, opt[0] if opt else None
def text(v): return ' '.join(v) if isinstance(v, list) else v
def run(cmd, *args):
    if cmd == 'commit': return 0
    if cmd == 'batch': return max([run(*shlex.split(l)) for l in sys.stdin if l.strip()])
    if cmd == 'add':
        db[args[0]].append(dict(name=f'cfg{len(db[args[0]])}', type=args[1], o={})); print(db[args[0]][-1]['name']); return 0
    name, _, value = args[0].partition('='); items, sec, s, opt = find(name)
    if cmd == 'set' and not opt:
        if s: s['type'] = value
        else: items.append(dict(name=sec, type=value, o={}))
        return 0
    if not s or cmd == 'get' and opt and opt not in s['o']: return 1
    if cmd == 'get': print(text(s['o'][opt]) if opt else s['type'])
    elif cmd == 'show': print(f"x={s['type']}", *(f"x.{k}='{text(v)}'" for k, v in s['o'].items()), sep='\n')
    elif cmd == 'set': s['o'][opt] = value
    elif cmd == 'add_list': s['o'].setdefault(opt, []).append(value)
    elif cmd == 'delete': items.remove(s)
    return 0
rc = run(*[a for a in sys.argv[1:] if a != '-q']); json.dump(db, open(path, 'w')); sys.exit(rc)
'''


def section(kind, name='', /, **options):
    return dict(name=name, type=kind, o=options)


class Defaults(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.d = d = Path(tmp.name)
        (d/'bin').mkdir()
        self.tool('uci', UCI)
        (d/'lan_mac').write_text(LAN.upper() + '\n')
        (d/'wan_mac').write_text(WAN.upper() + '\n')
        self.env = {**os.environ, 'PATH': f'{d}/bin:' + os.environ['PATH'], 'UCI': str(d/'uci.json')}

    def tool(self, name, text):
        (self.d/'bin'/name).write_text(text)
        (self.d/'bin'/name).chmod(0o755)

    def sh(self, script, **kw):
        return subprocess.run(['sh', '-c', script], env=self.env, cwd=self.d, text=True, capture_output=True,
                              timeout=30, **kw)

    def upgrade(self, db, checked=True):
        import json
        (self.d/'uci.json').write_text(json.dumps(db))
        marker = self.d/'nvcfg-ok'
        if checked:
            marker.touch()
        elif marker.exists():
            marker.unlink()
        for f in sorted(DEFAULTS.glob('9*')):
            src = f.read_text().replace('/mnt/vendor/nvcfg', str(self.d))
            r = self.sh(src.replace('/tmp/telstra/nvcfg-ok', './nvcfg-ok'))
            self.assertEqual((r.returncode, r.stderr), (0, ''), f.name)
        return json.loads((self.d/'uci.json').read_text())

    def fresh(self):
        return dict(network=[section('globals', 'globals'), section('device', name='br-lan', type='bridge'),
                             section('interface', 'lan', device='br-lan'),
                             section('interface', 'wanb', device='eth0', proto='dhcp')],
                    firewall=[section('defaults', input='REJECT'), section('zone', name='lan', network=['lan']),
                              section('zone', name='wan', network=['wan', 'wan6'])])

    def named(self, db, name):
        return next(s for s in db['network'] if s['name'] == name)['o']

    def test_board_mac_defaults(self):
        src = (FILES/'etc/board.d/03_meteor2_mac').read_text()
        src = src.replace('/tmp/telstra/nvcfg-ok', './verified').replace('/mnt/vendor/nvcfg/', './')
        script = src.replace('. /lib/functions/uci-defaults.sh', """
board_config_update() { :; }
board_config_flush() { :; }
ucidef_set_network_device_mac() { echo "$1 $2"; }
""")
        self.assertEqual(self.sh(script, check=True).stdout, '')
        (self.d/'verified').touch()
        expected = [f'eth0 {WAN}'] + [f'{port} {LAN}' for port in ['eth1', 'lan1', 'lan2', 'lan3', 'lan4']]
        self.assertEqual(self.sh(script, check=True).stdout.splitlines(), expected)
        self.tool('jsonfilter', f'#!/bin/sh\necho {WAN}\n')
        db = self.upgrade(self.fresh())
        devices = [s['o'] for s in db['network'] if s['type'] == 'device']
        self.assertEqual([(x['name'], x['macaddr']) for x in devices], [('br-lan', LAN)])
        for bad in [LAN, '00:00:00:00:00:00', '01:22:33:44:55:66', WAN + '!', '']:
            (self.d/'wan_mac').write_text(bad)
            result = self.sh(script)
            self.assertNotEqual(result.returncode, 0)
            self.assertEqual(result.stdout, '')

    def test_no_mac_from_unchecked_copy(self):
        db = self.upgrade(self.fresh(), checked=False)
        devices = [s['o'] for s in db['network'] if s['type'] == 'device']
        self.assertEqual(devices, [dict(name='br-lan', type='bridge')])

    def test_first_start(self):
        db = self.upgrade(self.fresh())
        self.assertEqual(self.named(db, 'wan'), dict(proto='telstra', apn='internet', roaming='0', metric='10'))
        self.assertEqual(self.named(db, 'globals')['packet_steering'], '0')
        devices = [s['o'] for s in db['network'] if s['type'] == 'device']
        self.assertEqual([(x['name'], x['macaddr']) for x in devices], [('br-lan', LAN), ('eth0', WAN)])
        self.assertEqual(db['firewall'][2]['o']['network'], ['wan', 'wan6', 'wan_6', 'wanb', 'wanb6'])
        self.assertEqual(db['firewall'][0]['o']['flow_offloading'], '0')
        self.assertEqual(db['firewall'][0]['o']['flow_offloading_hw'], '0')
        self.assertEqual(self.upgrade(db), db)

    def test_upgrade_keeps_choices(self):
        db = self.upgrade(self.fresh())
        self.named(db, 'wan').update(apn='telstra.corp', roaming='1', metric='30')
        self.named(db, 'globals')['packet_steering'] = '1'
        db['firewall'][0]['o']['flow_offloading'] = '1'
        db['firewall'][0]['o']['flow_offloading_hw'] = '1'
        db['firewall'][2]['o']['network'].remove('wanb')
        db['firewall'][1]['o']['network'].append('wanb')
        for s in db['network']:
            if s['type'] == 'device':
                s['o']['macaddr'] = '02:00:00:00:00:99'
        import copy
        self.assertEqual(self.upgrade(copy.deepcopy(db)), db)
        self.named(db, 'wan')['proto'] = 'static'
        self.assertEqual(self.upgrade(copy.deepcopy(db)), db)

    def test_duplicate_sections_are_removed(self):
        db = self.upgrade(self.fresh())
        want = [s['o'] for s in db['network'] if s['type'] == 'device']
        db['network'] += [section('device', name='eth0', macaddr=WAN) for _ in range(8)]
        self.assertEqual([s['o'] for s in self.upgrade(db)['network'] if s['type'] == 'device'], want)
        # one with something else in it is the user's
        db['network'] += [section('device', name='eth0', macaddr=WAN, mtu='1400'), section('device', name='eth0', macaddr=WAN)]
        left = [s['o'] for s in self.upgrade(db)['network'] if s['type'] == 'device']
        self.assertEqual(left[1:], [dict(name='eth0', macaddr=WAN, mtu='1400')])

    def test_usb_storage_is_left_alone(self):
        src = (FILES/'usr/sbin/telstra-data').read_text()
        body = src[src.index('PARENT='):src.index('log "$n storage')] + src[src.index('find1() {'):src.index('sig() {')]
        blocks = self.d/'class'
        blocks.mkdir()
        soc, usb = 'devices/soc/11230000.mmc/block/mmcblk0', 'devices/soc/11200000.usb/usb1/1-1/block/sda'
        for name, path, part in (('mmcblk0', soc, ''), ('mmcblk0p2', soc + '/mmcblk0p2', 'nvram'),
                                 ('mmcblk0p28', soc + '/mmcblk0p28', 'rootfs_a'), ('sda', usb, ''), ('sda1', usb + '/sda1', 'nvram')):
            p = self.d/path
            p.mkdir(parents=True)
            (p/'dev').write_text('1:1\n')
            (p/'uevent').write_text(f'PARTNAME={part}\n' if part else '')
            if part:
                (p/'partition').touch()
            (blocks/name).symlink_to(p)
        # the card reader is empty: it cannot be opened, so not locked either
        self.tool('blockdev', '#!/bin/sh\ncase $2 in *sd*) exit 1;; esac\n[ $1 = --setro ] && echo "${2##*/}" >> locked || echo 1\n')
        body = body.replace('/sys/class/block', str(blocks)).replace('[ -b ', '[ -e ')
        r = self.sh('ROOT=mmcblk0p28; D=nodes; n=0; u=0; mkdir nodes; mknod() { : > "$1"; }\n' + body + '\necho "$n $u $(find1 nvram)"')
        self.assertEqual(r.stdout, '1 0 mmcblk0p2\n', r.stderr)
        self.assertEqual((self.d/'locked').read_text(), 'mmcblk0p2\n')

    def test_network_mode_is_kept(self):
        import json
        cell = ROOT/'full/cell/usr/libexec/rpcd/telstra-cell'
        self.tool('jsonfilter', '#!/bin/sh\nsed "s/[^0-9]//g"\n')
        self.tool('logger', '#!/bin/sh\n')
        def choose(mode, answer='success', proto='telstra', **saved):
            self.tool('telstra-cli', f'#!/bin/sh\necho {answer}\n')
            (self.d/'uci.json').write_text(json.dumps(dict(network=[section('interface', 'wan', proto=proto, **saved)])))
            r = subprocess.run(['sh', cell, 'call', 'set_mode'], input=f'{{"mode":{mode}}}', env=self.env, text=True,
                               capture_output=True)
            wan = json.loads((self.d/'uci.json').read_text())['network'][0]['o']
            return json.loads(r.stdout)['ok'], wan.get('rat_mode')
        self.assertEqual(choose(3), (True, '3'))
        self.assertEqual(choose(21, rat_mode='3'), (True, '21'))
        self.assertEqual(choose(21), (True, None))
        self.assertEqual(choose(3, answer='timeout'), (False, None))
        self.assertEqual(choose(3, proto='dhcp'), (True, None))
        self.assertEqual(choose(7), (False, None))

    def test_bandsteer_log(self):
        line = 'Wed Dec 23 10:00:0%d 2026 user.notice %s: %s'
        log = [line % (1, 'bandsteer', 'using pref bands (B1 "B3"): trying\tthem'),
               line % (2, 'uhttpd[7]', 'failed login for bandsteer: <img src=x onerror=alert(1)>')]
        self.tool('logread', '#!/bin/sh\ncat <<"E"\n' + '\n'.join(log) + '\nE\n')
        src = (FILES/'usr/sbin/telstra-bandsteer').read_text()
        start = src.index('	logread -e')
        r = self.sh(src[start:src.index('\n', start)])
        self.assertEqual(r.stdout, '"Dec 23 10:00:01 using pref bands (B1 B3): trying them"')
        # LuCI's E() takes a string as HTML and a list as text
        subprocess.run(['node', '-e', r'''
const assert = require('assert');
const code = require('fs').readFileSync(process.argv[1], 'utf8');
const nodes = [], E = (tag, attr, kids) => { nodes.push([tag, attr, kids]); return {}; };
new Function('view', 'rpc', 'poll', 'ui', 'dom', 'E', '_', code.replace('return view.extend', 'bandSteer(this.b); return view.extend'))
  .call({b: {enabled: false, log: ['<img>']}}, {extend: x => x}, {declare: () => {}}, {}, {createHandlerFn() {}}, {}, E,
    x => x);
assert.deepStrictEqual(nodes.find(n => n[0] === 'pre')[2], ['<img>']);
''', ROOT/'full/cell/www/luci-static/resources/view/telstra/cellular.js'], check=True)

    def test_kernel_without_start_check(self):
        src = (ROOT/'full/upgrade/platform.sh').read_text()
        body = src[src.index('TU_LOCKFREE_KERNELS='):src.index('# unpack and check the image')]
        flash = (ROOT/'flash/telstra-flash').read_text()
        rule = "grep -ac 'Linux version [46][.]' "
        self.assertTrue(rule in body and rule in flash)
        for n, name in ((26, 'boot_a'), (39, 'boot_b')):
            (self.d/f'sys/mmcblk0p{n}').mkdir(parents=True)
            (self.d/f'sys/mmcblk0p{n}/uevent').write_text(f'PARTNAME={name}\n')
        body = body.replace('/sys/class/block', str(self.d/'sys')).replace('/dev/${p##*/}', str(self.d) + '/${p##*/}')
        body = body.replace('/tmp/telstra-kernel', str(self.d/'kernel')).replace('-gt 1000000', '-gt 10')
        def accepted(a, b):
            for n, text in ((26, a), (39, b)):
                k = gzip.compress(text)
                (self.d/f'mmcblk0p{n}').write_bytes((b'ANDROID!' + struct.pack('<I', len(k))).ljust(2048, b'\0') + k.ljust(4096, b'\0'))
            return self.sh('tu_log() { echo "$*"; }\n' + body + '\ntu_lockfree').returncode == 0
        v4, v6 = b'Linux version 4.19.190 x', b'Linux version 6.12.122 x'
        self.assertTrue(accepted(v4, v4))
        self.assertTrue(accepted(v6, v4))
        self.assertFalse(accepted(v6, v4 + b'\n/bin/modem_status'))
        self.assertFalse(accepted(v6 + b'\n/bin/modem_status', v4))
        self.assertFalse(accepted(b'something else', v4))


if __name__ == '__main__':
    unittest.main()
