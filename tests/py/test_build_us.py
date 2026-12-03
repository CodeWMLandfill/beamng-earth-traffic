"""Offline test of tools/build_us.py on synthetic data (no network): a divided interstate (I 5, two carriageways
20 km north-south) with an on-ramp and an off-ramp, a second motorway (I 90 eastbound) that merges into it, HPMS
sections under I 5 (two AADT values, a gap with none), TMAS volumes in both file layouts plus a station file, and a
detector CSV. Writes tests/golden/us/, which tests/lua/test_usdata.lua loads into the Lua model.

    python -m unittest discover tests/py
"""
import json
import os
import shutil
import struct
import sys
import tempfile
import unittest
import zipfile

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
sys.path.insert(0, os.path.join(ROOT, 'tools'))
import build_us  # noqa: E402
from usdata import feeds, hpms, osm, quality, tmas  # noqa: E402

LAT0, LAT1, LON = 47.50, 47.68, -122.30   # 20 km of I 5
DLON = 0.0004                              # ~30 m between the carriageways


def osm_fixture():
    els, nid = [], [0]

    def node(lat, lon):
        nid[0] += 1
        els.append(dict(type='node', id=nid[0], lat=lat, lon=lon))
        return nid[0]
    n = 80
    nb = [node(LAT0 + (LAT1 - LAT0) * i / n, LON) for i in range(n + 1)]
    sb = [node(LAT1 - (LAT1 - LAT0) * i / n, LON - DLON) for i in range(n + 1)]
    ways = []

    def way(wid, nodes, **tags):
        ways.append(dict(type='way', id=wid, nodes=nodes, tags=tags))
    way(1, nb[:41], highway='motorway', ref='I 5', oneway='yes', lanes='4', maxspeed='60 mph')
    way(2, nb[40:], highway='motorway', ref='I 5', oneway='yes', lanes='3', maxspeed='60 mph')
    way(3, sb, highway='motorway', ref='I 5', oneway='yes', lanes='4')
    # I 90 eastbound, 8 km, merging into I 5 NB at nb[60]
    e = [node(LAT0 + (LAT1 - LAT0) * 60 / n - 0.0001 * (30 - i) * 0, LON - 0.1 + 0.1 * i / 30) for i in range(30)]
    way(4, e + [nb[60]], highway='motorway', ref='I 90', oneway='yes', lanes='2')
    r1 = node(LAT0 + (LAT1 - LAT0) * 19 / n, LON + 0.004)
    way(5, [r1, nb[20]], highway='motorway_link', oneway='yes', destination='I 5 North')
    r2 = node(LAT0 + (LAT1 - LAT0) * 31 / n, LON + 0.004)
    way(6, [nb[30], r2], highway='motorway_link', oneway='yes', destination='Main St')
    ex = [node(LAT0 + (LAT1 - LAT0) * i / n, LON + 0.0003) for i in range(n + 1)]
    way(7, ex, highway='motorway', ref='I 5', oneway='yes', name='I-5 Express Lanes', hov='designated')
    return dict(elements=els + ways)


def hpms_fixture():
    """Centreline sections under I 5: km 0-10 AADT 120000 (2023), km 10-16 AADT 90000 (2019), nothing past km 16."""
    def line(a, b):
        return [[LON - DLON / 2, LAT0 + (LAT1 - LAT0) * t] for t in (a, (a + b) / 2, b)]
    feats = [
        dict(type='Feature', geometry=dict(type='LineString', coordinates=line(0, 0.5)),
             properties=dict(state_code=53, f_system=1, aadt=120000, aadt_d='2023-01-01T00:00:00.000', facility_type=2,
                             through_lanes=8, urban_id=80389, route_number='5', aadt_single_unit=4000,
                             aadt_combination=8000)),
        dict(type='Feature', geometry=dict(type='MultiLineString', coordinates=[line(0.5, 0.8)]),
             properties=dict(STATE_CODE='53', F_SYSTEM='1', AADT='90000', YEAR_RECORD='2019', FACILITY_TYPE='2',
                             URBAN_ID='80389', ROUTE_NUMBER='5')),
        dict(type='Feature', geometry=dict(type='LineString', coordinates=[[LON + 0.5, LAT0], [LON + 0.5, LAT1]]),
             properties=dict(state_code=53, f_system=4, aadt=5000)),   # class 4: filtered out
    ]
    return dict(type='FeatureCollection', features=feats)


