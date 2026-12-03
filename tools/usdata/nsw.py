"""Transport for NSW permanent traffic counts (New South Wales, Australia): hourly counts per day at ~600 permanent
stations since 2006, split into light and heavy vehicles at classifier stations.

Source: "NSW Roads Traffic Volume Counts API" on opendata.transport.nsw.gov.au, licence Creative Commons Attribution
4.0 ("Contains data from Transport for NSW"). Files used (no key needed):
  road_traffic_counts_station_reference.csv   stations: position, road, hierarchy, permanent / classifier flags
  road_traffic_counts_hourly_permanent.zip     one row per station, direction, class and day: hour_00 .. hour_23
  road_traffic_counts_yearly_summary.csv       yearly averages per station, direction, class and period (also the
                                               sample stations counted for a week or two each year)
Class codes: 0 unclassified, 1 all vehicles, 2 light, 3 heavy (Austroads class 3 and up: rigid and articulated trucks
and buses together, so the semi share is not known on its own). Direction codes: 1 N, 3 E, 5 S, 7 W, 9/10 both.
Transport for NSW warns that some sensors have had availability and quality problems: stations with too few full days
are left out.
"""
import csv
import io
import os
import zipfile
from datetime import date

from .common import http_get
from .tmas import DAYTYPES, WEIGHTS

BASE = 'https://opendata.transport.nsw.gov.au/data/dataset/ef2b0bd2-db1e-48f3-9ea1-2bb9e6bc6504/resource/'
FILES = {
    'yearly': BASE + 'cba9a012-c305-414e-b848-f0e3aad18d97/download/road_traffic_counts_yearly_summary.csv',
    'stations': BASE + 'c65ad7b4-0257-4cc6-953e-5299ac8d27ba/download/road_traffic_counts_station_reference.csv',
    'hourly': BASE + 'bca06c7e-30be-4a90-bc8b-c67428c0823a/download/road_traffic_counts_hourly_permanent.zip',
}
DIR_BEARING = {1: 0, 3: 90, 5: 180, 7: 270}
BOTH = (9, 10)
HIERARCHY = ('Motorway', 'Primary Road', 'Arterial Road')


def download(cache_dir):
    out = {}
    for k, url in FILES.items():
        path = os.path.join(cache_dir, os.path.basename(url))
        if not os.path.exists(path):
            print(f'  NSW: downloading {os.path.basename(url)}...')
            body = http_get(url, timeout=1800)
            os.makedirs(cache_dir, exist_ok=True)
            with open(path, 'wb') as f:
                f.write(body)
        out[k] = path
    return out


def read_stations(path, hierarchy=HIERARCHY):
    out = {}
    with open(path, encoding='utf-8-sig') as f:
        for r in csv.DictReader(f):
            if r.get('road_functional_hierarchy') not in hierarchy or r.get('publish') == 'false':
                continue
            try:
                lat, lon = float(r['wgs84_latitude']), float(r['wgs84_longitude'])
            except (KeyError, ValueError):
                continue
            out[r['station_key']] = dict(key=r['station_key'], id=r['station_id'], lat=lat, lon=lon,
                                         name=r.get('full_name') or r.get('name') or '',
                                         road=r.get('common_road_name') or r.get('road_name') or '',
                                         hier=r['road_functional_hierarchy'],
                                         classifier=r.get('vehicle_classifier') == '1')
    return out


def _rows(path):
    with zipfile.ZipFile(path) as z:
        for name in sorted(z.namelist()):
            if name.endswith('.csv'):
                with z.open(name) as f:
                    yield from csv.DictReader(io.TextIOWrapper(f, encoding='utf-8-sig'))


def read_hourly(path, stations, years, min_days=60):
    """Average hourly volumes per station, direction and class over the given years (public holidays left out) ->
    {(station_key, dir_seq): dict(profile, aadt_dir, heavy_pct, years, days)}."""
    acc = {}
    for r in _rows(path):
        sk = r['station_key']
        if sk not in stations:
            continue
        try:
            yr = int(r['year'])
        except ValueError:
            continue
        if yr not in years or r.get('public_holiday') == 'true':
            continue
        try:
            hrs = [float(r[f'hour_{h:02d}']) for h in range(24)]
            dow = int(r['day_of_week'])        # 1 Monday .. 7 Sunday
            d = int(r['cardinal_direction_seq'])
            cls = int(r['classification_seq'])
        except (KeyError, ValueError):
            continue
        if sum(hrs) <= 0:
            continue
        dt = 'sunday' if dow == 7 else 'saturday' if dow == 6 else 'weekday'
        a = acc.setdefault((sk, d), {})
        c = a.setdefault(cls, dict(sums={k: [0.0] * 24 for k in DAYTYPES}, days={k: 0 for k in DAYTYPES}, yrs=set()))
        for h in range(24):
            c['sums'][dt][h] += hrs[h]
        c['days'][dt] += 1
        c['yrs'].add(yr)
    out = {}
    for key, by_cls in acc.items():
        tot = by_cls.get(1) or by_cls.get(0)
        if not tot:
            light, heavy = by_cls.get(2), by_cls.get(3)
            if not (light and heavy):
                continue
            tot = dict(sums={dt: [light['sums'][dt][h] + heavy['sums'][dt][h] for h in range(24)] for dt in DAYTYPES},
                       days=heavy['days'], yrs=heavy['yrs'])
        nd = tot['days']
        if sum(nd.values()) < min_days or nd['weekday'] < 20 or nd['saturday'] < 4 or nd['sunday'] < 4:
            continue
        vol = {dt: [v / nd[dt] for v in tot['sums'][dt]] for dt in DAYTYPES}
        aadt = sum(WEIGHTS[dt] * sum(vol[dt]) for dt in DAYTYPES)
        if aadt < 100:
            continue
        heavy_pct = None
        if 2 in by_cls and 3 in by_cls:
            lt = sum(sum(by_cls[2]['sums'][dt]) for dt in DAYTYPES)
            hv = sum(sum(by_cls[3]['sums'][dt]) for dt in DAYTYPES)
            if lt + hv > 0:
                heavy_pct = round(100 * hv / (lt + hv), 1)
        out[key] = dict(profile={dt: [round(v / aadt, 5) for v in vol[dt]] for dt in DAYTYPES}, aadt_dir=round(aadt),
                        heavy_pct=heavy_pct, years=sorted(tot['yrs']), days=nd)
    print(f'  NSW: {len(out)} station-directions with hourly counts in {min(years)}..{max(years)}')
    return out


