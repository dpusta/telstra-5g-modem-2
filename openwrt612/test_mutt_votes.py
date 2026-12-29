"""Exercise the backported driver with a host-side C fixture."""
from pathlib import Path
import subprocess
import tempfile
import unittest


def function(source, name):
    start = source.index(name)
    return source[start:source.index('\n}', start) + 2] + '\n'


def check(code):
    with tempfile.TemporaryDirectory() as work:
        exe = Path(work) / 'check'
        subprocess.run(['cc', '-std=gnu11', '-O2', '-Werror', '-Wall', '-x', 'c', '-', '-o', exe],
                       input=code, text=True, check=True)
        subprocess.run([exe], check=True)


class MUTT(unittest.TestCase):
    def test_mutt_votes(self):
        base = Path(__file__).resolve().parents[1] / 'kernel-port/backport/drivers'
        common = r"""
#include <stdbool.h>
#include <assert.h>
#define list_for_each_entry(e,h,link) for ((e)=*(h); (e); (e)=(e)->next)
"""
        thermal = (base / 'thermal/mediatek/m2_md_cooling.c').read_text()
        check(common + r"""
#define MD_COOLING_TYPE_NO_IMS 1
struct mutt_platform_data { unsigned long max_lv; };
struct md_cooling_device {
    unsigned type, pa_id;
    unsigned long target_level;
    void *dev_data;
    struct md_cooling_device *next;
};
struct mutt_driver_data { struct mutt_platform_data *pdata; struct md_cooling_device *devices; };
""" + function(thermal, 'static unsigned long find_max_mutt_level(') + r"""
int main(void)
{
    struct mutt_platform_data p={9};
    struct mutt_driver_data d={.pdata=&p};
    struct md_cooling_device other={0,1,7,&d,0};
    struct md_cooling_device stop={1,0,1,&d,0};
    struct md_cooling_device normal={0,0,4,&d,&stop};
    unsigned pa;
    d.devices=&normal;
    assert(find_max_mutt_level(&normal,3,&pa)==9 && pa==0);
    assert(find_max_mutt_level(&stop,0,&pa)==4 && pa==0);
    stop.next=&other;
    assert(find_max_mutt_level(&stop,0,&pa)==7 && pa==1);
    assert(find_max_mutt_level(&other,8,&pa)==9 && pa==0);
    stop.target_level=0;
    assert(find_max_mutt_level(&normal,8,&pa)==8 && pa==0);
    assert(find_max_mutt_level(&normal,0,&pa)==7 && pa==1);
    other.target_level=0;
    assert(find_max_mutt_level(&normal,0,&pa)==0);
}
""")
