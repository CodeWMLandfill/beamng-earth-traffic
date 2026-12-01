"""Offline test of tools/make_gifs.py on a fake capture run (two times of day, a few frames each)."""
import json
import os
import shutil
import sys
import tempfile
import unittest

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
sys.path.insert(0, os.path.join(ROOT, 'tools'))

try:
    from PIL import Image
    import make_gifs  # noqa: E402
except ImportError:  # Pillow is only needed for this tool
    Image = None


@unittest.skipIf(Image is None, 'Pillow not installed')
class MakeGifs(unittest.TestCase):
    def test_run_to_gifs(self):
        run = tempfile.mkdtemp()
        try:
            slots = []
            for sid, label, shade in (('0300', '03:00 overnight', 40), ('1715', '17:15 PM peak', 200)):
                os.makedirs(os.path.join(run, sid))
                for i in range(4):
                    Image.new('RGB', (320, 180), (shade, 90 + i * 20, 60)).save(os.path.join(run, sid, f'f_{i:03d}.jpg'))
                slots.append({'id': sid, 'label': label, 'dir': sid, 'frames': 4,
                              'stats': [{'cw': 'NB', 'inView': 12, 'meanKmh': 95.0, 'flowVph': 1800}]})
            with open(os.path.join(run, 'manifest.json'), 'w') as f:
                json.dump({'run': 'x', 'fps': 6.67, 'slots': slots}, f)
            self.assertTrue(make_gifs.main([run, '--width', '200']))
            for name in ('0300.gif', '1715.gif', 'compare.gif'):
                p = os.path.join(run, name)
                self.assertTrue(os.path.isfile(p), name)
                with Image.open(p) as g:
                    self.assertEqual(g.n_frames, 4)
            with Image.open(os.path.join(run, 'compare.gif')) as g:
                self.assertGreater(g.width, 400)
        finally:
            shutil.rmtree(run)


if __name__ == '__main__':
    unittest.main()
