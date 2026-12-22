#!/usr/bin/env python3
"""Check kernel modules against the build they are staged from.

usage: check-modules.py <kernel output dir> <manifest> <module path relative to the dir>=<staged copy>...

The staged copy of every module must match the manifest, which must also list this build's kernel.notes, and carry a
valid signature by the certificate found in this build's Image. This catches mixed, stale or damaged builds. It is not
protection from someone who can write to the output folder; the running kernel enforces the signature itself.
"""
import hashlib
from pathlib import Path
import struct
import subprocess
import sys
import tempfile

RELEASE = b'6.12.122'
MAGIC = b'~Module signature appended~\n'


def die(message):
    raise SystemExit('check-modules: ' + message)


def split(module, name):
    if not module.endswith(MAGIC):
        die(f'{name}: not signed')
    body = module[:-len(MAGIC)]
    if len(body) < 12:
        die(f'{name}: truncated')
    head, length = struct.unpack('>8sI', body[-12:])
    body = body[:-12]
    if head != bytes((0, 0, 2, 0, 0, 0, 0, 0)) or not 4 < length < len(body):
        die(f'{name}: unexpected signature format')
    content, signature = body[:-length], body[-length:]
    if signature[:2] != b'\x30\x82' or int.from_bytes(signature[2:4], 'big') + 4 != length:
        die(f'{name}: signature has extra or missing data')
    if b'vermagic=' + RELEASE + b' ' not in content:
        die(f'{name}: built for another kernel release')
    return content, signature


def main(argv):
    if len(argv) < 4:
        die(__doc__)
    out, names = Path(argv[1]), argv[3:]
    listed = {}
    for line in (out / argv[2]).read_text().splitlines():
        digest, _, name = line.partition(' ')
        listed[name.strip().lstrip('*')] = digest
    if listed.get('kernel.notes') != hashlib.sha256((out / 'kernel.notes').read_bytes()).hexdigest():
        die(f'{argv[2]} does not belong to this kernel.notes')
    cert = (out / 'signing_key.x509').read_bytes()
    if len(cert) < 256 or cert not in (out / 'Image').read_bytes():
        die('signing_key.x509 is not the certificate built into Image')
    with tempfile.TemporaryDirectory() as tmp:
        pem, data, sig = (Path(tmp) / n for n in ('cert.pem', 'data', 'sig'))
        subprocess.run(['openssl', 'x509', '-inform', 'DER', '-in', out / 'signing_key.x509', '-out', pem], check=True)
        for pair in names:
            name, _, staged = pair.partition('=')
            module = Path(staged).read_bytes()
            if listed.get(name) != hashlib.sha256(module).hexdigest():
                die(f'{name}: missing from {argv[2]} or changed')
            content, signature = split(module, name)
            data.write_bytes(content)
            sig.write_bytes(signature)
            result = subprocess.run(['openssl', 'cms', '-verify', '-binary', '-inform', 'DER', '-in', sig, '-content', data,
                                     '-certfile', pem, '-nointern', '-noverify', '-out', '/dev/null'], capture_output=True)
            if result.returncode:
                die(f'{name}: signature does not verify')


if __name__ == '__main__':
    main(sys.argv)
