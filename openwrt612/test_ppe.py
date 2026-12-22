"""Exercise the MT6890 flowtable attach/detach path without a router."""
from pathlib import Path
import subprocess
import tempfile
import unittest


SCRIPTS = Path(__file__).resolve().parents[1] / 'kernel-port/scripts'
PATCH = (SCRIPTS / 'mt6890-ppe.patch').read_text()


class EthernetPPE(unittest.TestCase):
    def test_format_and_inputs(self):
        files = {line[6:] for line in PATCH.splitlines() if line.startswith('+++ b/')}
        self.assertEqual(files, {line.split()[1] for line in
                                 (SCRIPTS / 'mt6890-ppe.inputs').read_text().splitlines()})
        for item in ('.hash_offset = 4,', '.foe_entry_size = 96,', 'return GENMASK(13, 0);',
                     'err < 0 && err != -EOPNOTSUPP', 'dev_get_by_index_rcu(',
                     'FLOW_DISSECTOR_KEY_CVLAN', 'addr_type != FLOW_DISSECTOR_KEY_IPV4_ADDRS'):
            self.assertIn(item, PATCH)

    def test_lifecycle(self):
        hunk = PATCH.split('@@ int mtk_eth_setup_tc(', 1)[1].split('@@', 1)[0]
        body = '\n'.join(line[1:] for line in hunk.splitlines() if line.startswith('+'))
        source = """
#include <assert.h>
#include <errno.h>
typedef unsigned int u32;
struct flow_block_offload { int command; };
struct mtk_flow_entry { int cookie; struct mtk_flow_entry *link; };
struct flow_cls_offload { int cookie; };
struct map { u32 gdma_to_ppe[1]; };
struct soc { int mt6890_ppe; struct map *reg_map; };
struct mtk_eth {
    struct soc *soc;
    struct mtk_flow_entry *ppe_rules;
    unsigned ppe_users, dma_refcnt, netdev[3], regs[3];
};
struct mtk_mac { struct mtk_eth *hw; };
enum { FLOW_BLOCK_BIND, FLOW_BLOCK_UNBIND, TC_SETUP_FT };
static int error, locked, cleared;
#define netdev_priv(d) (d)
#define net_eq(a,b) 1
#define mtk_eth_setup_tc_block(d,f) error
#define mutex_lock(m) assert(!locked++)
#define mutex_unlock(m) assert(!--locked)
#define refcount_read(p) (*(p))
#define MTK_MAX_DEVS 3
#define MTK_GDMA_TO_PDMA 0
#define MTK_GDMA_FWD_CFG(i) (i)
#define mtk_m32(e,m,v,i) ((e)->regs[i]=((e)->regs[i]&~(m))|(v))
#define list_for_each_entry_safe(e,n,h,l) for(e=*(h); e && ((n=e->link),1); e=n)
static void mtk_flow_offload_destroy(struct mtk_eth *e,struct flow_cls_offload *f) {
    assert(locked && e->ppe_rules->cookie == f->cookie);
    e->ppe_rules=e->ppe_rules->link;
    cleared++;
}
static int setup(struct mtk_mac *dev,int type,void *type_data) {
""" + body + """
    return -1;
}
int main(void) {
    struct map map={{0x3333}};
    struct soc soc={1,&map};
    struct mtk_eth eth={.soc=&soc,.netdev={1,1,0},.regs={0xabcd0000,0,9}};
    struct mtk_mac mac={&eth};
    struct flow_block_offload f={FLOW_BLOCK_BIND};
    struct mtk_flow_entry last={2,0},first={1,&last};
    assert(setup(&mac,-1,&f)==-EOPNOTSUPP);
    error=-ENOMEM;
    assert(setup(&mac,TC_SETUP_FT,&f)==error && !eth.ppe_users);
    error=0;
    assert(!setup(&mac,TC_SETUP_FT,&f) && eth.regs[1]==0);
    eth.dma_refcnt=1;
    assert(!setup(&mac,TC_SETUP_FT,&f) && eth.ppe_users==2);
    assert(eth.regs[0]==0xabcd3333 && eth.regs[1]==0x3333 && eth.regs[2]==9);
    eth.ppe_rules=&first;
    f.command=FLOW_BLOCK_UNBIND;
    assert(!setup(&mac,TC_SETUP_FT,&f) && eth.ppe_users==1);
    assert(!eth.ppe_rules && cleared==2 && eth.regs[1]==0x3333);
    assert(!setup(&mac,TC_SETUP_FT,&f) && !eth.ppe_users);
    assert(!locked && eth.regs[0]==0xabcd0000 && !eth.regs[1] && eth.regs[2]==9);
}
"""
        with tempfile.TemporaryDirectory() as tmp:
            exe = Path(tmp) / 'ppe'
            subprocess.run(['cc', '-std=c11', '-Wall', '-Werror', '-x', 'c', '-', '-o', exe],
                           input=source, text=True, check=True)
            subprocess.run([exe], check=True)
