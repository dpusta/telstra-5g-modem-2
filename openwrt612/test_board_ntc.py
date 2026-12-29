"""Simulate five NTC probes and independent calibration lifetimes."""
from pathlib import Path
import subprocess
import tempfile
import unittest


class BoardNTC(unittest.TestCase):
    def test_independent_calibration(self):
        drivers = Path(__file__).resolve().parents[1] / 'kernel-port/backport/drivers'
        src = (drivers / 'thermal/mediatek/m2_board_temp.c').read_text()
        probe = src.split('static int board_ntc_probe(', 1)[1]
        setup = probe[probe.index('defaults = of_device_get_match_data'):probe.index('platform_set_drvdata')]
        code = r"""
#include <assert.h>
#include <errno.h>
#include <stdlib.h>
#include <string.h>
struct device { int id; };
struct platform_device { struct device dev; };
struct pmic_auxadc_data { unsigned *pullup_v; };
struct board_ntc_info { struct pmic_auxadc_data *adc_data; };
static const struct pmic_auxadc_data config;
static int board_ntc_init_auxadc_data(struct device *d, struct pmic_auxadc_data *data) {
    data->pullup_v = malloc(sizeof(unsigned));
    *data->pullup_v = 1800 + d->id;
    return 0;
}
#define devm_kmemdup(dev,p,n,gfp) memcpy(malloc(n),p,n)
#define of_device_get_match_data(dev) (&config)
static int setup(struct platform_device *pdev, struct board_ntc_info *ntc_info) {
    const struct pmic_auxadc_data *defaults;
    int ret;
""" + setup + r"""
    return 0;
}
int main(void) {
    struct board_ntc_info sensors[5] = {};
    for (int i = 0; i < 5; i++) {
        struct platform_device dev = { .dev.id = i };
        assert(!setup(&dev, &sensors[i]));
    }
    for (int i = 0; i < 5; i++) {
        struct pmic_auxadc_data *data = sensors[i].adc_data;
        assert(*data->pullup_v == 1800u + i);
        free(data->pullup_v);
        free(data);
    }
    assert(!config.pullup_v);
}
"""
        with tempfile.TemporaryDirectory() as tmp:
            binary = Path(tmp) / 'ntc'
            subprocess.run(['cc', '-std=gnu11', '-Wall', '-Werror', '-x', 'c',
                            '-', '-o', binary], input=code, text=True, check=True)
            subprocess.run([binary], check=True)