def read_yearly(path, stations, min_year):
    """Newest 'ALL DAYS' average per station and direction since min_year -> {(station_key, dir_seq): dict(aadt_dir,
    heavy_pct, year)}."""
    best = {}
    with open(path, encoding='utf-8-sig') as f:
        for r in csv.DictReader(f):
            if r['station_key'] not in stations or r.get('period') != 'ALL DAYS':
                continue
            try:
                yr, d, cls, n = int(r['year']), int(r['cardinal_direction_seq']), int(r['classification_seq']), \
                    float(r['traffic_count'])
            except (KeyError, ValueError):
                continue
            if yr < min_year or n <= 0:
                continue
            b = best.setdefault((r['station_key'], d), {})
            b.setdefault(yr, {})[cls] = n
    out = {}
    for key, by_year in best.items():
        for yr in sorted(by_year, reverse=True):
            c = by_year[yr]
            tot = c.get(1) or c.get(0) or ((c[2] + c[3]) if 2 in c and 3 in c else None)
            if not tot:
                continue
            hv = round(100 * c[3] / (c[2] + c[3]), 1) if 2 in c and 3 in c and c[2] + c[3] > 0 else None
            out[key] = dict(aadt_dir=round(tot), heavy_pct=hv, year=yr)
            break
    print(f'  NSW: {len(out)} station-directions with a yearly average since {min_year}')
    return out


def points(stations, hourly, yearly=None):
    """Station directions as count points (build_gb.place_points) and detectors (conflate), one list each."""
    pts, dets = [], []
    for (sk, d), h in hourly.items():
        s = stations[sk]
        both = d in BOTH
        yr = h['years'][-1]
        src = f"TfNSW station {s['id']} ({s['name']})".replace(',', '')
        p = dict(id=s['id'], road=s['road'], dir=str(d), bearing=DIR_BEARING.get(d), lat=s['lat'], lon=s['lon'],
                 link_km=10.0, year=yr, counted=True, aadf=h['aadt_dir'], truck_pct=h['heavy_pct'], semi_pct=None,
                 both=both, src=src)
        pts.append(p)
        if not both:
            dets.append(dict(lat=s['lat'], lon=s['lon'], bearing=DIR_BEARING.get(d), aadt_dir=h['aadt_dir'],
                             profile=h['profile'], src=src, date=f"{h['years'][0]}..{yr}", year=yr,
                             truck_pct=h['heavy_pct'], semi_pct=None, road=s['road']))
    for (sk, d), y in (yearly or {}).items():
        if (sk, d) in hourly:
            continue
        s = stations[sk]
        pts.append(dict(id=s['id'], road=s['road'], dir=str(d), bearing=DIR_BEARING.get(d), lat=s['lat'], lon=s['lon'],
                        link_km=10.0, year=y['year'], counted=True, aadf=y['aadt_dir'], truck_pct=y['heavy_pct'],
                        semi_pct=None, both=d in BOTH, src=f"TfNSW station {s['id']} ({s['name']})".replace(',', '')))
    return pts, dets


def group_profiles(stations, hourly, region):
    """Average profiles per class (1 motorway, 2 other highway) as groups 'AU-NSW|1|U' (urban and rural alike)."""
    acc = {}
    for (sk, d), h in hourly.items():
        if d in BOTH:
            continue
        cls = 1 if stations[sk]['hier'] == 'Motorway' else 2
        acc.setdefault(cls, []).append(h)
    out = {}
    for cls, hs in acc.items():
        prof = {dt: [round(sum(x['profile'][dt][i] for x in hs) / len(hs), 5) for i in range(24)] for dt in DAYTYPES}
        yrs = sorted(set(y for x in hs for y in x['years']))
        for ur in ('U', 'R'):
            out[f'{region}|{cls}|{ur}'] = dict(profile=prof, stations=len(hs), years=yrs,
                                                label=f"TfNSW {yrs[-1]} {region} {'motorway' if cls == 1 else 'highway'} "
                                                      f"({len(hs)} stations)")
    return out


def default_years(today=None):
    y = (today or date.today()).year
    return {y - 2, y - 1}
