"""Fintraffic Digitraffic TMS (LAM) stations (Finland): ~500 automatic counting stations on the main roads, with every
vehicle recorded per lane and direction (length, speed, class). Licence Creative Commons Attribution 4.0
("Source: Fintraffic / digitraffic.fi, licence CC 4.0 BY").

  stations:  https://tie.digitraffic.fi/api/tms/v1/stations             (GeoJSON; needs Accept-Encoding: gzip)
  station:   https://tie.digitraffic.fi/api/tms/v1/stations/<id>        (road number, bearing of direction 1)
  raw day:   https://tie.digitraffic.fi/api/tms/v1/history/raw/lamraw_<id>_<yy>_<day of year>.csv

Raw rows: station; year; day; hour; minute; second; 1/100 s; length m; lane; direction (1, 2); class; speed; faulty;
total time; interval; queue start. Classes: 1 car or van, 2 truck (no trailer), 3 bus, 4 truck with semi-trailer,
5 truck with full trailer, 6 car with trailer, 7 car with caravan. Trucks = 2, 4, 5; semis = 4 and 5 (combination
trucks: Finland runs many full-trailer road trains, which the in-game pool's semi stands in for, as with the US
"combination unit" class).

A whole year of raw files is ~1 GB per busy station, so the builder samples days spread over the year: two weekdays
(Tuesday to Thursday) a month, and a Saturday and a Sunday every two months. Volumes are the day-type weighted mean of
the sampled days, as for the other countries.
"""
import gzip
import json
import os
import urllib.request
from concurrent.futures import ThreadPoolExecutor
from datetime import date, timedelta

from .common import NetError, http_get
from .tmas import DAYTYPES, WEIGHTS

API = 'https://tie.digitraffic.fi/api/tms/v1'
RAW = API + '/history/raw/lamraw_{id}_{yy}_{doy}.csv'
HEADERS = {'Accept-Encoding': 'gzip', 'Digitraffic-User': 'hwTraffic-data-builder'}
TRUCK = (2, 4, 5)
SEMI = (4, 5)
# Finnish public holidays that fall on a weekday or Saturday and would skew a sample (fixed dates; Easter and
# Midsummer move, so the sampler avoids late March to April and the second half of June too)
HOLIDAYS = {(1, 1), (1, 6), (5, 1), (12, 6), (12, 24), (12, 25), (12, 26)}


def _json(url):
    req = urllib.request.Request(url, headers=HEADERS)
    try:
        with urllib.request.urlopen(req, timeout=120) as r:
            body = r.read()
            if r.headers.get('Content-Encoding') == 'gzip':
                body = gzip.decompress(body)
    except Exception as e:  # noqa: BLE001
        raise NetError(f'{url}: {e}')
    return json.loads(body.decode('utf-8'))


def list_stations(cache_dir, max_road=99, workers=6):
    """Gathering stations on roads up to max_road (main roads; dual carriageways are all on those) -> list of dicts:
    id, name, lat, lon, road ('1'), bearing1, bearing2."""
    path = os.path.join(cache_dir, 'tms_stations.json')
    if os.path.exists(path):
        with open(path) as f:
            return json.load(f)
    feats = _json(API + '/stations')['features']
    ids = [ft['id'] for ft in feats if ft['properties'].get('collectionStatus') == 'GATHERING']

    def one(i):
        try:
            return _json(f'{API}/stations/{i}')
        except NetError:
            return None
    with ThreadPoolExecutor(workers) as ex:
        details = list(ex.map(one, ids))
    out = []
    for d in details:
        if not d:
            continue
        p, (lon, lat) = d['properties'], d['geometry']['coordinates'][:2]
        road = (p.get('roadAddress') or {}).get('roadNumber')
        if not road or road > max_road or p.get('bearing') is None:
            continue
        out.append(dict(id=p['id'], name=p.get('name'), lat=lat, lon=lon, road=str(road),
                        bearing1=p['bearing'] % 360, bearing2=(p['bearing'] + 180) % 360,
                        towards1=p.get('direction1Municipality'), towards2=p.get('direction2Municipality')))
    os.makedirs(cache_dir, exist_ok=True)
    with open(path, 'w') as f:
        json.dump(out, f)
    print(f'  Digitraffic: {len(out)} gathering stations on roads 1-{max_road}')
    return out


def sample_days(year):
    """Two Tuesday-Thursday days a month and a Saturday and Sunday every other month, away from moving holidays."""
    out = []
    for m in range(1, 13):
        d = date(year, m, 8)
        picked = 0
        while picked < 2 and d.month == m:
            if d.isoweekday() in (2, 3, 4) and (m, d.day) not in HOLIDAYS and not _moving_holiday(d):
                out.append(d)
                picked += 1
                d += timedelta(days=7)
            else:
                d += timedelta(days=1)
        if m % 2 == 0:
            for wd in (6, 7):
                d = date(year, m, 10)
                while d.isoweekday() != wd or _moving_holiday(d):
                    d += timedelta(days=1)
                out.append(d)
    return out


def _moving_holiday(d):
    return (d.month == 3 and d.day >= 20) or d.month == 4 and d.day <= 25 or (d.month == 6 and d.day >= 15) or \
        (d.month, d.day) in HOLIDAYS


