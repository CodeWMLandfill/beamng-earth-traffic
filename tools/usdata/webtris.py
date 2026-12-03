"""National Highways WebTRIS: 15-minute counts with vehicle length bands at ~20,000 loop sites (MIDAS, TMU, TAME) on
England's motorways and major A roads. Free API, no key: https://webtris.nationalhighways.co.uk/api/swagger/ui/index
Licence: Open Government Licence v3.0 (National Highways). Attribution: "Contains National Highways data".

What the builder takes from it, per sampled site and carriageway:
  * an hourly profile for weekday / saturday / sunday, normalised to the site's AADT (as TMAS profiles),
  * its directional AADT over the sampled weeks,
  * length-band shares: <=5.2 m (cars), 5.21-6.6 m (vans), 6.61-11.6 m (rigid trucks, buses), >11.6 m (articulated
    trucks: "semis"), over the day and per hour.
Sites are sampled (one per carriageway every `spacing_km` along a road) because a site-month is ~3,000 rows.
"""
import json
import os
import re
import time
from concurrent.futures import ThreadPoolExecutor
from datetime import date, datetime

from .common import NetError, dist_m, http_json
from .tmas import DAYTYPES, WEIGHTS

API = 'https://webtris.nationalhighways.co.uk/api/v1.0'
BANDS = ('0 - 520 cm', '521 - 660 cm', '661 - 1160 cm', '1160+ cm')
BAND_NAMES = ('car', 'van', 'rigid', 'artic')
DIR_WORDS = {'northbound': 0, 'north bound': 0, 'eastbound': 90, 'east bound': 90, 'southbound': 180,
             'south bound': 180, 'westbound': 270, 'west bound': 270}


def parse_site(s):
    """A WebTRIS site record -> dict(id, road, lat, lon, bearing, kind) or None (inactive, no road, no position)."""
    if s.get('Status') != 'Active' or s.get('Latitude') is None:
        return None
    name, desc = str(s.get('Name') or ''), str(s.get('Description') or '')
    m = re.match(r'^(M\d+|A\d+M?)\b', name.replace(' ', ''))
    if not m:
        m = re.search(r'\b(M\d+|A\d+\(M\)|A\d+M?)\b', desc)
    if not m:
        return None
    road = m.group(1).replace('(M)', 'M')
    if road.startswith('A') and road.endswith('M'):
        road = road[:-1] + '(M)'
    low = desc.lower()
    brg = next((b for w, b in DIR_WORDS.items() if w in low), None)
    kind = name.split(' ')[0] if ' ' in name else ('MIDAS' if 'midas' in low else 'TMU' if 'tmu' in low else 'site')
    return dict(id=str(s['Id']), road=road, lat=float(s['Latitude']), lon=float(s['Longitude']), bearing=brg,
                kind=kind, name=name, desc=desc)


def list_sites(cache_dir):
    path = os.path.join(cache_dir, 'webtris_sites.json')
    if os.path.exists(path):
        with open(path) as f:
            raw = json.load(f)
    else:
        raw = http_json(f'{API}/sites', timeout=120)
        os.makedirs(cache_dir, exist_ok=True)
        with open(path, 'w') as f:
            json.dump(raw, f)
    return [p for p in (parse_site(s) for s in raw.get('sites', [])) if p]


def sample_sites(sites, spacing_km=12.0, motorway_only=False):
    """One site per (road, direction) every spacing_km (greedy over a 0.1 degree grid); clockwise / unknown-direction
    sites are kept only where no directed site is near."""
    out, taken = [], {}
    for s in sorted(sites, key=lambda s: (s['road'], s['bearing'] is None, s['lat'], s['lon'])):
        if motorway_only and not (s['road'].startswith('M') or s['road'].endswith('(M)')):
            continue
        key = (s['road'], s['bearing'])
        if any(dist_m((s['lat'], s['lon']), (t['lat'], t['lon'])) < spacing_km * 1000 for t in taken.get(key, [])):
            continue
        taken.setdefault(key, []).append(s)
        out.append(s)
    return out


def _fetch(site_id, start, end, page_size=10000):
    rows, page = [], 1
    while True:
        url = (f'{API}/reports/Daily?sites={site_id}&start_date={start:%d%m%Y}&end_date={end:%d%m%Y}'
               f'&page={page}&page_size={page_size}')
        try:
            d = http_json(url, tries=3, timeout=180, backoff=(5, 20, 60))
        except NetError as e:
            if '204' in str(e) or '404' in str(e) or 'not with JSON' in str(e):
                return rows   # 204 No Content: the site has no data in the window
            raise
        if not isinstance(d, dict):
            return rows
        rows.extend(d.get('Rows') or [])
        hdr = d.get('Header') or {}
        if len(rows) >= int(hdr.get('row_count') or 0) or not d.get('Rows'):
            return rows
        page += 1


def _num(v):
    try:
        return float(v)
    except (TypeError, ValueError):
        return None


