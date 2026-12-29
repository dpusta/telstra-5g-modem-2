"""Run the actual flow block ownership check on synthetic bindings."""
import unittest
from pathlib import Path
import subprocess
import tempfile


def function(source, name):
    start = source.index(name)
    return source[start:source.index('\n}', start) + 2] + '\n'


def check(code):
    with tempfile.TemporaryDirectory() as work:
        exe = Path(work) / 'check'
        subprocess.run(['cc', '-std=gnu11', '-O2', '-Werror', '-Wall', '-x', 'c', '-', '-o', exe],
                       input=code, text=True, check=True)
        subprocess.run([exe], check=True)


common = r"""
#include <stdbool.h>
#include <assert.h>
#define list_for_each_entry(e,h,link) for ((e)=*(h); (e); (e)=(e)->next)
"""


class PpeBinding(unittest.TestCase):
    def test_last_callback(self):
        patch = Path(__file__).resolve().parents[1] / 'kernel-port/scripts/mt6890-med-block.patch'
        flow = ''.join(line[1:] for line in patch.read_text().splitlines(True) if line.startswith('+'))
        check(common + r"""
struct mtk_eth { int id; };
struct mtk_mac { struct mtk_eth *hw; };
struct mtk_ppe_binding { struct mtk_mac *dev; void *block; };
struct flow_block_cb { struct mtk_ppe_binding *priv; struct flow_block_cb *next; };
struct flow_block_offload { struct flow_block_cb **driver_block_list; void *block; };
#define netdev_priv(d) (d)
#define flow_block_cb_priv(c) ((c)->priv)
""" + function(flow, 'static bool mt6890_block_in_use(') + r"""
int main(void)
{
    struct mtk_eth a,b;
    struct mtk_mac m1={&a},m2={&b};
    int x,y;
    struct mtk_ppe_binding bind1={&m1,&x},bind2={&m2,&y};
    struct flow_block_cb last={&bind1,0}, first={&bind2,&last}, *head=&first;
    struct flow_block_offload f={&head,&x};
    assert(mt6890_block_in_use(&a,&f));
    assert(!mt6890_block_in_use(&b,&f));
    f.block=&y;
    assert(!mt6890_block_in_use(&a,&f));
    assert(mt6890_block_in_use(&b,&f));
    head=0;
    assert(!mt6890_block_in_use(&b,&f));
}
""")
