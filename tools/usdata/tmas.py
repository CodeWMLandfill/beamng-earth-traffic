"""FHWA TMAS continuous count station volumes -> hourly profiles (public domain).

Input: the monthly zips from FHWA's TMAS page (e.g. jan_2025_ccs_data.zip) and, for station locations, the year's
station zip (2025_station_data.zip). Zips inside zips and folders are searched; every text file is read line by line.

Volume records (TMG 2001 layout, which TMAS keeps; since 2020 pipe-delimited, before that fixed width, 141 columns):
  RT|State|F_System|Station_Id|Travel_Dir|Travel_Lane|Year|Month|Day|Day_of_Week|Hour_00..Hour_23|Restrictions
RT is 3, Day_of_Week 1 = Sunday .. 7 = Saturday, lane 0 = all lanes together. Same layout as FHWA's own
TMAS-Traffic-Volume-Data-Rearrangement-Tool.

A profile is the station's mean volume per day type and hour divided by its AADT (all days, weekdays weighted 5/7),
so weekends come out lower than weekdays, as in reality. Profiles are averaged per state, road class and area type
(rural / urban), and per class nationally as the fallback.
"""
import concurrent.futures
import io
import json
import os
import urllib.parse
import zipfile

from .common import FIPS_TO_STATE, STATES, NetError, http_json

DAYTYPES = ('weekday', 'saturday', 'sunday')
WEIGHTS = {'weekday': 5 / 7, 'saturday': 1 / 7, 'sunday': 1 / 7}
CLASS_NAMES = {1: 'interstate', 2: 'freeway', 3: 'principal arterial'}
# old two-digit functional classes (TMG 2001): rural 01-09, urban 11-19
OLD_FC = {1: (1, False), 2: (3, False), 6: (4, False), 7: (5, False), 8: (6, False), 9: (7, False),
          11: (1, True), 12: (2, True), 14: (3, True), 16: (4, True), 17: (5, True), 19: (7, True)}


def parse_fc(s):
    """'1U' -> (1, True); '2R' -> (2, False); '11' -> (1, True) (old codes); unknown -> (None, None)."""
    s = (s or '').strip().upper()
    if not s:
        return None, None
    if s[-1] in 'RU' and s[:-1].isdigit():
        return int(s[:-1]), s[-1] == 'U'
    if s.isdigit():
        return OLD_FC.get(int(s), (None, None))
    return None, None


def daytype(dow):
    return 'sunday' if dow == 1 else 'saturday' if dow == 7 else 'weekday'


def _int(s):
    s = s.strip()
    if not s or not s.lstrip('-').isdigit():
        return None
    return int(s)


def parse_volume_line(line):
    """One volume record -> dict or None (headers, other record types, broken lines)."""
    line = line.rstrip('\r\n')
    if not line or line[0] != '3':
        return None
    if '|' in line:
        f = line.split('|')
        if len(f) < 34:
            return None
        st, fc, sid, d, ln, yr, mo, dow = f[1], f[2], f[3], f[4], f[5], f[6], f[7], f[9]
        hours = f[10:34]
        restr = f[34] if len(f) > 34 else ''
    else:
        if len(line) < 140:
            return None
        st, fc, sid, d, ln, yr, mo, dow = (line[1:3], line[3:5], line[5:11], line[11:12], line[12:13], line[13:15],
                                           line[15:17], line[19:20])
        hours = [line[20 + 5 * k:25 + 5 * k] for k in range(24)]
        restr = line[140:141]
    vals = [_int(h) for h in hours]
    if any(v is None or v < 0 for v in vals):
        return None
    y, m, dw = _int(yr), _int(mo), _int(dow)
    if y is None or m is None or dw is None or not 1 <= dw <= 7 or not 1 <= m <= 12:
        return None
    if y < 100:
        y += 2000
    cls, urban = parse_fc(fc)
    return dict(state=FIPS_TO_STATE.get(_int(st) or -1), sid=sid.strip().lstrip('0') or '0', dir=_int(d) or 0,
                lane=_int(ln) or 0, year=y, month=m, dow=dw, cls=cls, urban=urban, vol=vals,
                restricted=restr.strip() not in ('', '0'))


