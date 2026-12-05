"""BASt automatic permanent counting stations (Germany): hourly counts per direction at ~2,000 stations on Autobahnen
and Bundesstrassen, with trucks counted separately and, at "8+1" classifier stations, articulated trucks
(Sattelzuege) on their own.

Source: Bundesanstalt fuer Strassen- und Verkehrswesen (BASt), www.bast.de/dauerzaehlstellen:
  station list (per year): .../verkehrszaehlung/Daten/<year>_1/Jawe<year>.csv?view=renderTcDataExportCSV
  hourly values (per year): https://www.bast.de/videos/<year>_A_S.zip (Autobahn), <year>_B_S.zip (Bundesstrassen)
Licence: Datenlizenz Deutschland - Namensnennung - 2.0 (dl-de/by-2-0) per the open data catalogues that list this
data; attribution "Bundesanstalt fuer Strassen- und Verkehrswesen (BASt)". Check bast.de before publishing a build.

Hourly file columns (';'): TKNR;Zst;Land;Strklas;Strnum;Datum(YYMMDD);Wotag(1 Mon..7 Sun);Fahrtzw;Stunde(01..24);
KFZ_R1;K_KFZ_R1;KFZ_R2;K_KFZ_R2;Lkw_R1;K_Lkw_R1;Lkw_R2;K_Lkw_R2; then 8+1 classes per direction (PLZ, Pkw, Lfw, Mot,
PmA, Bus, LoA, Lzg, Sat, Son), each with its K_ flag. -1 = not counted. A K_ flag of '-' means a plausible value.
"""
import csv
import io
import os
import zipfile

from .common import http_get
from .tmas import DAYTYPES, WEIGHTS

PAGE = 'https://www.bast.de/DE/Themen/Digitales/HF_1/Massnahmen/verkehrszaehlung/Daten/{y}_1/Jawe{y}.csv' \
       '?view=renderTcDataExportCSV'
HOURLY = 'https://www.bast.de/videos/{y}_{k}_S.zip'
DIR_BEARING = {'N': 0, 'O': 90, 'E': 90, 'S': 180, 'W': 270}


def download(year, kinds, cache_dir):
    os.makedirs(cache_dir, exist_ok=True)
    out = {}
    for name, url in [('stations', PAGE.format(y=year))] + [(k, HOURLY.format(y=year, k=k)) for k in kinds]:
        path = os.path.join(cache_dir, f'bast_{year}_{name}' + ('.csv' if name == 'stations' else '.zip'))
        if not os.path.exists(path):
            print(f'  BASt: downloading {name} {year}...')
            body = http_get(url, timeout=3600)
            with open(path, 'wb') as f:
                f.write(body)
        out[name] = path
    return out


def _f(s):
    try:
        return float(str(s).strip().replace('.', '').replace(',', '.')) if ',' in str(s) else float(str(s).strip())
    except ValueError:
        return None


def read_stations(path, classes=('A',)):
    """Station list -> {DZ_Nr: dict(id, name, road ('A1'), cls, lat, lon, bearing1, bearing2, lanes)}."""
    out = {}
    with open(path, encoding='latin-1') as f:
        rd = csv.reader(f, delimiter=';')
        head = [h.strip() for h in next(rd)]
        ix = {h: i for i, h in enumerate(head)}
        for r in rd:
            if len(r) < len(head) or r[ix['Str_Kl']].strip() not in classes:
                continue
            lat, lon = _f(r[ix['Koor_WGS84_N']]), _f(r[ix['Koor_WGS84_E']])
            if not lat or not lon:
                continue
            kl, nr = r[ix['Str_Kl']].strip(), r[ix['Str_Nr']].strip()
            out[r[ix['DZ_Nr']].strip()] = dict(
                id=r[ix['DZ_Nr']].strip(), name=r[ix['DZ_Name']].strip(), road=f'{kl}{nr}', cls=kl, lat=lat, lon=lon,
                bearing1=DIR_BEARING.get(r[ix['Hi_Ri1']].strip().upper()[:1]),
                bearing2=DIR_BEARING.get(r[ix['Hi_Ri2']].strip().upper()[:1]),
                classes=r[ix['Erf_Art']].strip())
    print(f'  BASt: {len(out)} stations on {"/".join(classes)} roads')
    return out


def _num(v, flag):
    try:
        x = float(v)
    except ValueError:
        return None
    return x if x >= 0 and flag.strip() in ('-', '') else None