def parse_raw(text):
    """One raw day file -> {direction: dict(h=[24 counts], truck, semi, n)} or {} if the day is not whole (a station
    that stopped recording: no vehicle in the first or last two hours in either direction)."""
    acc = {}
    for line in text.splitlines():
        r = line.split(';')
        if len(r) < 13 or r[12].strip() == '1':
            continue
        try:
            hr, d, cl = int(r[3]), int(r[9]), int(r[10])
        except ValueError:
            continue
        if not 0 <= hr < 24 or d not in (1, 2):
            continue
        a = acc.setdefault(d, dict(h=[0] * 24, truck=0, semi=0, n=0))
        a['h'][hr] += 1
        a['n'] += 1
        if cl in TRUCK:
            a['truck'] += 1
        if cl in SEMI:
            a['semi'] += 1
    hours = [sum(a['h'][i] for a in acc.values()) for i in range(24)]
    if not acc or not (any(hours[:2]) and any(hours[22:])):
        return {}
    return acc


def fetch(stations, days, cache_dir, workers=8):
    """Raw days for every station -> {(station id, direction): per-day summaries}, cached per station and day as a small
    JSON summary (the raw files are not kept)."""
    cdir = os.path.join(cache_dir, 'tms_days')
    os.makedirs(cdir, exist_ok=True)
    jobs = [(s['id'], d) for s in stations for d in days]

    def one(job):
        sid, d = job
        path = os.path.join(cdir, f'{sid}_{d:%Y%m%d}.json')
        if os.path.exists(path):
            with open(path) as f:
                return sid, d, json.load(f)
        try:
            body = http_get(RAW.format(id=sid, yy=d.year % 100, doy=d.timetuple().tm_yday), tries=2, timeout=120,
                            backoff=(5,))
            res = {str(k): v for k, v in parse_raw(body.decode('latin-1')).items()}
        except NetError:
            res = {}
        with open(path, 'w') as f:
            json.dump(res, f)
        return sid, d, res
    out = {}
    with ThreadPoolExecutor(workers) as ex:
        for k, (sid, d, res) in enumerate(ex.map(one, jobs)):
            for dk, v in res.items():
                out.setdefault((sid, int(dk)), []).append((d, v))
            if (k + 1) % 1000 == 0:
                print(f'  Digitraffic: {k + 1}/{len(jobs)} station-days')
    return out


def summarise(days_by_dir, min_days=(10, 3, 3)):
    """{(station, direction): [(date, day summary)]} -> {(station, direction): dict(profile, aadt_dir, truck_pct,
    semi_pct, days, year)} for station-directions with at least min_days weekday / Saturday / Sunday samples."""
    out = {}
    for key, lst in days_by_dir.items():
        sums = {dt: [0.0] * 24 for dt in DAYTYPES}
        nd = {dt: 0 for dt in DAYTYPES}
        n = truck = semi = 0
        for d, v in lst:
            dt = 'sunday' if d.isoweekday() == 7 else 'saturday' if d.isoweekday() == 6 else 'weekday'
            for i in range(24):
                sums[dt][i] += v['h'][i]
            nd[dt] += 1
            n, truck, semi = n + v['n'], truck + v['truck'], semi + v['semi']
        if nd['weekday'] < min_days[0] or nd['saturday'] < min_days[1] or nd['sunday'] < min_days[2]:
            continue
        vol = {dt: [x / nd[dt] for x in sums[dt]] for dt in DAYTYPES}
        aadt = sum(WEIGHTS[dt] * sum(vol[dt]) for dt in DAYTYPES)
        if aadt < 100:
            continue
        out[key] = dict(profile={dt: [round(x / aadt, 5) for x in vol[dt]] for dt in DAYTYPES}, aadt_dir=round(aadt),
                        truck_pct=round(100 * truck / n, 1), semi_pct=round(100 * semi / n, 1), days=nd,
                        year=max(d.year for d, _ in lst))
    print(f'  Digitraffic: {len(out)} station-directions with enough whole days')
    return out


def points(stations, summary):
    by_id = {s['id']: s for s in stations}
    pts, dets = [], []
    for (sid, d), h in summary.items():
        s = by_id[sid]
        brg = s['bearing1'] if d == 1 else s['bearing2']
        src = f"Digitraffic TMS station {sid} (road {s['road']} {s['name']}, towards {s.get(f'towards{d}') or d})"
        pts.append(dict(id=str(sid), road=s['road'], dir=str(d), bearing=brg, lat=s['lat'], lon=s['lon'], link_km=12.0,
                        year=h['year'], counted=True, aadf=h['aadt_dir'], truck_pct=h['truck_pct'],
                        semi_pct=h['semi_pct'], both=False, src=src))
        dets.append(dict(lat=s['lat'], lon=s['lon'], bearing=brg, aadt_dir=h['aadt_dir'], profile=h['profile'], src=src,
                         date=str(h['year']), year=h['year'], truck_pct=h['truck_pct'], semi_pct=h['semi_pct'],
                         road=s['road']))
    return pts, dets


def group_profiles(stations, summary, region='FI', motorway_roads=None):
    """One average profile per class: 1 = stations on motorway-numbered roads given in motorway_roads (or all), 2 =
    the rest."""
    by_id = {s['id']: s for s in stations}
    acc = {}
    for (sid, d), h in summary.items():
        cls = 1 if motorway_roads is None or by_id[sid]['road'] in motorway_roads else 2
        acc.setdefault(cls, []).append(h)
    out = {}
    for cls, hs in acc.items():
        prof = {dt: [round(sum(x['profile'][dt][i] for x in hs) / len(hs), 5) for i in range(24)] for dt in DAYTYPES}
        yr = max(x['year'] for x in hs)
        for ur in ('U', 'R'):
            out[f'{region}|{cls}|{ur}'] = dict(profile=prof, stations=len(hs), years=[yr],
                                                label=f'Digitraffic {yr} {region} main roads ({len(hs)} '
                                                      'station-directions)')
    return out
