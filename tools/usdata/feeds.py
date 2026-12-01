"""Hourly detector counts from state feeds (the best data: a measured hourly profile on that exact road).

Generic CSV (any state; one row per detector, day type and hour), header required:
    id,lat,lon,dir,daytype,hour,veh_per_h,source,date
  dir      the direction of travel: N/S/E/W (or NB, SB, ...), or a compass bearing in degrees
  daytype  weekday | saturday | sunday
  source   free text shown in the game ("WSDOT loop 405es00123"); date: when the counts are from ("2025" or a range)

Caltrans PeMS (California): pems_to_csv() turns PeMS "station_hour" files plus the district's station metadata file
into that CSV (mainline stations only). PeMS needs a free account at pems.dot.ca.gov; check its terms before you
share the data.
"""
import csv
import gzip
import io
import os
from datetime import datetime

from .tmas import DAYTYPES, WEIGHTS

DIR_BEARING = {'N': 0, 'NE': 45, 'E': 90, 'SE': 135, 'S': 180, 'SW': 225, 'W': 270, 'NW': 315}


def parse_dir(s):
    s = str(s or '').strip().upper()
    if s.endswith('B') and s[:-1] in DIR_BEARING:
        s = s[:-1]
    if s in DIR_BEARING:
        return DIR_BEARING[s]
    try:
        return float(s) % 360
    except ValueError:
        return None


def read_detectors(path):
    """-> {id: dict(lat, lon, bearing, aadt_dir, profile{daytype: [24 shares of AADT]}, source, date, hours)}"""
    raw = {}
    with open(path, newline='', encoding='utf-8-sig') as f:
        for row in csv.DictReader(f):
            row = {k.strip().lower(): (v or '').strip() for k, v in row.items() if k}
            d = raw.setdefault(row['id'], dict(lat=float(row['lat']), lon=float(row['lon']), bearing=parse_dir(row.get('dir')),
                                               vol={dt: [None] * 24 for dt in DAYTYPES}, source=row.get('source') or
                                               f"detector {row['id']}", date=row.get('date') or ''))
            dt = row['daytype'].lower()
            if dt in d['vol']:
                d['vol'][dt][int(row['hour'])] = float(row['veh_per_h'])
    out = {}
    for k, d in raw.items():
        vol = d.pop('vol')
        if any(v is None for dt in DAYTYPES for v in vol[dt]):
            # a day type missing: borrow weekday's shape (common when only weekdays were collected)
            for dt in DAYTYPES:
                if any(v is None for v in vol[dt]):
                    vol[dt] = list(vol['weekday']) if None not in vol['weekday'] else None
            if any(vol[dt] is None for dt in DAYTYPES):
                print(f'  detector {k}: incomplete hours, skipped')
                continue
            d['filled'] = True
        aadt = sum(WEIGHTS[dt] * sum(vol[dt]) for dt in DAYTYPES)
        if aadt <= 0:
            continue
        d['aadt_dir'] = round(aadt)
        d['profile'] = {dt: [round(v / aadt, 5) for v in vol[dt]] for dt in DAYTYPES}
        out[k] = d
    print(f'  detectors: {len(out)} from {os.path.basename(path)}')
    return out


# ------------------------------------------------------------------ Caltrans PeMS
def _open_text(path):
    if path.endswith('.gz'):
        return io.TextIOWrapper(gzip.open(path), encoding='latin-1')
    return open(path, encoding='latin-1')


def read_pems_meta(path):
    """District station metadata (tab separated, header: ID Fwy Dir District County City State_PM Abs_PM Latitude
    Longitude Length Type Lanes Name ...) -> {id: (lat, lon, dir, fwy, name)} for mainline (Type ML) stations."""
    out = {}
    with _open_text(path) as f:
        rd = csv.DictReader(f, delimiter='\t')
        for r in rd:
            if (r.get('Type') or '').strip() != 'ML':
                continue
            try:
                out[r['ID'].strip()] = (float(r['Latitude']), float(r['Longitude']), r['Dir'].strip(), r['Fwy'].strip(),
                                        (r.get('Name') or '').strip())
            except (KeyError, ValueError):
                continue
    return out


def pems_to_csv(hour_files, meta_file, out_path, min_obs=50.0):
    """PeMS station_hour rows: Timestamp, Station, District, Route, Direction, Lane Type, Station Length, Samples,
    % Observed, Total Flow, ... Averages Total Flow per station, day type and hour (rows under min_obs % observed
    are dropped) and writes the generic detector CSV."""
    meta = read_pems_meta(meta_file)
    sums, cnt, dates = {}, {}, {}
    for p in hour_files:
        with _open_text(p) as f:
            for row in csv.reader(f):
                if len(row) < 10 or row[1] not in meta or row[5].strip() != 'ML':
                    continue
                try:
                    ts = datetime.strptime(row[0].strip(), '%m/%d/%Y %H:%M:%S')
                    obs = float(row[8] or 0)
                    flow = float(row[9])
                except ValueError:
                    continue
                if obs < min_obs:
                    continue
                dt = 'sunday' if ts.weekday() == 6 else 'saturday' if ts.weekday() == 5 else 'weekday'
                k = (row[1], dt, ts.hour)
                sums[k] = sums.get(k, 0.0) + flow
                cnt[k] = cnt.get(k, 0) + 1
                lo, hi = dates.get(row[1], (ts, ts))
                dates[row[1]] = (min(lo, ts), max(hi, ts))
    n = 0
    with open(out_path, 'w', newline='') as f:
        w = csv.writer(f)
        w.writerow(['id', 'lat', 'lon', 'dir', 'daytype', 'hour', 'veh_per_h', 'source', 'date'])
        for sid, (lat, lon, d, fwy, name) in sorted(meta.items()):
            if sid not in dates:
                continue
            lo, hi = dates[sid]
            for dt in DAYTYPES:
                for h in range(24):
                    k = (sid, dt, h)
                    if k in cnt:
                        w.writerow([sid, lat, lon, d, dt, h, round(sums[k] / cnt[k], 1),
                                    f'PeMS station {sid} ({fwy}-{d} {name})'.replace(',', ' '),
                                    f'{lo:%Y-%m}..{hi:%Y-%m}'])
            n += 1
    print(f'wrote {out_path}: {n} PeMS stations')
    return n
