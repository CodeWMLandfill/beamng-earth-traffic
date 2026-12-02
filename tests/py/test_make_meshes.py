"""tools/make_meshes.py: the committed meshes and shapes.lua match the generator, meshes stay small, the two-level
files carry BeamNG's static-mesh LOD names, and the faces point outwards."""
import json
import os
import sys
import tempfile
import unittest

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
sys.path.insert(0, os.path.join(ROOT, 'tools'))
import make_meshes  # noqa: E402


class MakeMeshes(unittest.TestCase):
    def test_committed_files_match_generator(self):
        tmp = tempfile.mkdtemp()
        for v in make_meshes.VARIANTS:
            for suffix, levels in (('', [(v['name'], make_meshes.car(v))]),
                                   ('_lod', [(v['name'] + '_a80', make_meshes.car(v)),
                                             (v['name'] + '_a8', make_meshes.car(v, False))])):
                path = os.path.join(tmp, v['name'] + suffix + '.dae')
                make_meshes.write_dae(path, levels)
                with open(path) as a, open(os.path.join(make_meshes.OUT, v['name'] + suffix + '.dae')) as b:
                    self.assertEqual(a.read(), b.read(), 'regenerate: python tools/make_meshes.py (%s%s)' % (v['name'], suffix))
        lua = os.path.join(tmp, 'shapes.lua')
        make_meshes.write_lua(lua, [make_meshes.info(v) for v in make_meshes.VARIANTS], make_meshes.materials())
        with open(lua) as a, open(make_meshes.LUA_OUT) as b:
            self.assertEqual(a.read(), b.read(), 'regenerate shapes.lua: python tools/make_meshes.py')
        # BeamNG only finds materials next to a shape under this name (else it writes grey stand-ins)
        with open(os.path.join(make_meshes.OUT, 'main.materials.json')) as f:
            self.assertEqual(json.load(f), make_meshes.materials(), 'regenerate main.materials.json')
        self.assertTrue(make_meshes.materials()['hwt_body']['Stages'][0].get('instanceDiffuse'),
                        'hwt_body takes the paint (puppets.lua tells ours from the stand-ins by this)')

    def test_budget_and_lod_names(self):
        for v in make_meshes.VARIANTS:
            hi, lo = make_meshes.car(v), make_meshes.car(v, False)
            self.assertLess(hi.count(), 1400, v['name'])
            self.assertLess(lo.count(), 300, v['name'])
            self.assertLessEqual(len(lo.parts), 4, v['name'] + ': far level uses few materials')
            lo_b, hi_b = hi.bounds()
            self.assertAlmostEqual(hi_b[1] - lo_b[1], v['L'], delta=0.12, msg=v['name'] + ' length')
            self.assertAlmostEqual(lo_b[2], 0.0, delta=0.01, msg=v['name'] + ' sits on the ground')
            with open(os.path.join(make_meshes.OUT, v['name'] + '_lod.dae')) as f:
                x = f.read()
            for name in ('base00', 'start01', v['name'] + '_a80', v['name'] + '_a8'):
                self.assertIn('name="%s"' % name, x)

    def test_faces_point_outwards(self):
        # most of the body's area must face away from the car's centre line (a flipped loft would fail this)
        for v in make_meshes.VARIANTS:
            m = make_meshes.car(v)
            good = bad = 0.0
            for mt in ('hwt_body', 'hwt_glass'):
                for t in m.parts.get(mt, []):
                    n = make_meshes._normal(*t)
                    c = make_meshes._centroid(t)
                    d = (c[0], 0.0, c[2] - 0.9)
                    area = 0.5 * sum(x * x for x in make_meshes._cross(make_meshes._sub(t[1], t[0]),
                                                                       make_meshes._sub(t[2], t[0]))) ** 0.5
                    if make_meshes._dot(n, d) >= 0 or abs(n[1]) > 0.7:
                        good += area
                    else:
                        bad += area
            self.assertGreater(good / (good + bad), 0.9, v['name'])


if __name__ == '__main__':
    unittest.main()