def iter_lines(path):
    """Every text line of a file, a folder, or a zip (with nested zips)."""
    if os.path.isdir(path):
        for base, _, files in os.walk(path):
            for f in sorted(files):
                yield from iter_lines(os.path.join(base, f))
        return
    if path.lower().endswith('.zip'):
        with zipfile.ZipFile(path) as z:
            yield from _iter_zip(z)
        return
    with open(path, encoding='latin-1') as f:
        yield from f


def _iter_zip(z):
    for n in z.namelist():
        if n.endswith('/'):
            continue
        if n.lower().endswith('.zip'):
            with zipfile.ZipFile(io.BytesIO(z.read(n))) as inner:
                yield from _iter_zip(inner)
        else:
            with z.open(n) as f:
                yield from io.TextIOWrapper(f, encoding='latin-1')


class Acc:
    """Per station + direction + lane: sums per (day type, hour), day counts, monthly daily totals."""
    __slots__ = ('sums', 'days', 'msum', 'mdays', 'years', 'cls', 'urban')

    def __init__(self):
        self.sums = {d: [0.0] * 24 for d in DAYTYPES}
        self.days = {d: 0 for d in DAYTYPES}
        self.msum, self.mdays = [0.0] * 12, [0] * 12
        self.years = set()
        self.cls = self.urban = None


def read_volumes(paths, states=None):
    acc = {}
    n = bad = 0
    for p in paths:
        for line in iter_lines(p):
            r = parse_volume_line(line)
            if not r:
                if line[:1] == '3':
                    bad += 1
                continue
            if r['restricted'] or sum(r['vol']) == 0 or (states and r['state'] not in states):
                continue
            key = (r['state'], r['sid'], r['dir'], r['lane'])
            a = acc.get(key)
            if a is None:
                a = acc[key] = Acc()
            dt = daytype(r['dow'])
            s = a.sums[dt]
            for h in range(24):
                s[h] += r['vol'][h]
            a.days[dt] += 1
            a.msum[r['month'] - 1] += sum(r['vol'])
            a.mdays[r['month'] - 1] += 1
            a.years.add(r['year'])
            a.cls, a.urban = r['cls'] or a.cls, r['urban'] if r['urban'] is not None else a.urban
            n += 1
    print(f'  TMAS: {n} station-days read' + (f', {bad} broken lines skipped' if bad else ''))
    return acc


def station_profiles(acc, min_days=20):
    """(state, sid, dir) -> dict(aadt_dir, profile{daytype: [24 shares of AADT]}, month[12], days, years, cls, urban)."""
    by = {}
    for (st, sid, d, lane), a in acc.items():
        by.setdefault((st, sid, d), []).append((lane, a))
    out = {}
    for key, lanes in by.items():
        lane0 = [a for ln, a in lanes if ln == 0]
        use = lane0 or [a for _, a in lanes]
        if any(min(a.days.values()) == 0 for a in use):
            continue  # needs every day type
        mean = {dt: [sum(a.sums[dt][h] / a.days[dt] for a in use) for h in range(24)] for dt in DAYTYPES}
        aadt = sum(WEIGHTS[dt] * sum(mean[dt]) for dt in DAYTYPES)
        days = min(sum(a.days.values()) for a in use)
        if aadt <= 0 or days < min_days:
            continue
        month = []
        for m in range(12):
            md = [a.msum[m] / a.mdays[m] for a in use if a.mdays[m]]
            month.append(round(sum(md) / aadt, 3) if len(md) == len(use) else None)
        out[key] = dict(aadt_dir=round(aadt), days=days, years=sorted(set().union(*[a.years for a in use])),
                        cls=use[0].cls, urban=use[0].urban, month=month,
                        profile={dt: [round(v / aadt, 5) for v in mean[dt]] for dt in DAYTYPES})
    return out