def tmas_lines():
    """Station 000123 in WA (53), class 1U, direction 1 (north), lane 0: 4 weeks, weekday peak at 07-08."""
    import datetime
    out = []
    d0 = datetime.date(2024, 3, 3)
    for k in range(28):
        d = d0 + datetime.timedelta(days=k)
        dow = (d.isoweekday() % 7) + 1     # 1 = Sunday
        base = 2000 if dow in (1, 7) else 3000
        vols = [base // 4] * 24
        if dow not in (1, 7):
            vols[7] = vols[8] = 6000
        if k % 2:
            out.append('3|53|1U|000123|1|0|2024|%02d|%02d|%d|' % (d.month, d.day, dow) + '|'.join(map(str, vols)) + '|0')
        else:
            out.append('3531U00012310%02d%02d%02d%d' % (24, d.month, d.day, dow) + ''.join('%05d' % v for v in vols) + '0')
    return out


def write_shapefile(base, lines, rows):
    """Minimal polyline shapefile writer (for the reader test)."""
    recs = b''
    for k, pts in enumerate(lines):
        xs, ys = [p[0] for p in pts], [p[1] for p in pts]
        body = struct.pack('<i4dii', 3, min(xs), min(ys), max(xs), max(ys), 1, len(pts)) + struct.pack('<i', 0)
        body += b''.join(struct.pack('<2d', *p) for p in pts)
        recs += struct.pack('>2i', k + 1, len(body) // 2) + body
    hdr = struct.pack('>7i', 9994, 0, 0, 0, 0, 0, (100 + len(recs)) // 2) + struct.pack('<2i4d4d', 1000, 3, 0, 0, 0, 0, 0, 0, 0, 0)
    with open(base + '.shp', 'wb') as f:
        f.write(hdr + recs)
    fields = [('F_SYSTEM', 'N', 2), ('AADT', 'N', 8), ('THROUGH_LA', 'N', 2), ('ROUTE_NUMB', 'C', 6)]
    hlen = 32 + 32 * len(fields) + 1
    rlen = 1 + sum(f[2] for f in fields)
    db = struct.pack('<B3BIHH20x', 3, 124, 1, 1, len(rows), hlen, rlen)
    for name, t, ln in fields:
        db += name.encode().ljust(11, b'\0') + t.encode() + b'\0' * 4 + bytes([ln, 0]) + b'\0' * 14
    db += b'\x0d'
    for r in rows:
        db += b' ' + b''.join(str(r[i]).rjust(f[2]).encode() if f[1] == 'N' else str(r[i]).ljust(f[2]).encode()
                              for i, f in enumerate(fields))
    with open(base + '.dbf', 'wb') as f:
        f.write(db + b'\x1a')
    with open(base + '.prj', 'w') as f:
        f.write('GEOGCS["GCS_WGS_1984",DATUM["D_WGS_1984"]]')


class ReadersTest(unittest.TestCase):
    def test_shapefile(self):
        d = tempfile.mkdtemp()
        try:
            base = os.path.join(d, 'wa')
            write_shapefile(base, [[(-122.3, 47.5), (-122.3, 47.6)]], [(1, 120000, 8, 'I5')])
            with zipfile.ZipFile(os.path.join(d, 'wa.zip'), 'w') as z:
                for ext in ('.shp', '.dbf', '.prj'):
                    z.write(base + ext, 'wa' + ext)
            for p in (base + '.shp', os.path.join(d, 'wa.zip')):
                secs = hpms.read_file(p)
                self.assertEqual(len(secs), 1)
                s = secs[0]
                self.assertEqual((s['f_system'], s['aadt'], s['lanes'], s['route']), (1, 120000, 8, 'I5'))
                self.assertAlmostEqual(s['parts'][0][0][0], 47.5)   # (lat, lon)
        finally:
            shutil.rmtree(d)

    def test_tmas_layouts(self):
        recs = [tmas.parse_volume_line(x) for x in tmas_lines()]
        self.assertTrue(all(recs))
        self.assertEqual({r['year'] for r in recs}, {2024})
        self.assertEqual(recs[0]['cls'], 1)
        self.assertTrue(recs[0]['urban'])
        self.assertEqual(recs[0]['sid'], '123')
        self.assertEqual(tmas.parse_fc('12'), (2, True))
        self.assertIsNone(tmas.parse_volume_line('3|53|header'))

    def test_hpms_api_state_field(self):
        # the 2024 dataset on data.transportation.gov names the state column stateid, not state_code
        s = hpms.normalise(dict(stateid='53', f_system='1', aadt='131538', facility_type='2'),
                           [[(48.0, -122.17), (48.01, -122.17)]])
        self.assertEqual(s['state'], 'WA')

    def test_tmas_api(self):
        # rows as data.transportation.gov's TMAS dataset returns them, after the server-side group by
        hourly, days = [], []
        for dow in range(1, 8):
            for h in range(24):
                for m in (1, 2):
                    v = 4 * (300 if 7 <= h <= 8 and 2 <= dow <= 6 else 100)   # 4 days of each weekday per month
                    hourly.append(dict(station_id='0B02AA', direction='1', fsystem_cd='1', rural_urban='U',
                                       month=str(m), day_of_week=str(dow), hours=f'{h:02d}:00', v=str(v)))
            for m in (1, 2):
                days.append(dict(station_id='0B02AA', direction='1', month=str(m), day_of_week=str(dow), nd='4'))
        old = tmas._soql
        def soql(ds, select, where, group):   # the station list, then one query per station
            if 'station_id=' not in where:
                return [dict(station_id='0B02AA', n='2')]
            return hourly if 'sum(' in select else days
        tmas._soql = soql
        try:
            acc = tmas.download_state_volumes('WA', 2023, None)
        finally:
            tmas._soql = old
        a = acc[('WA', 'B02AA', 1, 0)]
        self.assertEqual((a.cls, a.urban), (1, True))
        self.assertEqual(a.days['saturday'], 2 * 4)  # 4 per month
        p = tmas.station_profiles(acc)[('WA', 'B02AA', 1)]
        self.assertAlmostEqual(sum(p['profile']['saturday']), 2400 / (5 / 7 * 2800 + 2 / 7 * 2400), places=3)
        self.assertGreater(p['profile']['weekday'][7], 2.5 * p['profile']['weekday'][3])

    def test_quality(self):
        self.assertEqual(quality.score('detector', 'own', 2025, 2026), (100, 'A'))
        self.assertEqual(quality.score('aadt', 'state', 2024, 2026)[1], 'B')
        self.assertEqual(quality.score('default', 'default', None, 2026), (13, 'E'))

    def test_feed_dirs(self):
        self.assertEqual(feeds.parse_dir('SB'), 180)
        self.assertEqual(feeds.parse_dir('w'), 270)
        self.assertEqual(feeds.parse_dir('45'), 45.0)


class PemsTest(unittest.TestCase):
    def test_pems_to_csv(self):
        d = tempfile.mkdtemp()
        try:
            meta = os.path.join(d, 'meta.txt')
            with open(meta, 'w') as f:
                f.write('ID\tFwy\tDir\tDistrict\tCounty\tCity\tState_PM\tAbs_PM\tLatitude\tLongitude\tLength\tType\tLanes\tName\n')
                f.write('400001\t101\tS\t4\t85\t\t1\t2\t37.36\t-121.9\t0.5\tML\t4\tFirst St\n')
                f.write('400002\t101\tS\t4\t85\t\t1\t2\t37.36\t-121.9\t0.5\tOR\t1\tramp\n')
            hour = os.path.join(d, 'hour.txt')
            import datetime
            with open(hour, 'w') as f:
                for k in range(14 * 24):
                    t = datetime.datetime(2025, 6, 2) + datetime.timedelta(hours=k)
                    for sid in ('400001', '400002'):
                        f.write(f'{t:%m/%d/%Y %H:%M:%S},{sid},4,101,S,ML,0.5,120,100,{1000 + t.hour},0.05,65\n')
            out = os.path.join(d, 'pems.csv')
            self.assertEqual(feeds.pems_to_csv([hour], meta, out), 1, 'mainline only')
            dets = feeds.read_detectors(out)
            self.assertEqual(list(dets), ['400001'])
            self.assertEqual(dets['400001']['bearing'], 180)
            self.assertAlmostEqual(dets['400001']['aadt_dir'], sum(1000 + h for h in range(24)), delta=1)
        finally:
            shutil.rmtree(d)


class BuildUsTest(unittest.TestCase):
    def test_build(self):
        tmp = tempfile.mkdtemp()
        try:
            osm_path = os.path.join(tmp, 'osm.json')
            with open(osm_path, 'w') as f:
                json.dump(osm_fixture(), f)
            hp = os.path.join(tmp, 'hpms.geojson')
            with open(hp, 'w') as f:
                json.dump(hpms_fixture(), f)
            vol = os.path.join(tmp, 'mar_2024_ccs_data.zip')
            with zipfile.ZipFile(vol, 'w') as z:
                z.writestr('WA_MAR_2024 (TMAS).VOL', '\n'.join(tmas_lines()) + '\n')
            sta = os.path.join(tmp, 'stations.txt')
            with open(sta, 'w') as f:
                f.write('RECORD_TYPE|STATE_CODE|STATION_ID|TRAVEL_DIR|LATITUDE|LONGITUDE\n')
                f.write(f'S|53|000123|1|{LAT0 + (LAT1 - LAT0) * 0.3:.6f}|{LON:.6f}\n')
            det = os.path.join(tmp, 'det.csv')
            with open(det, 'w') as f:
                f.write('id,lat,lon,dir,daytype,hour,veh_per_h,source,date\n')
                for dt in ('weekday', 'saturday', 'sunday'):
                    for h in range(24):
                        f.write(f'd1,{LAT0 + (LAT1 - LAT0) * 0.25:.6f},{LON - DLON:.6f},S,{dt},{h},'
                                f'{3000 if 6 <= h <= 9 else 1500},WSDOT loop d1,2025\n')
            out = os.path.join(ROOT, 'tests', 'golden', 'us')
            if os.path.isdir(out):
                shutil.rmtree(out)
            index = build_us.main(['--state', 'WA', '--osm-file', osm_path, '--hpms', hp, '--tmas', vol,
                                   '--tmas-stations', sta, '--detectors', det, '--out', out, '--year', '2026',
                                   '--cache', os.path.join(tmp, 'cache'), '--no-flow-model'])
        finally:
            shutil.rmtree(tmp)
        wa = index['states']['WA']
        self.assertEqual(wa['chains'], 3, 'I 5 NB, I 5 SB, I 90 EB (express lanes left out)')
        with open(os.path.join(out, 'WA', 'index.json')) as f:
            st = json.load(f)
        by = {(c['ref'], c['direction']): c for c in st['chains']}
        self.assertIn(('I 5', 'northbound'), by)
        self.assertIn(('I 5', 'southbound'), by)
        self.assertIn(('I 90', 'eastbound'), by)
        with open(os.path.join(out, 'WA', by[('I 5', 'northbound')]['file'])) as f:
            nb = json.load(f)
        self.assertAlmostEqual(nb['length_m'], 20000, delta=200)
        kinds = [(r['kind'], r.get('motorway', False)) for r in nb['ramps']]
        self.assertEqual(kinds, [('on', False), ('off', False), ('on', True)])
        infos, runs = nb['data']['infos'], nb['data']['runs']
        res_at = lambda s: next(infos[k] for s0, s1, k in runs if s0 <= s <= s1)  # noqa: E731
        self.assertEqual(res_at(1000)['res'], 'aadt')
        self.assertEqual(res_at(1000)['dirAadt'], 60000)
        self.assertEqual(res_at(1000)['year'], 2023)
        self.assertEqual(res_at(1000)['grade'], 'B')                      # 35 + 20 (WA TMAS group) + 25
        self.assertEqual(res_at(1000)['truckPct'], 10.0)
        self.assertEqual(res_at(6000)['res'], 'detector', 'TMAS station at km 6 on its HPMS section')
        self.assertEqual(res_at(6000)['grade'], 'A')
        self.assertEqual(res_at(12000)['dirAadt'], 45000)
        self.assertEqual(res_at(12000)['grade'], 'C')                     # 2019: 35 + 20 + 8 = 63
        self.assertEqual(res_at(18500)['res'], 'transfer', 'past the last HPMS section')
        self.assertAlmostEqual(runs[-1][1], nb['length_m'], delta=1)
        with open(os.path.join(out, 'WA', by[('I 5', 'southbound')]['file'])) as f:
            sb = json.load(f)
        sres = [sb['data']['infos'][k]['res'] for _, _, k in sb['data']['runs']]
        self.assertIn('detector', sres, 'the southbound detector')
        with open(os.path.join(out, 'profiles.json')) as f:
            prof = json.load(f)
        g = prof['groups']['WA|1|U']['profile']
        self.assertGreater(g['weekday'][7], g['saturday'][7])
        self.assertAlmostEqual(sum(5 / 7 * g['weekday'][h] + g['saturday'][h] / 7 + g['sunday'][h] / 7 for h in range(24)), 1, 2)

    def test_chain_merge_and_split(self):
        nodes, ways = osm.index(osm_fixture())
        chains = osm.build_chains(nodes, ways)
        refs = sorted((c['ref'], c['direction']) for c in chains)
        self.assertEqual(refs, [('I 5', 'northbound'), ('I 5', 'southbound'), ('I 90', 'eastbound')])
        nb = next(c for c in chains if c['direction'] == 'northbound')
        self.assertEqual(nb['lanes'][0], 4)
        self.assertEqual(nb['lanes'][-1], 3)
        self.assertLess(len(nb['points']), 10, 'a straight road simplifies to a few points')


if __name__ == '__main__':
    unittest.main()
