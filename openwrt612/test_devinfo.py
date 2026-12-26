"""Exercise the actual NVMEM reader with a synthetic little-endian LK tag."""
import struct
import unittest
from pathlib import Path
from subprocess import run
from tempfile import TemporaryDirectory

PORT = Path(__file__).resolve().parents[1] / "kernel-port/backport"
SOURCE = (PORT / "drivers/nvmem/m2-mtk-devinfo.c").read_text()
SHIM = r"""
#include <assert.h>
#include <errno.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <stdio.h>
typedef uint32_t u32;
typedef uint8_t u8;
struct device { int field; };
static int of_chosen = 1;
static u8 property[4096];
static int length;
#define GFP_KERNEL 0
static u32 get_unaligned_le32(const u8 *p) {
    return p[0] | p[1] << 8 | p[2] << 16 | (u32)p[3] << 24;
}
static const u8 *of_get_property(int chosen, const char *name, int *len) {
    assert(chosen && !strcmp(name, "atag,devinfo"));
    *len = length;
    return length < 0 ? NULL : property;
}
static u8 *devm_kmemdup(struct device *d, const u8 *p, size_t n, int flags) {
    (void)d;
    (void)flags;
    assert(p == property + 4 && n <= (size_t)length - 4);
    return memcpy(malloc(n), p, n);
}
"""
CHECK = r"""
int main(void) {
    struct device dev = {0};
    struct mtk_devinfo_priv data = {0};
    u8 output[sizeof(property)];
    length = fread(property, 1, sizeof(property), stdin);
    assert(length == 804);
    assert(devinfo_parse_dt(&data, &dev) == 0 && data.size == 800);
    assert(mtk_reg_read(&data, 0, output, data.size) == 0);
    assert(!memcmp(output, property + 4, data.size));
    assert(mtk_reg_read(&data, 0x78, output, 4) == 0);
    assert(!memcmp(output, property + 4 + 0x78, 4));
    assert(mtk_reg_read(&data, 0x1e0, output, 0x24) == 0);
    assert(!memcmp(output, property + 4 + 0x1e0, 0x24));
    assert(mtk_reg_read(&data, data.size, output, 4) == -EINVAL);
    free((void *)data.data);
    length--;
    assert(devinfo_parse_dt(&data, &dev) == -EINVAL);
    length = 3;
    assert(devinfo_parse_dt(&data, &dev) == -EINVAL);
    length = 4;
    memset(property, 0, 4);
    assert(devinfo_parse_dt(&data, &dev) == -EINVAL);
    length = -1;
    assert(devinfo_parse_dt(&data, &dev) == -ENXIO);
    return 0;
}
"""


class Devinfo(unittest.TestCase):
    def test_cells(self):
        code = SOURCE[SOURCE.index("struct mtk_devinfo_priv {"):
                      SOURCE.index("static int mtk_devinfo_probe")]
        with TemporaryDirectory() as work:
            binary = Path(work) / "test"
            run(["cc", "-x", "c", "-std=c11", "-Wall", "-Wextra", "-Werror",
                 "-o", binary, "-"], input=(SHIM + code + CHECK).encode(), check=True)
            data = struct.pack("<I", 200) + bytes(i % 256 for i in range(800))
            run([binary], check=True, input=data)
