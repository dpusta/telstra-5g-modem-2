"""MT6890 WED v2 receive safeguards and default-off boot policy."""
from pathlib import Path
import subprocess
import tempfile
import unittest

HERE = Path(__file__).resolve().parent
SCRIPTS = HERE.parent / 'kernel-port/scripts'


class WirelessOffload(unittest.TestCase):
    def test_rx_retry_handling(self):
        wo = (SCRIPTS / 'mt6890-wo.patch').read_text()
        helper = wo.split('+static inline bool mtk_wed_sw_reorder', 1)[1].split('\n }', 1)[0]
        helper = 'static inline bool mtk_wed_sw_reorder' + helper.replace('\n+', '\n') + '\n}'
        radio = wo.split("+++ b/drivers/net/wireless/mediatek/mt76/mt7915/init.c", 1)[1].split("--- a/", 1)[0]
        self.assertNotIn("SUPPORTS_TX_ENCAP_OFFLOAD", radio)
        code = '\n'.join(line[1:] for line in radio.splitlines() if line.startswith('+'))
        source = """
#include <assert.h>
#include <stdbool.h>
struct mtk_wed_device { bool active, tx_only, sw_reorder; };
struct device { struct { struct mtk_wed_device wed; } mmio; };
""" + helper + """
#define mtk_wed_device_active(w) ((w)->active)
#define ieee80211_hw_set(hw, feature) ((hw)->feature = true)
static bool decap(struct device *mdev) {
    struct { bool SUPPORTS_RX_DECAP_OFFLOAD; } flags = {0}, *hw = &flags;
""" + code + """
    return flags.SUPPORTS_RX_DECAP_OFFLOAD;
}
int main(void) {
    struct device d = {0};
    assert(decap(&d));
    d.mmio.wed.active = true;
    assert(decap(&d));
    d.mmio.wed.sw_reorder = true;
#ifdef CONFIG_NET_MEDIATEK_SOC_WED
    assert(!decap(&d));
#else
    assert(decap(&d));
#endif
    d.mmio.wed.tx_only = true;
#ifdef CONFIG_NET_MEDIATEK_SOC_WED
    assert(!decap(&d));
#else
    assert(decap(&d));
#endif
    d.mmio.wed.active = false;
    assert(decap(&d));
}
"""
        with tempfile.TemporaryDirectory() as work:
            exe = Path(work) / 'test'
            for flags in ([], ['-DCONFIG_NET_MEDIATEK_SOC_WED']):
                subprocess.run(['cc', '-x', 'c', '-Wall', '-Werror', *flags, '-o', exe, '-'],
                               input=source, text=True, check=True)
                subprocess.run([exe], check=True)

    def test_loader(self):
        wifi = (HERE / 'files/usr/sbin/telstra-wifi').read_text()
        body = wifi[wifi.index('wed=0'):wifi.index('log "radios:')]
        with tempfile.TemporaryDirectory() as work:
            marker = Path(work) / 'telstra-wed-once'
            body = body.replace('/etc/', work + '/').replace('/sys/', work + '/sys/')
            shell = """
uci() { [ "$3" != network.globals.wed ] || echo "$setting"; }
sync() { :; }
log() { :; }
grep() { return 1; }
insmod() { echo "$@"; }
setting=$1
K=/test
""" + body
            for setting, once, enabled in [('', False, 0), ('1', False, 1),
                                           ('0', True, 1), ('0', False, 0),
                                           ('1 unexpected', False, 0)]:
                if once:
                    marker.touch()
                result = subprocess.check_output(['sh', '-ec', shell, 'test', setting], text=True)
                self.assertEqual(result.splitlines(), ['/test/mt76.ko', '/test/mt76-connac-lib.ko',
                                                       f'/test/mt7915e.ko wed_enable={enabled}'])
                self.assertFalse(marker.exists())
