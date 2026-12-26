"""Run the fixed-profile helper against a simulated MIPC provider."""
from pathlib import Path
import tempfile
import subprocess
import unittest


class Profile(unittest.TestCase):
    def test_helper(self):
        src = Path(__file__).resolve().parents[1] / 'full/at'
        with tempfile.TemporaryDirectory() as tmp:
            d = Path(tmp)
            (d/'ca.c').write_text((src/'telstra-ca.c').read_text())
            (d/'mipc.h').write_text(r"""
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
static int flag;
static int mipc_open(void) { flag = !!getenv("ACTIVE"); return 0; }
static void mipc_deinit(void) {}
static int mipc_rejected(void *r) { return !!getenv("REJECT"); }
static void mipc_msg_deinit(void *r) {}
static void *mipc_msg_get_val_ptr(void *r, int tag, uint16_t *n) {
    *n = strlen(r);
    return r;
}
static void *mipc_exchange(const char *cmd, int nul, int t) {
    if (getenv("TIMEOUT")) return NULL;
    if (!strcmp(cmd, "AT+ESBP=7,\"SBP_CHECKING_CA_WITH_RF_CAP\""))
        return getenv("RF_OFF") ? "+ESBP: 0\r\nOK" : "+ESBP: 1\r\nOK";
    if (!strcmp(cmd, "AT+ESBP=7,\"SBP_SKIP_GLOBAL_SKU_CA_BAND_CUSTOMIZATION\"")) {
        if (getenv("BAD")) return "+ESBP: 0\n+ESBP: 1\nOK";
        return flag ? "+ESBP: 1\r\nOK" : "+ESBP: 0\r\nOK";
    }
    fprintf(stderr, "%s", cmd);
    if (!getenv("IGNORE")) flag = cmd[strlen(cmd)-1] == '1';
    return getenv("ERROR") ? "ERROR" : "OK";
}
""")
            subprocess.run(['cc','-std=c99','-Wall','-Werror','ca.c','-o','ca'],cwd=d, check=True)

            def run(args, **env):
                return subprocess.run(['./ca', *args], env=env, cwd=d, capture_output=True, text=True)
            self.assertEqual(run([]).stdout.strip(), 'factory')
            self.assertEqual(run([], ACTIVE='1').stdout.strip(), 'extended')
            for args in [['bad'], ['extended','x'], ['factory;echo'], ['']]:
                self.assertEqual(run(args).returncode, 2)
            for name in ['BAD', 'REJECT', 'TIMEOUT', 'RF_OFF', 'IGNORE', 'ERROR']:
                r = run(['extended'], **{name:'1'})
                self.assertNotEqual(r.returncode, 0)
                if name not in ('IGNORE', 'ERROR'):
                    self.assertFalse(r.stderr)
            for arg, value in [('extended','1'), ('factory','0')]:
                r = run([arg], **({'ACTIVE':'1'} if value=='0' else {}))
                self.assertEqual(r.stdout.strip(), 'changed')
                self.assertEqual(r.stderr, 'AT+ESBP=5,"SBP_SKIP_GLOBAL_SKU_CA_BAND_CUSTOMIZATION",'+value)
            self.assertEqual(run(['extended'], ACTIVE='1').stdout.strip(), 'unchanged')
