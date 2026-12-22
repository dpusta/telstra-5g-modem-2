"""Test the early boot fallback with stub firmware, without an ARM machine."""
from pathlib import Path
import runpy
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1] / 'kernel-port'
HEADER = ROOT / 'backport/arch/arm64/kernel/pi/meteor2-kaslr.h'


class Kaslr(unittest.TestCase):
    def test_firmware(self):
        with tempfile.TemporaryDirectory() as tmp:
            work = Path(tmp)
            for name in ('linux/arm-smccc.h', 'linux/soc/mediatek/mtk_sip_svc.h'):
                path = work / name
                path.parent.mkdir(parents=True, exist_ok=True)
                path.touch()
            code = r"""
#include <assert.h>
#include <stdint.h>
#include <string.h>
typedef uint32_t u32;
typedef uint64_t u64;
#define __init
#define MTK_SIP_SMC_CMD(id) (id)
struct arm_smccc_res { u64 a0, a1, a2, a3; };
static struct arm_smccc_res samples[2];
static int calls;
static int fdt_node_check_compatible(void *board, int node, const char *name)
{
    assert(node == 0);
    return strcmp(board, name);
}
static void arm_smccc_1_1_smc(int id, unsigned long magic, int a, int b, int c,
                               int d, int e, int f, struct arm_smccc_res *res)
{
    assert(id == 0x26a && magic == 0x74726e67UL);
    assert(!(a|b|c|d|e|f) && calls < 2);
    *res = samples[calls++];
}
#include "meteor2-kaslr.h"

int main(void)
{
    char board[] = "telstra,meteor2";
    assert(!meteor2_kaslr_seed("other") && calls == 0);
    assert(!meteor2_kaslr_seed(board) && calls == 1);
    calls = 0;
    samples[0] = (struct arm_smccc_res){0xffffffff, 2, 3, 4};
    assert(!meteor2_kaslr_seed(board) && calls == 1);
    calls = 0;
    samples[0] = (struct arm_smccc_res){1, 2, 1, 2};
    assert(!meteor2_kaslr_seed(board) && calls == 1);
    calls = 0;
    samples[0] = (struct arm_smccc_res){1, 2, 3, 4};
    assert(!meteor2_kaslr_seed(board) && calls == 2);
    calls = 0;
    samples[1] = samples[0];
    assert(!meteor2_kaslr_seed(board) && calls == 2);
    calls = 0;
    samples[1] = (struct arm_smccc_res){5, 6, 7, 8};
    assert(meteor2_kaslr_seed(board) == ((6ULL << 32) | 5) && calls == 2);
}
"""
            program = work / 'test'
            subprocess.run(['cc', '-std=c11', '-Wall', '-Werror', '-I', work,
                            '-I', HEADER.parent, '-x', 'c', '-', '-o', program],
                           input=code, text=True, check=True)
            subprocess.run([program], check=True)


    def test_patch_once_and_fail_on_source_drift(self):
        apply = runpy.run_path(str(ROOT / 'scripts/meteor2_kaslr.py'))['apply']
        with tempfile.TemporaryDirectory() as tmp:
            src = Path(tmp) / 'arch/arm64/kernel/pi/kaslr_early.c'
            src.parent.mkdir(parents=True)
            src.write_text('#include "pi.h"\n'
                           '\tseed = get_kaslr_seed(fdt, chosen);\n'
                           '\tif (!seed) {\n'
                           '\t\tif (!__early_cpu_has_rndr() ||\n'
                           '\t\t    !__arm64_rndr((unsigned long *)&seed))\n'
                           '\t\t\treturn 0;\n\t}\n')
            apply(tmp)
            patched = src.read_text()
            self.assertEqual(patched.count('meteor2_kaslr_seed(fdt)'), 1)
            self.assertIn('!__arm64_rndr((unsigned long *)&seed)) {\n'
                          '\t\t\tseed = meteor2_kaslr_seed(fdt);', patched)
            apply(tmp)
            self.assertEqual(src.read_text(), patched)
            src.write_text('#include "pi.h"\n')
            with self.assertRaises(SystemExit):
                apply(tmp)
