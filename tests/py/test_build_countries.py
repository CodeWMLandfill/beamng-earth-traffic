"""Offline tests of the country builders (tools/build_gb.py, build_au.py, build_de.py) on synthetic data: the source
readers (DfT AADF, WebTRIS 15-minute rows, TfNSW hourly and yearly files, BASt hourly and station files), count
points placed on the right carriageway, pseudo sections carrying AADT and truck / semi shares, and a whole region
build through build_region.

    python -m unittest discover tests/py
"""
import csv
import io
import json
import os
import shutil
import sys
import tempfile
import types
import unittest
import zipfile
from datetime import date, timedelta

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
sys.path.insert(0, os.path.join(ROOT, 'tools'))
import build_gb  # noqa: E402
from usdata import bast, conflate, digitraffic, dft, nsw, nzta, osm, webtris  # noqa: E402

LAT0, LAT1, LON = 52.00, 52.18, -1.30   # 20 km of a north-south motorway
DLON = 0.0004                            # ~27 m between the carriageways


def chains_fixture(ref='M1'):
    nodes, ways = {}, []
    n = 80
    for i in range(n + 1):
        nodes[i + 1] = (LAT0 + (LAT1 - LAT0) * i / n, LON)                 # northbound
        nodes[1000 + i] = (LAT1 - (LAT1 - LAT0) * i / n, LON - DLON)       # southbound
    ways.append(dict(id=1, nodes=list(range(1, n + 2)), tags=dict(highway='motorway', ref=ref, oneway='yes', lanes='3')))
    ways.append(dict(id=2, nodes=list(range(1000, 1000 + n + 1)),
                     tags=dict(highway='motorway', ref=ref, oneway='yes', lanes='3')))
    return osm.build_chains(nodes, ways)


def point(**kw):
    p = dict(id='1', road='M1', dir='N', bearing=0, lat=LAT0 + 0.05, lon=LON, link_km=6.0, year=2025, counted=True,
             aadf=40000, truck_pct=12.0, semi_pct=8.0, both=False)
    p.update(kw)
    return p


