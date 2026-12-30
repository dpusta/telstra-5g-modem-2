"""Run the mt7915 CF-End handler with two virtual interfaces and fake MMIO."""
from pathlib import Path
import subprocess
import tempfile
import unittest


WIFI = Path(__file__).resolve().parents[1] / 'kernel-port/scripts/wifi'
PATCH = (WIFI / 'mt7915-cf-end.patch').read_text()
CODE = ''.join(line[1:] for line in PATCH.splitlines(True) if line.startswith((' ', '+')))
HANDLER = CODE[CODE.index('struct mt7915_cf_end {'):CODE.index('static int\nmt7915_mac_fill_rx(')]

STUBS = r"""
#include <assert.h>
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <string.h>
typedef unsigned char u8;
struct ieee80211_hdr { uint16_t frame_control, duration_id; u8 addr1[6], addr2[6]; };
struct mt76_rx_status { unsigned band, flag; };
struct sk_buff { struct mt76_rx_status cb[1]; unsigned len, headlen; void *data; };
struct hw { struct { unsigned flags; } conf; };
struct mt76_phy { unsigned band_idx, state; struct hw *hw; };
struct mt7915_dev { int mt76; };
struct mt7915_phy { struct mt7915_dev *dev; struct mt76_phy *mt76; };
struct ieee80211_vif { int type; struct { bool assoc; u8 ap_addr[6]; } cfg; };

enum {
    NL80211_IFTYPE_STATION = 1, NL80211_BAND_5GHZ = 1,
    IEEE80211_CONF_MONITOR = 1, IEEE80211_CONF_OFFCHANNEL = 2,
    MT76_SCANNING = 0, MT76_HW_SCANNING, MT76_RESET, MT76_STATE_ROC,
    IEEE80211_IFACE_ITER_NORMAL,
    RX_FLAG_FAILED_FCS_CRC = 1, RX_FLAG_FAILED_PLCP_CRC = 2,
    RX_FLAG_ONLY_MONITOR = 4, RX_FLAG_MMIC_ERROR = 8,
    IEEE80211_FCTL_VERS = 3, IEEE80211_FCTL_TODS = 256,
    IEEE80211_FCTL_FROMDS = 512, IEEE80211_FCTL_MOREFRAGS = 1024,
    IEEE80211_FCTL_PROTECTED = 16384
};
#define test_bit(bit, p) (*(p) & (1u << (bit)))
#define offsetofend(t, f) (offsetof(t, f) + sizeof(((t *)0)->f))
#define is_mt7915(d) (*(d) == 7915)
#define cpu_to_le16(x) (x)
#define skb_headlen(b) ((b)->headlen)
#define ether_addr_equal(x, y) (memcmp(x, y, 6) == 0)
#define is_valid_ether_addr(x) (!((x)[0] & 1) && !ether_addr_equal(x, zero))
#define is_broadcast_ether_addr(x) ether_addr_equal(x, broadcast)
#define MT_WF_RMAC_NAV(b) (0x28 + ((b) << 16))
#define MT_WF_RMAC_NAV_RESET (1u << 31)
static const u8 broadcast[6] = {255,255,255,255,255,255}, zero[6] = {0};
static struct ieee80211_vif vif[2];
static unsigned writes;
static void mt76_wr(struct mt7915_dev *dev, unsigned reg, unsigned val)
{
    assert(dev->mt76 == 7915 && reg == 0x10028 && val == (1u << 31));
    writes++;
}
static void ieee80211_iterate_active_interfaces_atomic(struct hw *hw, int flags,
        void (*visit)(void *, u8 *, struct ieee80211_vif *), void *arg)
{
    assert(hw && flags == IEEE80211_IFACE_ITER_NORMAL);
    visit(arg, NULL, &vif[0]);
    visit(arg, NULL, &vif[1]);
}
"""

CASES = r"""
static struct ieee80211_hdr h;
static struct sk_buff skb;
static struct mt7915_dev dev;
static struct mt76_phy phy;
static struct hw hw;
static struct mt7915_phy p = {&dev, &phy};
static void init(void)
{
    h = (struct ieee80211_hdr){.frame_control = 0xe4, .addr2 = {2,0,0,0,0,1}};
    memcpy(h.addr1, broadcast, 6);
    memset(vif, 0, sizeof(vif));
    vif[1].cfg.assoc = true;
    vif[1].type = NL80211_IFTYPE_STATION;
    memcpy(vif[1].cfg.ap_addr, h.addr2, 6);
    dev.mt76 = 7915;
    phy = (struct mt76_phy){.hw = &hw, .band_idx = 1};
    hw.conf.flags = 0;
    skb = (struct sk_buff){.cb[0].band = NL80211_BAND_5GHZ,
                          .len = 16, .headlen = 16, .data = &h};
    writes = 0;
}
static void check(unsigned expected)
{
    mt7915_mac_rx_cf_end(&p, &skb, &h);
    assert(writes == expected);
}
#define SKIP(expr) do { init(); expr; check(0); } while (0)
int main(void)
{
    init();
    check(1);
    init();
    h.frame_control = 0xf4;
    vif[0] = vif[1];
    check(1);
    SKIP(dev.mt76 = 7916);
    SKIP(skb.cb[0].band = 0);
    SKIP(vif[1].cfg.assoc = false);
    SKIP(vif[1].type = 2);
    SKIP(vif[1].cfg.ap_addr[3] = 3);
    SKIP(h.duration_id = 1);
    SKIP(h.addr1[5] = 1);
    SKIP(skb.data = NULL);
    SKIP(h.addr2[0] = vif[1].cfg.ap_addr[0] = 1);
    SKIP(memset(h.addr2, 0, 6); memset(vif[1].cfg.ap_addr, 0, 6));
    SKIP(hw.conf.flags = IEEE80211_CONF_MONITOR);
    SKIP(hw.conf.flags = IEEE80211_CONF_OFFCHANNEL);
    for (int i = 0; i < 4; i++) {
        SKIP(phy.state = 1u << i);
        SKIP(skb.cb[0].flag = 1u << i);
    }
    for (int i = 0; i < 32; i++) {
        if (i != 16)
            SKIP(skb.len = i);
        if (i < 16)
            SKIP(skb.headlen = i);
    }
    const unsigned bad[] = {1, 2, 256, 512, 1024, 16384};
    for (int i = 0; i < 6; i++)
        SKIP(h.frame_control |= bad[i]);
}
"""


class WifiCFEnd(unittest.TestCase):
    def test_external_driver(self):
        self.assertIn('if (ieee80211_is_cfend(fc) || ieee80211_is_cfendack(fc))\n'
                      '\t\t\tmt7915_mac_rx_cf_end(phy, skb, hdr);', CODE)
        self.assertIn('mt7915-cf-end.patch', (WIFI / 'build.sh').read_text())

    def test_release(self):
        with tempfile.TemporaryDirectory() as tmp:
            exe = Path(tmp) / 'cfend'
            subprocess.run(['cc', '-std=gnu11', '-Wall', '-Werror', '-x', 'c', '-', '-o', exe],
                           input=STUBS + HANDLER + CASES, text=True, check=True)
            subprocess.run([exe], check=True)
