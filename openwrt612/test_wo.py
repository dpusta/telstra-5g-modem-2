"""MT6890 WO pair, boot policy and receive-path safeguards."""
import hashlib
from pathlib import Path
import runpy
import subprocess
import tempfile
import unittest

HERE = Path(__file__).resolve().parent
SCRIPTS = HERE.parent / 'kernel-port/scripts'
PATCH = (SCRIPTS / 'mt6890-wo.patch').read_text()


class WEDReceive(unittest.TestCase):
    def test_firmware_pair_matches_loader_and_driver(self):
        spec = runpy.run_path(str(SCRIPTS / 'mt6890-wo.py'))
        loader = (HERE / 'files/usr/sbin/telstra-wifi').read_text()
        self.assertIn(f"fw->size != {spec['SIZE']}", PATCH)
        self.assertEqual(len(spec['IMAGES']), 2)
        for index, (crc, digest) in enumerate(spec['IMAGES']):
            name = f'mt6890_wo{index}.bin'
            self.assertIn(f'{digest}  {name}', loader)
            self.assertIn(f'mediatek/{name}', PATCH)
            self.assertIn(f'0x{crc:08x}', PATCH)

    def test_extract(self):
        blobs = [b'aaaa1111', b'bbbb2222']
        images = [(int.from_bytes(b[4:], 'little'), hashlib.sha256(b).hexdigest())
                  for b in blobs]
        EXTRACT = runpy.run_path(str(SCRIPTS / 'mt6890-wo.py'))['extract']
        EXTRACT.__globals__.update(SIZE=8, IMAGES=images)
        module = b'header' + blobs[1] + b'gap' + blobs[0] + b'tail'
        self.assertEqual(EXTRACT(module), blobs)
        for bad in (blobs[0], module * 2, module.replace(b'aaaa', b'xxxx'), b''):
            with self.assertRaises(ValueError):
                EXTRACT(bad)

    def test_policy(self):
        text = (HERE / 'files/usr/sbin/telstra-wifi').read_text()
        text = text[text.index('wed=0'):text.index('for m in mt76')]
        with tempfile.TemporaryDirectory() as work:
            folder = Path(work)
            param = folder / 'param'
            text = text.replace('/etc/', work+'/').replace('/lib/firmware/mediatek', work)
            text = text.replace('/sys/module/mtk_eth/parameters/mt6890_wo', str(param))
            for i, blob in enumerate((b'first', b'second')):
                name = 'mt6890_wo%d.bin' % i
                (folder / name).write_bytes(blob)
                digest = text.split('  '+name)[0][-64:]
                text = text.replace(digest, hashlib.sha256(blob).hexdigest())
            script = """
uci() { case "$3" in network.globals.wed_rx) echo "$RX";; *) echo "$TX";; esac; }
sync() { :; }
log() { :; }
TX=$1
RX=$2
""" + text + 'echo "$wed"'
            def test(tx, rx):
                param.write_text('0')
                result = subprocess.check_output(['sh','-ec',script,'test',tx,rx], text=True)
                return result.strip(), param.read_text().strip()
            self.assertEqual(test('0','1'), ('0','0'))
            self.assertEqual(test('1','0'), ('1','0'))
            self.assertEqual(test('1','1'), ('1','1'))
            once = folder / 'telstra-wed-rx-once'
            once.touch()
            self.assertEqual(test('0','0'), ('1','1'))
            self.assertFalse(once.exists())
            self.assertEqual(test('0','0'), ('0','0'))
            (folder/'mt6890_wo0.bin').write_bytes(b'wrong')
            self.assertEqual(test('1','1'), ('1','0'))
            (folder/'mt6890_wo1.bin').unlink()
            self.assertEqual(test('1','1'), ('1','0'))

    def test_platform_guards(self):
        self.assertIn('if (!skb || dev->hw->mt6890)', PATCH)
        self.assertIn('wed_clr(dev, MTK_WED_WDMA_INT_CTRL,', PATCH)
        self.assertIn('dev->sw_reorder = hw->mt6890;', PATCH)
        self.assertIn('!mtk_wed_sw_reorder(&dev->mmio.wed)', PATCH)
        self.assertIn('req.ring[0].base = cpu_to_le32(0x2000)', PATCH)
        self.assertIn('wocpu1_emi@50040000', PATCH)