def group_key(state, cls, urban):
    return f"{state}|{cls}|{'U' if urban else 'R'}"


def group_profiles(stations):
    """Average station profiles per state/class/area and per class nationally ('US|1|U')."""
    groups = {}
    for (st, sid, d), s in stations.items():
        if s['cls'] not in CLASS_NAMES or s['urban'] is None or d in (0, 9):
            continue
        for key in (group_key(st, s['cls'], s['urban']), group_key('US', s['cls'], s['urban'])):
            groups.setdefault(key, []).append(s)
    out = {}
    for key, ss in groups.items():
        prof = {dt: [round(sum(s['profile'][dt][h] for s in ss) / len(ss), 5) for h in range(24)] for dt in DAYTYPES}
        st, cls, ur = key.split('|')
        years = sorted(set(y for s in ss for y in s['years']))
        out[key] = dict(profile=prof, stations=len(ss), years=years,
                        label=f"TMAS {years[-1] if years else ''} {st} {CLASS_NAMES[int(cls)]} "
                              f"{'urban' if ur == 'U' else 'rural'} ({len(ss)} station{'s' if len(ss) != 1 else ''})")
    return out


def read_stations(paths):
    """Station locations from the station files: (state, sid, dir) -> (lat, lon). Pipe-delimited with a header
    (2020+), TMG 2022 order without one, or the old fixed-width layout (latitude in columns 102-109, implied decimals)."""
    out = {}
    for p in paths:
        header = None
        for line in iter_lines(p):
            line = line.rstrip('\r\n')
            if not line:
                continue
            if '|' in line:
                f = [x.strip() for x in line.split('|')]
                up = [x.upper() for x in f]
                if any('LAT' in x for x in up) and not any(x.replace('.', '').replace('-', '').isdigit() for x in f[:3]):
                    header = up
                    continue
                if header:
                    row = dict(zip(header, f))
                    st, sid, d = row.get('STATE_CODE') or row.get('SFIPS'), row.get('STATION_ID') or row.get('ID'), \
                        row.get('TRAVEL_DIR') or row.get('DIR')
                    lat = row.get('LATITUDE') or row.get('LAT')
                    lon = row.get('LONGITUDE') or row.get('LONG') or row.get('LON')
                else:
                    if len(f) < 14:
                        continue
                    st, sid, d, lat, lon = f[1], f[2], f[3], f[12], f[13]
                try:
                    la, lo = float(lat), float(lon)
                except (TypeError, ValueError):
                    continue
                if lo > 0:
                    lo = -lo  # west assumed in older files
            else:
                if line[:1] != 'S' or len(line) < 118:
                    continue
                st, sid, d = line[1:3], line[3:9], line[9:10]
                try:
                    la, lo = int(line[101:109]) / 1e6, -int(line[109:118]) / 1e6
                except ValueError:
                    continue
            if not (15 < la < 72 and -180 < lo < -60):
                continue
            key = (FIPS_TO_STATE.get(_int(str(st)) or -1), str(sid).strip().lstrip('0') or '0', _int(str(d)) or 0)
            out[key] = (la, lo)
    print(f'  TMAS: {len(out)} station locations')
    return out


# ------------------------------------------------------------------ download through data.transportation.gov
# "Travel Monitoring Analysis System (TMAS) Traffic Volume <year>" datasets: one row per station, direction, lane,
# day and hour (columns state_cd, fsystem_cd, rural_urban, station_id, direction, lane, month, day, day_of_week,
# hours "08:00", veh_count). FHWA's own TMAS page (highways.dot.gov) refuses many cloud and VPN addresses; this
# mirror does not. It has no station locations, so it gives the state profiles, not per-station grade-A runs.
API_DATASETS = {2023: 'kv7k-jsg5', 2022: 'ytjj-yht4', 2021: '9fns-puia'}
API = 'https://data.transportation.gov/resource/{id}.json'