def read_hourly(paths, stations):
    """Hourly zips -> {(station id, 1|2): dict(profile, aadt_dir, truck_pct, semi_pct, days, year)}. Only days with all
    24 hours plausible count; public holidays (Fahrtzw 's' on a weekday) are left out."""
    acc = {}

    def flush(cur):
        for (zst, d, day), c in cur.items():
            if any(v is None for v in c['h']):
                continue
            dt = 'sunday' if c['wd'] == 7 else 'saturday' if c['wd'] == 6 else 'weekday'
            a = acc.setdefault((zst, d), dict(sums={x: [0.0] * 24 for x in DAYTYPES}, days={x: 0 for x in DAYTYPES},
                                              lkw=0.0, sat=0.0, satkfz=0.0, kfz=0.0, yrs=set()))
            for i in range(24):
                a['sums'][dt][i] += c['h'][i]
            a['days'][dt] += 1
            tot = sum(c['h'])
            a['kfz'] += tot
            a['lkw'] += c['lkw']
            if c['satn'] == 24:
                a['sat'] += c['sat']
                a['satkfz'] += tot
            a['yrs'].add(2000 + int(c['yr']))
        cur.clear()

    for path in paths:
        with zipfile.ZipFile(path) as z:
            for name in z.namelist():
                with z.open(name) as fb:
                    f = io.TextIOWrapper(fb, encoding='latin-1')
                    head = [h.strip() for h in next(f).split(';')]
                    ix = {h: i for i, h in enumerate(head)}
                    cur, last = {}, None
                    for line in f:
                        r = line.split(';')
                        zst = r[ix['Zst']].strip()
                        if zst != last:
                            flush(cur)      # the file is sorted by station: keep one station's days in memory
                            last = zst
                        if zst not in stations:
                            continue
                        day, wd, fz, hr = r[ix['Datum']].strip(), int(r[ix['Wotag']]), r[ix['Fahrtzw']].strip(), \
                            int(r[ix['Stunde']]) - 1
                        if fz == 's' and wd != 7:
                            continue
                        for d in (1, 2):
                            kfz = _num(r[ix[f'KFZ_R{d}']], r[ix[f'K_KFZ_R{d}']])
                            if kfz is None:
                                continue
                            lkw = _num(r[ix[f'Lkw_R{d}']], r[ix[f'K_Lkw_R{d}']])
                            sat = _num(r[ix[f'Sat_R{d}']], r[ix[f'K_Sat_R{d}']]) if f'Sat_R{d}' in ix else None
                            c = cur.setdefault((zst, d, day), dict(wd=wd, h=[None] * 24, lkw=0.0, sat=0.0, satn=0,
                                                                   yr=day[:2]))
                            c['h'][hr] = kfz
                            if lkw is not None:
                                c['lkw'] += lkw
                            if sat is not None:
                                c['sat'] += sat
                                c['satn'] += 1
                    flush(cur)
    out = {}
    for key, a in acc.items():
        nd = a['days']
        if nd['weekday'] < 30 or nd['saturday'] < 6 or nd['sunday'] < 6:
            continue
        vol = {dt: [v / nd[dt] for v in a['sums'][dt]] for dt in DAYTYPES}
        aadt = sum(WEIGHTS[dt] * sum(vol[dt]) for dt in DAYTYPES)
        if aadt < 100:
            continue
        out[key] = dict(profile={dt: [round(v / aadt, 5) for v in vol[dt]] for dt in DAYTYPES}, aadt_dir=round(aadt),
                        truck_pct=round(100 * a['lkw'] / a['kfz'], 1) if a['kfz'] else None,
                        semi_pct=round(100 * a['sat'] / a['satkfz'], 1) if a['satkfz'] > 0 else None,
                        days=nd, year=max(a['yrs']))
    print(f'  BASt: {len(out)} station-directions with enough full days')
    return out


def points(stations, hourly):
    pts, dets = [], []
    for (zst, d), h in hourly.items():
        s = stations[zst]
        brg = s['bearing1'] if d == 1 else s['bearing2']
        src = f"BASt station {zst} ({s['road']} {s['name']}, direction {d})"
        pts.append(dict(id=zst, road=s['road'], dir=str(d), bearing=brg, lat=s['lat'], lon=s['lon'], link_km=12.0,
                        year=h['year'], counted=True, aadf=h['aadt_dir'], truck_pct=h['truck_pct'],
                        semi_pct=h['semi_pct'], both=False, src=src))
        dets.append(dict(lat=s['lat'], lon=s['lon'], bearing=brg, aadt_dir=h['aadt_dir'], profile=h['profile'], src=src,
                         date=str(h['year']), year=h['year'], truck_pct=h['truck_pct'], semi_pct=h['semi_pct'],
                         road=s['road']))
    return pts, dets


def group_profiles(stations, hourly, region='DEU'):
    acc = {}
    for (zst, d), h in hourly.items():
        acc.setdefault(1 if stations[zst]['cls'] == 'A' else 2, []).append(h)
    out = {}
    for cls, hs in acc.items():
        prof = {dt: [round(sum(x['profile'][dt][i] for x in hs) / len(hs), 5) for i in range(24)] for dt in DAYTYPES}
        yr = max(x['year'] for x in hs)
        for ur in ('U', 'R'):
            out[f'{region}|{cls}|{ur}'] = dict(profile=prof, stations=len(hs), years=[yr],
                                                label=f"BASt {yr} {region} {'Autobahn' if cls == 1 else 'Bundesstrasse'} "
                                                      f"({len(hs)} station-directions)")
    return out
