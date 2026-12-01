"""Offline test of tools/build_corridor.py on a synthetic OSM answer (no network):
two one-way motorways tagged I 405 (northbound at lon -122.20, southbound at -122.2003), one on-ramp and one
off-ramp on the northbound side, a managed (express) way that must be ignored, and a lanes gap to fill.
Writes tests/golden/fixture_pack.json, which tests/lua/test_pack.lua loads into the Lua model.

    python -m unittest discover tests/py
"""
import json
import os
import sys
import unittest

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
sys.path.insert(0, os.path.join(ROOT, 'tools'))
import build_corridor as bc  # noqa: E402


def fixture():
    els, nid = [], [0]

    def node(lat, lon):
        nid[0] += 1
        els.append(dict(type='node', id=nid[0], lat=lat, lon=lon))
        return nid[0]
    lat0, lat1 = 47.5790, 47.8160
    n = 60
    nb = [node(lat0 + (lat1 - lat0) * i / n, -122.20) for i in range(n + 1)]
    sb = [node(lat1 - (lat1 - lat0) * i / n, -122.2003) for i in range(n + 1)]
    ways = []

    def way(wid, nodes, **tags):
        ways.append(dict(type='way', id=wid, nodes=nodes, tags=tags))
    # NB split in 3 ways, the middle one without a lanes tag
    way(1, nb[0:21], highway='motorway', ref='I 405', oneway='yes', lanes='4', maxspeed='60 mph')
    way(2, nb[20:41], highway='motorway', ref='I 405', oneway='yes')
    way(3, nb[40:61], highway='motorway', ref='I 405;SR 527', oneway='yes', lanes='3', maxspeed='60 mph')
    way(4, sb, highway='motorway', ref='I 405', oneway='yes', lanes='4', maxspeed='60 mph')
    # express toll lane alongside NB (must be ignored)
    ex = [node(lat0 + (lat1 - lat0) * i / n, -122.1998) for i in range(n + 1)]
    way(5, ex, highway='motorway', ref='I 405', oneway='yes', lanes='2', name='I-405 Express Toll Lanes', toll='yes', hov='designated')
    # on-ramp joining nb[10], off-ramp leaving nb[30]
    r1 = node(lat0 + (lat1 - lat0) * 9 / n, -122.195)
    way(6, [r1, nb[10]], highway='motorway_link', oneway='yes', lanes='1', destination='I 405 North')
    r2 = node(lat0 + (lat1 - lat0) * 31 / n, -122.195)
    way(7, [nb[30], r2], highway='motorway_link', oneway='yes', lanes='1', destination='NE 85th St')
    return dict(elements=els + ways)


class BuildCorridorTest(unittest.TestCase):
    def test_fixture_pack(self):
        path = os.path.join(ROOT, 'tests', 'golden', 'osm_fixture.json')
        with open(path, 'w') as f:
            json.dump(fixture(), f)
        out = os.path.join(ROOT, 'tests', 'golden', 'fixture_pack.json')
        pack = bc.main(['--osm-file', path, '--no-hpms', '--aadt', '90000', '--out', out])
        nb, sb = pack['carriageways']
        self.assertEqual(nb['id'], 'NB')
        self.assertAlmostEqual(nb['length_m'], 26350, delta=300)
        self.assertEqual(len(nb['lanes']), len(nb['points']) - 1)
        self.assertEqual(nb['lanes'][0], 4)
        self.assertEqual(nb['lanes'][25], 4, 'gap filled from the previous way')
        self.assertEqual(nb['lanes'][-1], 3)
        self.assertNotIn(5, nb['osmWays'], 'express lanes ignored')
        kinds = [(r['kind'], round(r['s_m'])) for r in nb['ramps']]
        self.assertEqual([k for k, _ in kinds], ['on', 'off'])
        self.assertAlmostEqual(nb['ramps'][0]['s_m'], 10 / 60 * 26350, delta=50)
        self.assertEqual(nb['demand']['tier'], 3)
        self.assertEqual(sb['opposite'], 'NB')
        self.assertAlmostEqual(nb['speed_kmh'][0], 96.6, delta=0.1)


if __name__ == '__main__':
    unittest.main()
