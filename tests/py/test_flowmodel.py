"""Flow model (tools/usdata/flowmodel.py): the exported trees, road attributes from OSM refs, features on synthetic
grids and the tier-4 runs it gives a chain in conflate. No network."""
import math
import os
import sys
import unittest

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
sys.path.insert(0, os.path.join(ROOT, 'tools'))
from usdata import conflate, flowmodel  # noqa: E402

try:
    import numpy as np
    import scipy  # noqa: F401
    HAVE_NP = True
except ImportError:
    HAVE_NP = False


class TestTrees(unittest.TestCase):
    def test_eval(self):
        # x0 <= 1 ? (x1 missing -> left (NaN rule) : x1 <= 0.5 ? 1 : 2) : 3;  second tree: missing as zero
        m = {'trees': [
            [[0, 1, -1, -1, -1], [1.0, 0.5, 0, 0, 0], [1, 2, -1, -1, -1], [4, 3, -1, -1, -1], [0, 1, 0, 0, 0],
             [0, 0, 1.0, 2.0, 3.0]],
            [[0, -1, -1], [0.5, 0, 0], [1, -1, -1], [2, -1, -1], [2, 0, 0], [0, 10.0, 20.0]]]}
        nan = float('nan')
        self.assertEqual(flowmodel.eval_trees(m, [0.0, 0.2]), 1.0 + 10.0)
        self.assertEqual(flowmodel.eval_trees(m, [0.0, 0.9]), 2.0 + 10.0)
        self.assertEqual(flowmodel.eval_trees(m, [0.0, nan]), 1.0 + 10.0)
        self.assertEqual(flowmodel.eval_trees(m, [2.0, 0.2]), 3.0 + 20.0)
        self.assertEqual(flowmodel.eval_trees(m, [nan, 0.2]), 3.0 + 10.0)   # missing x0: right in tree 1, as 0 in tree 2

    def test_shipped_model(self):
        m = flowmodel.load()
        names = m['aadt']['features']
        for n in ('lanes_dir', 'access_full', 'ref_type', 'pop10', 'corr120_min', 'd_metro', 'fwy_km15', 'ramp_km1.5',
                  'routes2', 'poi3'):
            self.assertIn(n, names)
        self.assertGreater(len(m['aadt']['trees']), 100)
        # monotone in lanes, everything else equal (a typical suburban spot)
        x = {n: 0.0 for n in names}
        x.update(pop1=8, pop3=10, pop10=12, pop30=13.5, pop100=14.5, pop300=15.5, d_core=1, d_metro=2.5,
                 d_bigmetro=3.5, fwy_km3=2, fwy_km15=4, fwy_km50=5.5, poi1=5, poi3=7, poi10=9, poi30=10.5,
                 access_full=1)
        prev = 0
        for lanes in (2, 3, 4):
            x['lanes_dir'] = lanes
            a = math.exp(flowmodel.eval_trees(m['aadt'], [x[n] for n in names]))
            self.assertGreater(a, prev)
            self.assertTrue(5000 < a < 400000, a)
            prev = a
        for cls in ('motorway', 'trunk'):
            self.assertIn('any', m['lite'][cls])

    def test_road_features(self):
        f = flowmodel.road_features(3, True, 'I 80')
        self.assertEqual((f['ref_type'], f['ref_major'], f['ref_spur'], f['lanes_dir']), (0, 1, 0, 3))
        self.assertEqual(flowmodel.road_features(2, True, 'I 405')['ref_spur'], 1)
        self.assertEqual(flowmodel.road_features(2, False, 'US 2')['ref_type'], 1)
        self.assertEqual(flowmodel.road_features(2, True, 'SR 520')['ref_type'], 2)
        self.assertEqual(flowmodel.road_features(3, True, 'M1')['ref_type'], 0)
        self.assertEqual(flowmodel.road_features(2, False, 'A414')['ref_type'], 1)
        self.assertEqual(flowmodel.road_features(2, True, 'A7')['ref_type'], 0)
        self.assertTrue(math.isnan(flowmodel.road_features(2, True, '')['ref_digits']))
        self.assertEqual(flowmodel.road_features(None, True, '')['lanes_dir'], 2)


