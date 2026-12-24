#!/usr/bin/env python3
"""Exercise the actual netifd script without a modem or host network changes."""
import json
import os
from pathlib import Path
import subprocess
import tempfile
import unittest

FILES = Path(__file__).resolve().parent / 'files'
LIB = FILES / 'usr/libexec/telstra'
SCRIPT = FILES / 'lib/netifd/proto/telstra.sh'


class Telstra(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.d = d = Path(tmp.name)
        (d / 'ccmni1/statistics').mkdir(parents=True)
        (d / 'ccmni1/statistics/rx_packets').write_text('20')
        (d / 'OK').touch()
        (d / 'mounts').write_text('proc /proc proc rw,relatime,hidepid=invisible 0 0\n')
        (d / 'cli').write_text("""#!/bin/sh
echo "$1" >> calls
case "$1" in
--nw_radio_state_set) echo "$2" > radio;;
esac
case "$1" in
--nw_radio_state_get) if [ "$(cat radio 2>/dev/null)" = 0 ]; then echo MIPC_NW_RADIO_STATE_OFF; else echo MIPC_NW_RADIO_STATE_ON; fi;;
--show_sim_status) echo MIPC_SIM_STATUS_COMPLETE_READY;;
--check_nw_status) echo MIPC_NW_REGISTER_STATE_HOME;;
--data_call_get) echo "$ACTIVE";;
--data_call_act) echo "$2" > payload; echo "$REPLY";;
esac
""")
        (d / 'cli').chmod(0o755)
        (d/'ca').write_text("""#!/bin/sh
echo "ca $1" >>calls
[ "$FAIL" != all ] && [ "$FAIL" != "$1" ] || exit 1
echo "${RESULT:-unchanged}"
""")
        (d/'ca').chmod(0o755)
        for name, src in [('proto', SCRIPT), ('health.sh', LIB/'health.sh'), ('session.sh', LIB/'session.sh')]:
            code = src.read_text().replace('/tmp/telstra', str(d)).replace('/usr/libexec/telstra', str(d))
            code = code.replace('/sys/class/net', str(d)).replace('/proc/sys/net/ipv6/conf', str(d))
            code = code.replace('/proc/mounts', str(d / 'mounts'))
            code = code.replace('/usr/sbin/telstra-state', 'echo 4').replace('telstra-cli ', './cli ')
            (d / name).write_text(code.replace(' telstra-ca ', ' ./ca '))
        self.setup = """INCLUDE_ONLY=1
. ./proto
tprotected() { return 0; }
tfail() { echo "$2"; }
logger() { :; }
json_get_vars() { lte_ca=$CA probe_target=$T_probe pdptype=$T_pdptype auth=$T_auth username=$T_username password=$T_password; }
jsonfilter() { python3 -c 'import json,sys; print(json.load(sys.stdin).get(sys.argv[1][2:],""))' "$2"; }
ip() { echo '1: ccmni1 inet 192.0.2.1/32 inet6 2001:db8::1/64'; }
ping() { [ "$SUCCESS" = "$7" ]; }
ping6() { [ "$SUCCESS" = "$7" ]; }
proto_init_update() { :; }
proto_set_keep() { :; }
proto_add_ipv4_address() { echo v4; }
proto_add_ipv4_route() { :; }
proto_add_ipv6_route() { echo v6; }
proto_send_update() { :; }
proto_add_dns_server() { echo dns; }
proto_run_command() { echo monitor; }
proto_add_dynamic_defaults() { :; }
json_init() { :; }
json_add_string() { :; }
json_add_int() { :; }
json_close_object() { :; }
json_dump() { echo "{}"; }
ubus() { echo dynamic; }
"""
        self.env = dict(REPLY=json.dumps(dict(result=0,cid=0,ifname='ccmni1',
                        v4_addr='192.0.2.1', v6_addr='fe80::1')), SUCCESS='8.8.8.8')

    def shell(self, script='proto_telstra_setup wan', ok=True, **opts):
        for key in ('pdptype', 'auth', 'username', 'password'):
            if key in opts:
                opts['T_' + key] = opts.pop(key)
        p = subprocess.run(['sh','-c',self.setup + script], cwd=self.d, text=True,
                    env={**os.environ, **self.env, **opts}, capture_output=True, timeout=15)
        self.assertEqual(p.returncode == 0, ok, p.stderr + p.stdout)
        return p.stdout.splitlines()

    def test_families(self):
        for family in ['ipv4', 'ipv6', 'ipv4v6']:
            lines = self.shell(pdptype=family)
            self.assertEqual('v4' in lines, family != 'ipv6')
            self.assertEqual('v6' in lines, family != 'ipv4')
            self.assertEqual('dynamic' in lines, family != 'ipv4')
            self.assertIn('monitor',lines)
        self.shell(pdptype='other',ok=False)
        self.shell(auth='pap',ok=False)
        self.shell(auth='chap',username='example',password='fixture')
        self.shell(auth='none',username='ignored',password='ignored')
        self.shell(auth='chap',username='example',password='x'*64,ok=False)

    def test_missing_v4(self):
        v6 = json.dumps(dict(result=0,ifname='ccmni1',cid=0,v6_addr='fe80::1'))
        self.assertNotIn('v4',self.shell(REPLY=v6))
        self.shell(pdptype='ipv4', REPLY=v6, ok=False)
        self.shell(REPLY='{"result":1}', ok=False)

    def test_ca_before_dial(self):
        for requested, fail, expected in [('extended', '', ['ca extended']),
                                          ('bad', '', ['ca factory']),
                                          ('extended', 'extended', ['ca extended', 'ca factory']),
                                          ('extended', 'all', ['ca extended', 'ca factory'])]:
            (self.d/'calls').write_text('')
            self.assertIn('monitor', self.shell(CA=requested, FAIL=fail))
            calls = (self.d/'calls').read_text().splitlines()
            self.assertEqual(calls[:len(expected)], expected)
            self.assertNotIn('--nw_radio_state_set', calls)
        for initial in ['0', '1']:
            (self.d/'radio').write_text(initial)
            (self.d/'calls').write_text('')
            self.shell(CA='extended', RESULT='changed')
            calls = (self.d/'calls').read_text().splitlines()
            self.assertEqual(calls.count('--nw_radio_state_set'), 1 + int(initial))
            self.assertLess(calls.index('--nw_radio_state_set'), calls.index('--data_call_act'))

    def test_ca_invalidates_reuse(self):
        self.shell()
        call = dict(CID=0,APN='internet',PDP_TYPE=3,iface='ccmni1',v4_addr='192.0.2.1',v6_count=1)
        self.assertNotIn('reusing active call on ccmni1', self.shell(CA='extended', ACTIVE=json.dumps(call)))

    def test_reuse(self):
        self.shell()
        call = dict(CID=0,APN='internet',PDP_TYPE=3,iface='ccmni1',v4_addr='192.0.2.1',v6_count=1)
        self.assertIn('reusing active call on ccmni1',self.shell(ACTIVE=json.dumps(
            {**call,'APN':'INTERNET.mnc000.mcc000.gprs'})))
        for change in [{},{'APN':'internet.example'},{'APN':'internet.mncAAA.mcc000.gprs'},{'CID':1},{'APN':'ims'},{'PDP_TYPE':1},{'iface':'foo'},{'v4_addr':'192.0.2.3'}]:
            (self.d/'calls').write_text('')
            out = self.shell(ACTIVE=json.dumps({**call,**change}))
            self.assertEqual('--data_call_deact_apn' in (self.d/'calls').read_text(),bool(change))
            self.assertIn('monitor',out)
        (self.d/'calls').write_text('')
        self.assertNotIn('reusing active call on ccmni1',self.shell(ACTIVE=json.dumps(call),SUCCESS=''))
        self.assertIn('--data_call_deact_apn', (self.d/'calls').read_text())
        monitor = 'proto_run_command() { echo "$5:$6"; }; proto_telstra_setup wan'
        for success, seen in [('192.0.2.9', 1), ('', 0)]:
            self.assertIn(f'{seen}:192.0.2.9', self.shell(monitor, ACTIVE=json.dumps(call),
                          T_probe='192.0.2.9', SUCCESS=success))
        (self.d/'ccmni1/carrier').write_text('0')
        self.assertNotIn('reusing active call on ccmni1', self.shell(ACTIVE=json.dumps(call)))

    def test_credentials_need_hidden_arguments(self):
        login = dict(auth='chap', username='example', password='fixture')
        (self.d/'mounts').write_text('proc /proc proc rw,relatime 0 0\n')
        for mount in ['return 1', ':']:     # refused, or accepted without effect
            (self.d/'calls').write_text('')
            self.assertIn('ATTACH_FAILED', self.shell(f'mount() {{ {mount}; }}; proto_telstra_setup wan', ok=False, **login))
            self.assertNotIn('--check_ia', (self.d/'calls').read_text())
        self.shell('mount() { echo "proc /proc proc rw,$2 0 0" > mounts; }; proto_telstra_setup wan', **login)
        self.assertIn('hidepid=2', (self.d/'mounts').read_text())
        (self.d/'mounts').write_text('proc /proc proc rw,relatime 0 0\n')
        self.shell('mount() { exit 9; }; proto_telstra_setup wan')      # no login: /proc stays as it is

    def test_attach_profile_error(self):
        cli = self.d/'cli'
        cli.write_text(cli.read_text().replace('case "$1" in\n', 'case "$1" in\n--check_ia) exit 1;;\n'))
        self.assertIn('monitor', self.shell())
        cli.write_text(cli.read_text().replace('exit 1;;', 'exit 75;;'))
        self.assertIn('ATTACH_FAILED', self.shell(ok=False))
        cli.write_text(cli.read_text().replace('exit 75;;', 'exit 1;;'))
        self.assertIn('ATTACH_FAILED', self.shell(ok=False, auth='chap', username='example', password='fixture'))

    def test_probe_targets(self):
        self.shell('. ./health.sh; ping() { echo "$7" >> probes; return 1; }; ping6() { ping "$@"; }; '
                   'telstra_reachable ccmni1 ipv4v6 || true')
        self.assertEqual((self.d/'probes').read_text().split(), ['1.1.1.1', '8.8.8.8', '2606:4700:4700::1111', '2001:4860:4860::8888'])

    def test_optional_probe(self):
        self.shell("""set -e
. ./health.sh
for a in 192.0.2.1 ::1 2001:db8::1 1:2:3:4:5:6:7:8 ::ffff:192.0.2.9; do
    telstra_numeric "$a"
done
for a in '' -I bad.example 0x7f 01.2.3.4 256.0.0.1 1.2.3 1.2.3.4/32 '::1%lo' 1::2::3 1:::2 1:2:3:4:5:6:7::8 '::1 x'; do
    if telstra_numeric "$a"; then exit 1; fi
done
ping() { echo "$5 $6 $7" >> probes; [ "$7" = 192.0.2.9 ]; }
ping6() { echo "$5 $6 $7" >> probes; [ "$7" = 2001:db8::9 ]; }
telstra_reachable ccmni1 ipv4v6 192.0.2.9
test "$telstra_probe" = 192.0.2.9
telstra_reachable ccmni1 ipv6 2001:db8::9
test "$telstra_probe" = 2001:db8::9
if telstra_reachable eth0 ipv4 192.0.2.9 ||
    telstra_reachable ccmni1 ipv4 2001:db8::9 ||
    telstra_reachable ccmni1 ipv6 192.0.2.9 ||
    telstra_reachable ccmni1 ipv4 bad.example; then exit 1; fi
""")
        probes = (self.d/'probes').read_text().splitlines()
        self.assertTrue(all(x.startswith('-I ccmni1 ') for x in probes))
        self.assertEqual(len(probes), 14)

    def test_first_success(self):
        self.shell("""set -e
. ./health.sh
rx0=20; dead=0; SUCCESS=192.0.2.9
telstra_data_check ccmni1 ipv4 192.0.2.9
test "$probe_seen" = 1
SUCCESS=
telstra_data_check ccmni1 ipv4; test "$dead" = 1
ping() { echo 21 > ccmni1/statistics/rx_packets; return 1; }
telstra_data_check ccmni1 ipv4; test "$dead" = 0
telstra_data_check ccmni1 ipv4; test "$dead" = 1
if telstra_data_check ccmni1 ipv4; then exit 1; fi
probe_seen=0; dead=0
for n in 1 2 3 4; do telstra_data_check ccmni1 ipv4; test "$dead" = 0; done
""")

    def test_watchdog(self):
        self.shell("""set -e
. ./health.sh
lost=2; telstra_registration ''; test "$lost" = 0
telstra_registration MIPC_NW_REGISTER_STATE_SEARCHING; test "$lost" = 1
telstra_registration MIPC_NW_REGISTER_STATE_HOME; test "$lost" = 0
rx0=20; dead=1; telstra_data_check ccmni1 ipv4v6; test "$dead" = 0
SUCCESS=2001:4860:4860::8888; telstra_data_check ccmni1 ipv6; test "$dead" = 0
ip() { :; }
SUCCESS=; telstra_data_check ccmni1 ipv4; test "$dead" = 1
if telstra_data_check ccmni1 ipv4; then exit 1; fi
echo 21 > ccmni1/statistics/rx_packets
telstra_data_check ccmni1 ipv4; test "$dead" = 0
""")



    def test_filtered_network(self):
        self.shell("""set -e
. ./health.sh
rx0=20; dead=1; SUCCESS=
ip() {
    [ "$*" = "-o addr show dev ccmni1 scope global" ] || return 1
    echo "$mock_addresses"
}
for mock_addresses in '3: ccmni1 inet 192.0.2.1/32' '3: ccmni1 inet6 2001:db8::1/64'; do
    case "$mock_addresses" in *inet6*) family=ipv6; wrong=ipv4;; *) family=ipv4; wrong=ipv6;; esac
    for target in "$family" ipv4v6; do
        for n in 1 2 3 4; do telstra_data_check ccmni1 "$target"; test "$dead" = 0; done
    done
    telstra_link_lost ccmni1 "$wrong"
done
mock_addresses="3: ccmni1 inet6 2001:db8::1/64 scope global tentative "
telstra_link_lost ccmni1 ipv6
mock_addresses="3: ccmni1 inet 192.0.2.1/32"
echo 0 >ccmni1/carrier
telstra_data_check ccmni1 ipv4
if telstra_data_check ccmni1 ipv4; then exit 1; fi
echo 1 >ccmni1/carrier
ip() { return 1; }
telstra_data_check ccmni1 ipv4; test "$dead" = 0
telstra_link_lost ccmni2 ipv4
""")

    def test_bandsteer_filtered(self):
        src = (FILES/'usr/sbin/telstra-bandsteer').read_text()
        body = src[src.index("up() {"):src.index("# Measure only")]
        loop = src[src.index("down=0; badrun=0; last_try="):]
        setup = """
. ./health.sh
wanif() { echo ccmni1; }
get() { echo ipv4; }
sample() { :; }
cur() { echo pref; }
switch() { echo "$1"; }
n=0
sleep() { n=$((n+1)); [ "$n" -le 7 ]; }
"""
        self.assertEqual(self.shell(body + setup + loop, SUCCESS=''), [])
        self.assertEqual(self.shell(body + setup + 'ip() { :; }\n' + loop, SUCCESS=''), ['all'])

        once = setup + """
badpct() { echo 0; }
sleep() { n=$((n+1)); [ "$n" = 1 ] || SUCCESS=; [ "$n" -le 7 ]; }
"""
        self.assertEqual(self.shell(body + once + loop), ['all'])
        extra = once + """
get() { if [ "$1" = probe_target ]; then echo 192.0.2.9; else echo ipv4; fi; }
ping() { [ "$7" = 192.0.2.9 ]; }
"""
        self.assertEqual(self.shell(body + extra + loop), [])
        switch = src[src.index("switch() {"):src.index('log "running (prefers:')]
        switch = switch.replace('/usr/sbin/telstra-bands', 'true')
        self.shell(body + setup + switch + """
uci() { :; }
log() { :; }
lte_bands() { :; }
ifup() { :; }
sleep() { :; }
probe_seen=1; down=5; SUCCESS=
switch all test
test "$probe_seen:$down" = 0:0 || exit 1
SUCCESS=8.8.8.8
switch pref test
test "$probe_seen" = 1
""")
        trial = setup + """
cur() { echo all; }
sleep() { n=$((n+1)); [ "$n" -le 1 ] || [ "$1" = 20 ]; }
date() { echo 2000; }
in_use() { return 1; }
log() { :; }
badpct() { [ "$n" = 1 ] && echo 10; }
switch() { echo "$1"; SUCCESS=; }
"""
        trial_loop = loop.replace('1680', '1900')
        self.assertEqual(self.shell(body + trial + trial_loop, SUCCESS=''), [])
        self.assertEqual(self.shell(body + trial + trial_loop), ['pref', 'all'])
        measured = trial + 'badpct() { if [ "$n" = 1 ]; then echo 10; else echo 1; fi; }\n'
        self.assertEqual(self.shell(body + measured + trial_loop), ['pref', 'all'])
        working = measured + 'switch() { echo "$1"; }\n'
        self.assertEqual(self.shell(body + working + trial_loop), ['pref'])
        worse = working.replace('else echo 1;', 'else echo 20;')
        self.assertEqual(self.shell(body + worse + trial_loop), ['pref', 'all'])
        # after each try that was not better, the next one waits twice as long, up to 8 hours
        waits = worse.replace('n=$((n+1)); [ "$n" -le 1 ] || [ "$1" = 20 ]', '[ "$1" = 20 ] || { n=$((n+1)); t=$((t+600)); [ "$n" -le 300 ]; }')
        waits += """
t=100000
date() { echo "$t"; }
badpct() { n2=$((n2+1)); echo $((n2 % 2 ? 10 : 20)); }
n2=0
switch() { [ "$1" = all ] || echo "$t"; }
"""
        tries = [int(x) for x in self.shell(body + waits + loop.replace('now - last_try', 't - last_try'))]
        self.assertEqual([b - a for a, b in zip(tries, tries[1:])][:6], [3600, 7200, 14400, 28800, 28800, 28800])

    def test_bandsteer(self):
        src = (FILES/'usr/sbin/telstra-bandsteer').read_text()
        body = src[src.index("badpct()"):src.index("# the connection is in use")]
        self.shell(body + """
. ./health.sh
wanif() { echo ccmni1; }
get() { echo ipv4; }
fping() {
    [ "$1" = -I ] && [ "$2" = ccmni1 ] || return 1
    awk -v t="$ms" 'BEGIN { printf "target :"; for (i=0;i<40;i++) printf " %s", t; print "" }'
}
set -e
ms=110; test "$(badpct)" = 100
ms=10; test "$(badpct)" = 0
if badpct 1.1.1.1; then exit 1; fi
ms=-; if badpct; then exit 1; fi
""")

    def test_luci_profile(self):
        subprocess.run(['node', '-e', r'''
const assert = require('assert');
const code = require('fs').readFileSync(process.argv[1], 'utf8');
const fields = {};
const proto = new Function('network','form','_', code)(
  { registerProtocol: (_, p) => p, registerErrorCode() {} }, {}, x => x);
proto.renderFormOptions({taboption: (tab, type, key) => fields[key] = {
  options: [], conditions: [],
  value(v) { this.options.push(v); },
  depends(k, v) { this.conditions.push([k,v]); }
}});
assert.strictEqual(fields.pdptype.default, 'ipv4v6');
assert.strictEqual(fields.probe_target.datatype, 'ipaddr("nomask")');
assert.strictEqual(fields.auth.default, 'none');
assert.deepStrictEqual(fields.pdptype.options.sort(), ['ipv4','ipv4v6','ipv6']);
assert.deepStrictEqual(fields.auth.options.sort(), ['chap','none','pap']);
assert.strictEqual(fields.password.password, true);
for (const field of [fields.username, fields.password]) {
  assert.deepStrictEqual(field.conditions, [['auth','pap'],['auth','chap']]);
  assert.strictEqual(field.validate('', 'a'.repeat(63)), true);
  assert.notStrictEqual(field.validate('', 'a'.repeat(64)), true);
}
''', FILES/'www/luci-static/resources/protocol/telstra.js'], check=True)

    def test_at_transport(self):
        src = FILES.parents[1]/'full/at'
        (self.d/'mock.c').write_text(r'''
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
int mipc_init(const char *n) { return strcmp(n, "mipc_wan_cli"); }
void mipc_deinit(void) {}
void *mipc_msg_init(uint16_t t, uint8_t c) { return t==3 && c==16 ? (void*)"req" : NULL; }
int mipc_msg_add_tlv(void *r, uint16_t t, uint16_t n, const char *s) {
    if (!r || t!=0x8100 || n!=strlen(s)) abort();
    return 0;
}
void mipc_msg_set_timeout_once(uint32_t t) { if (t!=5000) abort(); }
void *mipc_msg_sync_timeout(void *r) { return getenv("TIMEOUT") ? NULL : r; }
void mipc_msg_deinit(void *r) { (void)r; }
void *mipc_msg_get_val_ptr(void *r, uint16_t t, uint16_t *n) {
    if (!r) abort();
    if (t==0) { *n=1; return getenv("REJECT") ? "X" : ""; }
    if (t!=0x8100) abort();
    *n=3;
    return getenv("EMPTY") ? NULL : "OK";
}
''')
        subprocess.run(['cc','-shared','-fPIC','mock.c','-o','libmipc_msg.so'],cwd=self.d,check=True)
        (self.d/'mipc.h').write_text((src/'mipc.h').read_text().replace('/opt/telstra/lib/', './'))
        (self.d/'at.c').write_text((src/'telstra-at.c').read_text())
        subprocess.run(['cc','-Wall','-Werror','at.c','-ldl','-o','at'],cwd=self.d,check=True)
        for flag, code in [('',0),('TIMEOUT',7),('REJECT',8),('EMPTY',9)]:
            proc = subprocess.run(['./at','AT+EMMCHLCK?','AT+EPBSEH=?'],cwd=self.d,
                env={flag:'1'} if flag else {},capture_output=True)
            self.assertEqual(proc.returncode,code,proc.stderr)
            if not code:
                self.assertEqual(proc.stdout.count(b'OK'),2)
        proc = subprocess.run(['./at', 'AT+CPMS=?', 'AT+CNMI?'], cwd=self.d, capture_output=True)
        self.assertEqual(proc.returncode, 0)
        self.assertEqual(proc.stdout.count(b'OK'), 2)
        for command in ('ATI', 'AT+CCID', 'AT+EDMFAPP=6,3', 'AT+CGSN', 'AT+CIMI', 'AT+ICCID', 'AT+CNUM', 'AT+CPMS="ME"', 'AT+CNMI=2,1', 'AT+CPMS=?;AT+CMGD=1'):
            proc = subprocess.run(['./at', command], cwd=self.d, capture_output=True)
            self.assertEqual(proc.returncode, 3)
            self.assertFalse(proc.stdout)
        proc = subprocess.run(['./at','AT+ERAT?','AT+CFUN=0'],cwd=self.d,capture_output=True)
        self.assertEqual(proc.returncode,3)
        self.assertFalse(proc.stdout)


if __name__ == '__main__':
    unittest.main()