def _soql(ds, select, where, group, page=50000):
    rows, off = [], 0
    while True:
        q = urllib.parse.urlencode({'$select': select, '$where': where, '$group': group, '$order': group,
                                    '$limit': page, '$offset': off})
        got = http_json(API.format(id=ds) + '?' + q, timeout=600, tries=5, backoff=(10, 30, 60, 120))
        rows.extend(got)
        if len(got) < page:
            return rows
        off += page


def download_state_volumes(state, year=2023, cache_dir=None):
    """The state's TMAS volumes from data.transportation.gov, summed over lanes and aggregated server-side into the
    same per station-direction accumulators read_volumes builds (lane key 0). Cached as JSON."""
    ds = API_DATASETS.get(year)
    if not ds:
        raise NetError(f'no TMAS dataset id known for {year} (known: {sorted(API_DATASETS)})')
    cache = os.path.join(cache_dir, f'tmas_{year}_{state}.json') if cache_dir else None
    if cache and os.path.exists(cache):
        print(f'  TMAS {state}: using {cache}')
        with open(cache, encoding='utf-8') as f:
            hourly, days = json.load(f)
    else:
        fips = STATES[state][0]
        # a state-wide group-by is too slow for the server (minutes, then nothing): list the stations from a thin
        # slice (the 15th of each month at noon), then ask per station, which the server answers in seconds
        sids = sorted({r['station_id'] for r in _soql(ds, 'station_id,count(*) as n',
                                                      f"state_cd='{fips}' AND day='15' AND hours='12:00'",
                                                      'station_id')})
        print(f'  TMAS {state} {year}: {len(sids)} stations')

        def one(sid):
            where = f"state_cd='{fips}' AND station_id='{sid}'"
            return (_soql(ds, 'station_id,direction,fsystem_cd,rural_urban,month,day_of_week,hours,'
                              'sum(veh_count) as v', where,
                          'station_id,direction,fsystem_cd,rural_urban,month,day_of_week,hours'),
                    _soql(ds, 'station_id,direction,month,day_of_week,count(distinct day) as nd', where,
                          'station_id,direction,month,day_of_week'))

        hourly, days = [], []
        with concurrent.futures.ThreadPoolExecutor(4) as ex:
            for k, (h, d) in enumerate(ex.map(one, sids)):
                hourly += h
                days += d
                if (k + 1) % 25 == 0:
                    print(f'  TMAS {state} {year}: {k + 1}/{len(sids)} stations')
        if cache:
            os.makedirs(cache_dir, exist_ok=True)
            with open(cache, 'w', encoding='utf-8') as f:
                json.dump([hourly, days], f)
    nd = {(r['station_id'], r['direction'], r['month'], r['day_of_week']): int(r['nd']) for r in days}
    acc = {}
    for r in hourly:
        sid = r['station_id'].strip().lstrip('0') or '0'
        key = (state, sid, _int(r['direction']) or 0, 0)
        a = acc.get(key)
        if a is None:
            a = acc[key] = Acc()
            a.years.add(year)
            a.cls = _int(r.get('fsystem_cd') or '') or None
            a.urban = {'U': True, 'R': False}.get((r.get('rural_urban') or '').strip().upper())
        h = _int((r.get('hours') or '').split(':')[0])
        dow, m = _int(r['day_of_week']), _int(r['month'])
        if h is None or not 0 <= h < 24 or dow is None or not 1 <= dow <= 7 or m is None or not 1 <= m <= 12:
            continue
        a.sums[daytype(dow)][h] += float(r['v'])
        a.msum[m - 1] += float(r['v'])
    # day counts once per (station, direction, month, day of week)
    for (sid0, d, m, dow), n in nd.items():
        key = (state, sid0.strip().lstrip('0') or '0', _int(d) or 0, 0)
        a = acc.get(key)
        if a is None:
            continue
        a.days[daytype(_int(dow))] += n
        a.mdays[_int(m) - 1] += n
    print(f'  TMAS {state}: {len(acc)} station-directions from data.transportation.gov ({year})')
    return acc