def summarise(rows, min_intervals=92):
    """15-minute rows -> dict(aadt_dir, profile{daytype:[24]}, bands{name: share}, bandsHour{daytype: [[4]*24]},
    days{daytype: n}, years) or None. Days with fewer than min_intervals complete intervals are dropped."""
    by_day = {}
    for r in rows:
        tot = _num(r.get('Total Volume'))
        if tot is None:
            continue
        try:
            day = datetime.strptime(r['Report Date'][:10], '%Y-%m-%d').date()
            hh = int(str(r['Time Period Ending'])[:2])
        except (KeyError, ValueError):
            continue
        bands = [_num(r.get(b)) for b in BANDS]
        by_day.setdefault(day, []).append((hh, tot, bands))
    vol = {dt: [0.0] * 24 for dt in DAYTYPES}
    bnd = {dt: [[0.0] * 4 for _ in range(24)] for dt in DAYTYPES}
    nd = {dt: 0 for dt in DAYTYPES}
    years = set()
    for day, ivs in by_day.items():
        if len(ivs) < min_intervals:
            continue
        dt = 'sunday' if day.weekday() == 6 else 'saturday' if day.weekday() == 5 else 'weekday'
        h = [0.0] * 24
        hb = [[0.0] * 4 for _ in range(24)]
        for hh, tot, bands in ivs:
            h[hh] += tot
            if all(b is not None for b in bands):
                for k in range(4):
                    hb[hh][k] += bands[k]
        scale = 96.0 / len(ivs)
        for i in range(24):
            vol[dt][i] += h[i] * scale
            for k in range(4):
                bnd[dt][i][k] += hb[i][k] * scale
        nd[dt] += 1
        years.add(day.year)
    if nd['weekday'] < 5 or nd['saturday'] < 1 or nd['sunday'] < 1:
        return None
    for dt in DAYTYPES:
        vol[dt] = [v / nd[dt] for v in vol[dt]]
        bnd[dt] = [[b / nd[dt] for b in hb] for hb in bnd[dt]]
    aadt = sum(WEIGHTS[dt] * sum(vol[dt]) for dt in DAYTYPES)
    if aadt < 100:
        return None
    tot_b = [sum(WEIGHTS[dt] * sum(bnd[dt][i][k] for i in range(24)) for dt in DAYTYPES) for k in range(4)]
    sb = sum(tot_b)
    if sb <= 0:
        return None
    bands = {BAND_NAMES[k]: round(tot_b[k] / sb, 4) for k in range(4)}
    bands_hour = {dt: [[round(b / max(1e-9, sum(hb)), 3) for b in hb] for hb in bnd[dt]] for dt in DAYTYPES}
    return dict(aadt_dir=round(aadt), profile={dt: [round(v / aadt, 5) for v in vol[dt]] for dt in DAYTYPES},
                bands=bands, bandsHour=bands_hour, days=nd, years=sorted(years))


def fetch_sites(sites, start, end, cache_dir, workers=6):
    """Summaries for the sites ({id: summary}); each site's answer is cached (re-runs resume)."""
    cdir = os.path.join(cache_dir, 'webtris')
    os.makedirs(cdir, exist_ok=True)
    tag = f'{start:%Y%m%d}_{end:%Y%m%d}'
    out, t0 = {}, time.time()

    def one(s):
        path = os.path.join(cdir, f'{s["id"]}_{tag}.json')
        if os.path.exists(path):
            with open(path) as f:
                return s['id'], json.load(f)
        try:
            rows = _fetch(s['id'], start, end)
        except NetError as e:
            print(f'  WebTRIS site {s["id"]}: {e}')
            return s['id'], None
        summ = summarise(rows)
        with open(path, 'w') as f:
            json.dump(summ, f)
        return s['id'], summ

    with ThreadPoolExecutor(workers) as ex:
        for k, (sid, summ) in enumerate(ex.map(one, sites)):
            if summ:
                out[sid] = summ
            if (k + 1) % 50 == 0:
                print(f'  WebTRIS: {k + 1}/{len(sites)} sites ({len(out)} usable, {time.time() - t0:.0f} s)', flush=True)
    return out


def default_window(today=None):
    """Eight weeks of a neutral autumn (September and October, out of school holidays) of last year: WebTRIS uploads
    lag by a month or more, so this year's autumn is often not there yet."""
    y = (today or date.today()).year - 1
    return date(y, 9, 8), date(y, 11, 2)


def to_detectors(sites, summaries):
    """Sampled sites with a summary -> detector dicts for conflate (as feeds.read_detectors gives)."""
    out = []
    for s in sites:
        sm = summaries.get(s['id'])
        if not sm:
            continue
        b = sm['bands']
        out.append(dict(lat=s['lat'], lon=s['lon'], bearing=s['bearing'], aadt_dir=sm['aadt_dir'],
                        profile=sm['profile'], src=f"WebTRIS site {s['id']} ({s['name']}, {s['road']})",
                        date=f"{sm['years'][0]}-09..{sm['years'][-1]}-10" if sm['years'] else '',
                        year=sm['years'][-1] if sm['years'] else None,
                        truck_pct=round(100 * (b['rigid'] + b['artic']), 1), semi_pct=round(100 * b['artic'], 1),
                        road=s['road']))
    return out


def group_profiles(sites, summaries, country='GB'):
    """Average profiles per class (1 motorway, 2 A road) -> groups keyed like TMAS ('GB|1|U'); urban and rural keys
    share the profile (WebTRIS has no area type)."""
    acc = {}
    for s in sites:
        sm = summaries.get(s['id'])
        if not sm:
            continue
        cls = 1 if s['road'].startswith('M') or s['road'].endswith('(M)') else 2
        acc.setdefault(cls, []).append(sm)
    out = {}
    for cls, ss in acc.items():
        prof = {dt: [round(sum(x['profile'][dt][h] for x in ss) / len(ss), 5) for h in range(24)] for dt in DAYTYPES}
        years = sorted(set(y for x in ss for y in x['years']))
        name = 'motorway' if cls == 1 else 'A road'
        for ur in ('U', 'R'):
            out[f'{country}|{cls}|{ur}'] = dict(
                profile=prof, stations=len(ss), years=years,
                label=f"WebTRIS {years[-1] if years else ''} {country} {name} ({len(ss)} sites)")
    return out


def mean_bands(summaries):
    ss = [s['bands'] for s in summaries.values()]
    return {k: round(sum(s[k] for s in ss) / len(ss), 4) for k in BAND_NAMES} if ss else None
