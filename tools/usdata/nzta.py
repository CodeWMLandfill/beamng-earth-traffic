"""NZ Transport Agency (Waka Kotahi) state highway traffic monitoring sites (New Zealand): AADT for the last five years
and the heavy vehicle share at ~4,000 count sites, both directions together or per carriageway.

Source: ArcGIS layer "State highway traffic monitoring sites" (Assets_SHTrafficMonitoringSites), licence Creative
Commons Attribution 4.0 ("Contains data from NZ Transport Agency"). No key:
  https://services.arcgis.com/CXBb7LAjgIIdcsPt/ArcGIS/rest/services/Assets_SHTrafficMonitoringSites/FeatureServer/0
Fields: sh (state highway), lane ('Both', 'Inc', 'Dec' = one carriageway, 'Ramp'), percentheavy, aadt1yearago ..
aadt5yearsago. Hourly counts after January 2022 are not on the open data portal, so there is no NZ hourly profile:
the mod's built-in typical profile is used (grade C at best).
"""
import json
import os

from .common import http_json

URL = ('https://services.arcgis.com/CXBb7LAjgIIdcsPt/ArcGIS/rest/services/Assets_SHTrafficMonitoringSites/'
       'FeatureServer/0/query')


def download(cache_dir, page=2000):
    path = os.path.join(cache_dir, 'nzta_sites.json')
    if os.path.exists(path):
        with open(path) as f:
            return json.load(f)
    feats, off = [], 0
    while True:
        d = http_json(f'{URL}?where=1%3D1&outFields=*&outSR=4326&resultOffset={off}&resultRecordCount={page}&f=json',
                      timeout=300)
        got = d.get('features') or []
        feats.extend(got)
        if not got or not d.get('exceededTransferLimit'):
            break
        off += len(got)
    os.makedirs(cache_dir, exist_ok=True)
    with open(path, 'w') as f:
        json.dump(feats, f)
    return feats


def points(feats, data_year):
    """Sites -> count points for build_gb.place_points. 'Both' sites fit both carriageways (half each); 'Inc' / 'Dec'
    sites go to the nearest carriageway only; ramps are left out."""
    out = []
    for ft in feats:
        a, g = ft.get('attributes') or {}, ft.get('geometry') or {}
        if a.get('lane') not in ('Both', 'Inc', 'Dec') or g.get('x') is None:
            continue
        aadt, yr = None, None
        for k, key in enumerate(('aadt1yearago', 'aadt2yearsago', 'aadt3yearsago')):
            if a.get(key):
                aadt, yr = float(a[key]), data_year - k
                break
        if not aadt:
            continue
        both = a['lane'] == 'Both'
        hv = a.get('percentheavy')
        out.append(dict(id=a.get('siteref'), road=f"SH{str(a.get('sh') or '').lstrip('0')}", dir=a['lane'], bearing=None,
                        lat=g['y'], lon=g['x'], link_km=8.0, year=yr, counted=True, aadf=aadt,
                        truck_pct=round(float(hv), 1) if hv is not None else None, semi_pct=None, both=both,
                        nearest_only=not both,
                        src=f"NZTA site {a.get('siteref')} (SH{a.get('sh')} {a.get('description') or ''})".replace(',', ' ')))
    print(f'  NZTA: {len(out)} sites with AADT')
    return out
