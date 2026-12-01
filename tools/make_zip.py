#!/usr/bin/env python3
"""Packs the mod into dist/hwTraffic.zip (the game's folders at the zip's top) for <BeamNG user folder>/mods/.

    python tools/make_zip.py              # also regenerates the puppet meshes first
"""
import os
import subprocess
import sys
import zipfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
MOD = os.path.join(ROOT, 'mod')


def main():
    subprocess.check_call([sys.executable, os.path.join(ROOT, 'tools', 'make_meshes.py')])
    os.makedirs(os.path.join(ROOT, 'dist'), exist_ok=True)
    out = os.path.join(ROOT, 'dist', 'hwTraffic.zip')
    n = 0
    with zipfile.ZipFile(out, 'w', zipfile.ZIP_DEFLATED) as z:
        for base, _, files in os.walk(MOD):
            for f in sorted(files):
                if f.endswith(('.cdae', '.pyc')) or f.startswith('.'):
                    continue
                full = os.path.join(base, f)
                z.write(full, os.path.relpath(full, MOD).replace(os.sep, '/'))
                n += 1
    print(f'wrote {os.path.relpath(out, ROOT)} ({n} files)')


if __name__ == '__main__':
    main()