class TestCountries(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.mkdtemp()

    def tearDown(self):
        shutil.rmtree(self.tmp)

    def test_dft_points(self):
        cols = ['count_point_id', 'year', 'region_name', 'road_name', 'road_category', 'latitude', 'longitude',
                'link_length_km', 'estimation_method', 'estimation_method_detailed', 'direction_of_travel',
                'cars_and_taxis', 'buses_and_coaches', 'LGVs'] + list(dft.RIGID) + list(dft.ARTIC) + \
            ['all_HGVs', 'all_motor_vehicles']
        rows = [['7', '2024', 'X', 'M1', 'TM', '52.05', '-1.3', '5.0', 'Counted', '', 'N', '30000', '200', '5000',
                 '500', '300', '200', '400', '2000', '1600', '5000', '40200'],
                ['7', '2025', 'X', 'M1', 'TM', '52.05', '-1.3', '5.0', 'Counted', '', 'N', '30000', '200', '5000',
                 '500', '300', '200', '400', '2000', '1600', '5000', '40200'],
                ['8', '2025', 'X', 'B123', 'MB', '52.05', '-1.3', '1.0', 'Counted', '', 'C', '1', '1', '1',
                 '0', '0', '0', '0', '0', '0', '0', '3']]
        path = os.path.join(self.tmp, 'aadf.csv')
        with open(path, 'w', newline='') as f:
            w = csv.writer(f)
            w.writerow(cols)
            w.writerows(rows)
        pts = dft.read_points(path)
        self.assertEqual(len(pts), 1)
        p = pts[0]
        self.assertEqual((p['road'], p['year'], p['bearing'], p['aadf']), ('M1', 2025, 0, 40200))
        self.assertAlmostEqual(p['semi_pct'], round(100 * 4000 / 40200, 1))
        self.assertAlmostEqual(p['truck_pct'], round(100 * 5000 / 40200, 1))

    def test_webtris_summary(self):
        rows = []
        d0 = date(2025, 9, 8)   # a Monday
        for k in range(14):
            day = d0 + timedelta(days=k)
            for q in range(96):
                h = q // 4
                tot = 100 if 7 <= h < 19 else 20
                rows.append({'Report Date': f'{day}T00:00:00', 'Time Period Ending': f'{h:02d}:{q % 4 * 15 + 14:02d}:00',
                             'Total Volume': str(tot), '0 - 520 cm': str(tot * 0.8), '521 - 660 cm': str(tot * 0.05),
                             '661 - 1160 cm': str(tot * 0.05), '1160+ cm': str(tot * 0.1)})
        s = webtris.summarise(rows)
        self.assertEqual(s['days'], dict(weekday=10, saturday=2, sunday=2))
        self.assertEqual(s['aadt_dir'], (12 * 400 + 12 * 80))
        self.assertAlmostEqual(sum(s['profile']['weekday']), 1.0, places=3)
        self.assertAlmostEqual(s['bands']['artic'], 0.1, places=3)
        site = webtris.parse_site({'Id': '5', 'Name': 'M4/2295A2', 'Status': 'Active', 'Latitude': 51.5,
                                   'Longitude': -0.5, 'Description': 'MIDAS site at M4/2295A2; Westbound'})
        self.assertEqual((site['road'], site['bearing']), ('M4', 270))
        a1m = webtris.parse_site({'Id': '6', 'Name': 'A1M/2259B', 'Status': 'Active', 'Latitude': 52.5,
                                  'Longitude': -0.3, 'Description': 'MIDAS site; Southbound'})
        self.assertEqual((a1m['road'], a1m['bearing']), ('A1(M)', 180))
        self.assertEqual(dft.norm_ref('A1(M)'), 'A1(M)')
        dets = webtris.to_detectors([site], {'5': s})
        self.assertEqual((dets[0]['semi_pct'], dets[0]['truck_pct']), (10.0, 15.0))

    def test_place_on_right_carriageway(self):
        chains = chains_fixture()
        nb = next(i for i, c in enumerate(chains) if c['direction'] == 'northbound')
        sb = 1 - nb
        pts = [point(id='1', dir='N', bearing=0, lon=LON - DLON / 2, link_km=20),
               point(id='1', dir='S', bearing=180, lon=LON - DLON / 2, aadf=30000),
               point(id='2', dir='C', bearing=None, both=True, lat=LAT0 + 0.15, aadf=50000, link_km=20),
               point(id='3', road='M6', lat=LAT0 + 0.1)]
        placed = build_gb.place_points(chains, pts)
        self.assertEqual(sorted(p['id'] + p['dir'] for _, p in placed[nb]), ['1N', '2C'])
        self.assertEqual(sorted(p['id'] + p['dir'] for _, p in placed[sb]), ['1S', '2C'])
        secs = build_gb.sections_for(chains[nb], placed[nb], 1)
        self.assertEqual([s['aadt'] for s in secs], [40000, 25000])   # C point: half each way
        self.assertTrue(all(s['directed'] for s in secs))
        self.assertEqual(secs[0]['semi_pct'], 8.0)
        # the two sections meet half way between the points
        self.assertAlmostEqual(secs[0]['parts'][0][-1][0], secs[1]['parts'][0][0][0], places=4)

    def test_directed_section_ignores_other_carriageway(self):
        chains = chains_fixture()
        nb = next(c for c in chains if c['direction'] == 'northbound')
        sb = next(c for c in chains if c['direction'] == 'southbound')
        placed = build_gb.place_points([sb], [point(dir='S', bearing=180, lon=LON - DLON)])
        sidx = conflate.SectionIndex(build_gb.sections_for(sb, placed[0], 1))
        k, _ = sidx.match(LAT0 + 0.05, LON, 0)        # on the northbound line, heading north
        self.assertIsNone(k)
        k, _ = sidx.match(LAT0 + 0.05, LON - DLON, 180)
        self.assertEqual(k, 0)
        self.assertTrue(nb)

    def test_build_region(self):
        chains = chains_fixture()
        pts = [point(), point(dir='S', bearing=180, lon=LON - DLON, aadf=30000, semi_pct=None, truck_pct=None)]
        prof = {dt: [1 / 24] * 24 for dt in ('weekday', 'saturday', 'sunday')}
        dets = [dict(lat=LAT0 + 0.12, lon=LON, bearing=0, aadt_dir=45000, profile=prof, src='site 9', date='2025',
                     year=2025, truck_pct=14.0, semi_pct=9.0, road='M1')]
        groups = {'GB|1|U': dict(profile=prof, label='test profile')}
        a = types.SimpleNamespace(out=self.tmp, year=2026)
        idx = build_gb.build_region(a, 'GB', dict(country='GB', name='Great Britain'), chains, pts, dets, groups,
                                    ['test'])
        e = idx['states']['GB']
        self.assertEqual((e['chains'], e['country'], e['detectors']), (2, 'GB', 1))
        with open(os.path.join(self.tmp, 'GB', 'index.json')) as f:
            cidx = json.load(f)
        infos = {}
        for c in cidx['chains']:
            with open(os.path.join(self.tmp, 'GB', c['file'])) as f:
                ch = json.load(f)
            infos[ch['direction']] = ch['data']['infos']
            self.assertEqual(ch['attribution'], ['test'])
        res = {i['res'] for i in infos['northbound']}
        self.assertIn('detector', res)
        self.assertIn('aadt', res)
        aadt_n = next(i for i in infos['northbound'] if i['res'] == 'aadt')
        self.assertEqual((aadt_n['dirAadt'], aadt_n['semiPct'], aadt_n['grade']), (40000, 8.0, 'B'))
        det = next(i for i in infos['northbound'] if i['res'] == 'detector')
        self.assertEqual((det['semiPct'], det['grade']), (9.0, 'A'))
        self.assertTrue(all(i['dirAadt'] in (30000,) or i['res'] == 'default' for i in infos['southbound']
                            if i['res'] != 'transfer'))

    def test_nsw_readers(self):
        st_path = os.path.join(self.tmp, 'stations.csv')
        with open(st_path, 'w', newline='') as f:
            w = csv.writer(f)
            w.writerow(['station_key', 'station_id', 'full_name', 'common_road_name', 'road_functional_hierarchy',
                        'vehicle_classifier', 'wgs84_latitude', 'wgs84_longitude', 'publish'])
            w.writerow(['55', 'S1', 'Hume Mwy, North of X', 'Hume Motorway', 'Motorway', '1', '-34.0', '150.8', 'true'])
            w.writerow(['56', 'S2', 'Local St', 'Local St', 'Local Road', '0', '-34.0', '150.9', 'true'])
        stations = nsw.read_stations(st_path)
        self.assertEqual(list(stations), ['55'])
        hdr = ['station_key', 'cardinal_direction_seq', 'classification_seq', 'date', 'year', 'day_of_week',
               'public_holiday'] + [f'hour_{h:02d}' for h in range(24)]
        buf = io.StringIO()
        w = csv.writer(buf)
        w.writerow(hdr)
        d0 = date(2025, 3, 3)
        for k in range(70):
            day = d0 + timedelta(days=k)
            for cls, v in ((2, 90), (3, 10)):
                w.writerow(['55', '1', str(cls), str(day), '2025', str(day.isoweekday()), 'false'] + [str(v)] * 24)
        zp = os.path.join(self.tmp, 'hourly.zip')
        with zipfile.ZipFile(zp, 'w') as z:
            z.writestr('hourly0.csv', buf.getvalue())
        hourly = nsw.read_hourly(zp, stations, {2025})
        h = hourly[('55', 1)]
        self.assertEqual((h['aadt_dir'], h['heavy_pct']), (2400, 10.0))
        yp = os.path.join(self.tmp, 'yearly.csv')
        with open(yp, 'w', newline='') as f:
            w = csv.writer(f)
            w.writerow(['station_key', 'cardinal_direction_seq', 'classification_seq', 'year', 'period',
                        'traffic_count'])
            for cls, n in ((1, 5000), (2, 4000), (3, 1000)):
                w.writerow(['55', '5', cls, '2023', 'ALL DAYS', n])
            w.writerow(['55', '5', '1', '2019', 'ALL DAYS', 9999])
        yearly = nsw.read_yearly(yp, stations, 2020)
        self.assertEqual(yearly[('55', 5)], dict(aadt_dir=5000, heavy_pct=20.0, year=2023))
        pts, dets = nsw.points(stations, hourly, yearly)
        self.assertEqual(sorted((p['dir'], p['aadf']) for p in pts), [('1', 2400), ('5', 5000)])
        self.assertEqual(len(dets), 1)
        self.assertIn('AU-NSW|1|U', nsw.group_profiles(stations, hourly, 'AU-NSW'))

    def test_bast_readers(self):
        st_path = os.path.join(self.tmp, 'Jawe.csv')
        head = ['TK_Nr', 'DZ_Nr', 'DZ_Name', 'Str_Kl', 'Str_Nr', 'Erf_Art', 'Hi_Ri1', 'Hi_Ri2', 'Koor_WGS84_N',
                'Koor_WGS84_E']
        with open(st_path, 'w', encoding='latin-1') as f:
            f.write(';'.join(head) + '\n')
            f.write(';'.join(['1', '8001', 'AK Süd', 'A', '5', '8+1', 'N', 'S', '49,5', '8,5']) + '\n')
            f.write(';'.join(['1', '9001', 'Ort', 'B', '3', '2', 'O', 'W', '49,6', '8,6']) + '\n')
        stations = bast.read_stations(st_path)
        self.assertEqual(stations['8001']['road'], 'A5')
        self.assertEqual((stations['8001']['bearing1'], stations['8001']['bearing2'], stations['8001']['lat']),
                         (0, 180, 49.5))
        self.assertNotIn('9001', stations)
        cols = ['TKNR', 'Zst', 'Land', 'Strklas', 'Strnum', 'Datum', 'Wotag', 'Fahrtzw', 'Stunde', 'KFZ_R1', 'K_KFZ_R1',
                'KFZ_R2', 'K_KFZ_R2', 'Lkw_R1', 'K_Lkw_R1', 'Lkw_R2', 'K_Lkw_R2', 'Sat_R1', 'K_Sat_R1', 'Sat_R2',
                'K_Sat_R2']
        lines = [';'.join(cols)]
        d0 = date(2024, 1, 1)   # a Monday (holiday: Fahrtzw s)
        for k in range(60):
            day = d0 + timedelta(days=k)
            fz = 's' if k == 0 or day.isoweekday() == 7 else 'w'
            for hr in range(1, 25):
                r2 = '  -1;x' if hr == 5 and k == 3 else '  50;-'   # one hour missing in direction 2 on day 3
                lines.append(f"1;8001;08;A;   5;{day:%y%m%d}; {day.isoweekday()};{fz};{hr:02d};  100;-;{r2};   20;-;"
                             f"   10;-;   12;-;    6;-")
        zp = os.path.join(self.tmp, 'A_S.zip')
        with zipfile.ZipFile(zp, 'w') as z:
            z.writestr('2024_A_S.txt', '\n'.join(lines) + '\n')
        hourly = bast.read_hourly([zp], stations)
        h1, h2 = hourly[('8001', 1)], hourly[('8001', 2)]
        self.assertEqual((h1['aadt_dir'], h1['truck_pct'], h1['semi_pct'], h1['year']), (2400, 20.0, 12.0, 2024))
        self.assertEqual(h1['days']['weekday'], 43)     # 44 weekdays less New Year's Day
        self.assertEqual(h2['days']['weekday'], 42)     # and less the day with a missing hour
        pts, dets = bast.points(stations, hourly)
        self.assertEqual(sorted(p['bearing'] for p in pts), [0, 180])
        self.assertIn('DEU|1|U', bast.group_profiles(stations, hourly))


class NztaTest(unittest.TestCase):
    def test_points(self):
        def ft(ref, lane, **a):
            return dict(attributes=dict(siteref=ref, sh='001', lane=lane, description='x, y', **a),
                        geometry=dict(x=174.7, y=-36.8))
        pts = nzta.points([ft('A', 'Both', aadt1yearago=40000, percentheavy=6.5),
                           ft('B', 'Inc', aadt1yearago=None, aadt2yearsago=12000),
                           ft('C', 'Ramp', aadt1yearago=5000), ft('D', 'Dec')], 2025)
        by = {p['id']: p for p in pts}
        self.assertEqual(sorted(by), ['A', 'B'])
        self.assertEqual((by['A']['road'], by['A']['aadf'], by['A']['truck_pct'], by['A']['both'], by['A']['year']),
                         ('SH1', 40000.0, 6.5, True, 2025))
        self.assertEqual((by['B']['both'], by['B']['nearest_only'], by['B']['year']), (False, True, 2024))
        self.assertNotIn(',', by['A']['src'])


class DigitrafficTest(unittest.TestCase):
    def test_parse_and_summarise(self):
        def line(hr, d, cl, faulty=0):
            return f'101;25;280;{hr};0;0;0;4.0;1;{d};{cl};80;{faulty};0;0;0'
        rows = [line(h, 1, 1) for h in range(24) for _ in range(10)] + [line(8, 1, 4), line(8, 1, 2), line(9, 2, 5), line(9, 2, 1, 1)]
        day = digitraffic.parse_raw('\n'.join(rows))
        self.assertEqual((day[1]['n'], day[1]['truck'], day[1]['semi'], day[1]['h'][8]), (242, 2, 1, 12))
        self.assertEqual((day[2]['n'], day[2]['semi']), (1, 1))            # the faulty row is left out
        self.assertEqual(digitraffic.parse_raw('\n'.join(r for r in rows if not r.startswith(('101;25;280;0;', '101;25;280;1;')))), {})   # no vehicle in the first two hours
        days = digitraffic.sample_days(2025)
        self.assertTrue(all(d.year == 2025 for d in days))
        self.assertGreaterEqual(sum(d.isoweekday() <= 5 for d in days), 20)
        lst = [(d, day[1]) for d in days]
        out = digitraffic.summarise({(101, 1): lst})[(101, 1)]
        self.assertEqual((out['aadt_dir'], out['truck_pct'], out['semi_pct'], out['year']), (242, 0.8, 0.4, 2025))
        self.assertAlmostEqual(sum(out['profile']['weekday']), 1.0, places=3)
        self.assertEqual(digitraffic.summarise({(101, 1): lst[:5]}), {})    # too few days


if __name__ == '__main__':
    unittest.main()