def chain(lat0, lat1, lon, ref='I 5', lanes=3):
    n = 41
    pts = [[lat0 + (lat1 - lat0) * k / (n - 1), lon] for k in range(n)]
    s = [k * (lat1 - lat0) / (n - 1) * 111320 for k in range(n)]
    return dict(points=pts, s=s, lanes=[lanes] * (n - 1), length_m=s[-1], ref=ref, name='', fclass=2,
                ramps=[dict(s_m=s[-1] / 2, kind='on')], bbox=[lat0, lon, lat1, lon])


@unittest.skipUnless(HAVE_NP, 'needs numpy and scipy')
class TestContext(unittest.TestCase):
    def grids(self, city):
        bb = (-124.0, 45.0, -120.0, 49.0)
        pop = flowmodel.Grid.empty(bb)
        lon = np.full(400, -122.3)
        lat = np.full(400, city)
        pop.add_points(lon + np.random.RandomState(1).normal(0, 0.03, 400),
                       lat + np.random.RandomState(2).normal(0, 0.03, 400), np.full(400, 5000.0))
        pop.finish()
        pl = flowmodel.Grid.empty(bb)
        pl.add_points(lon, lat, np.full(400, 10.0))
        return pop, pl.finish()

    def test_city_is_busier(self):
        c = chain(46.5, 48.0, -122.3)
        pop, pl = self.grids(47.6)
        fm = flowmodel.FlowModel.__new__(flowmodel.FlowModel)
        fm.m, fm.ctx, fm.urban_cut = flowmodel.load(), flowmodel.Context([c], pop, pl), 7.9
        road = []
        for _ in range(2):
            r = flowmodel.road_features(3, True, 'I 5')
            r['_ref'] = 'I 5'
            road.append(r)
        p = fm.predict([-122.3, -122.3], [47.6, 46.6], [math.pi / 2] * 2, road)
        self.assertGreater(p[0]['aadt'], p[1]['aadt'])
        self.assertTrue(p[0]['urban'])
        self.assertFalse(p[1]['urban'])
        self.assertTrue(0 <= p[1]['semi'] <= 0.6)
        f = fm.ctx.features([-122.3], [47.26], [math.pi / 2], road[:1])[0]
        self.assertAlmostEqual(f['routes2'], 0)       # only its own route around
        self.assertGreater(f['fwy_km3'], 0)
        self.assertGreater(f['ramp_km5'], 0)          # the chain's one ramp is ~1 km away


class FakeFlow:
    def __init__(self):
        self.calls = 0

    def predict(self, lon, lat, hdg, road):
        self.calls += 1
        return [dict(aadt=50000.0 + 1000 * (la > 47.3), semi=0.12, urban=True) for la in lat]


class TestConflate(unittest.TestCase):
    def test_tier4_from_model(self):
        c = chain(47.0, 47.6, -122.3)
        sidx = conflate.SectionIndex([])
        fl = FakeFlow()
        conflate.conflate_chain(c, sidx, {}, [], [], 'WA', 2026, flow=fl)
        infos = c['data']['infos']
        self.assertEqual(fl.calls, 1)
        self.assertEqual({i['res'] for i in infos}, {'model'})
        self.assertEqual(len(infos), 2)               # two predicted levels -> two infos
        self.assertEqual(infos[0]['semiPct'], 12)
        self.assertAlmostEqual(infos[0]['dirAadt'], infos[0]['aadt'] / 2, delta=1)
        self.assertEqual(infos[0]['grade'], 'D')      # model 15 + default profile 5 + age 25 = 45
        # one odd sample in a smooth stretch is smoothed away
        sm = conflate._smooth([0, 1, 2, 3, 4, 10, 11], [dict(aadt=a) for a in (100, 100, 900, 100, 100, 50, 60)])
        self.assertEqual([round(p['aadt']) for p in sm], [100, 100, 100, 100, 100, 60, 60])
        # without a model: the old default
        c2 = chain(47.0, 47.6, -122.3)
        conflate.conflate_chain(c2, sidx, {}, [], [], 'WA', 2026)
        self.assertEqual({i['res'] for i in c2['data']['infos']}, {'default'})


if __name__ == '__main__':
    unittest.main()
