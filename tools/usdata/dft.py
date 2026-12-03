"""Department for Transport road traffic statistics (Great Britain): annual average daily flow (AADF) per count point
and direction, split by vehicle type, for every motorway and A road in England, Scotland and Wales.

Download (Open Government Licence v3.0, no key):
  https://storage.googleapis.com/dft-statistics/road-traffic/downloads/data-gov-uk/dft_traffic_counts_aadf_by_direction.zip
Attribution: "Contains public sector information licensed under the Open Government Licence v3.0 (DfT road traffic
statistics)".

Each count point sits on a link between two junctions (link_length_km). Motorway points are mostly automatic counter
sites ('Counted'); the rest are 'Estimated' from an earlier count on the link grown by regional trends. Vehicle classes:
cars and taxis, LGVs (vans), buses and coaches, rigid HGVs (2, 3, 4+ axles) and articulated HGVs (3-4, 5, 6+ axles):
the articulated ones are the semis.
"""
import csv
import io
import os
import zipfile

from .common import NetError, http_get

URL = ('https://storage.googleapis.com/dft-statistics/road-traffic/downloads/data-gov-uk/'
       'dft_traffic_counts_aadf_by_direction.zip')
DIR_BEARING = {'N': 0, 'E': 90, 'S': 180, 'W': 270}
# road_category: TM trunk motorway, PM principal motorway, TA trunk A road, PA principal A road
CATEGORIES = ('TM', 'PM', 'TA', 'PA')
ARTIC = ('HGVs_3_or_4_articulated_axle', 'HGVs_5_articulated_axle', 'HGVs_6_articulated_axle')
RIGID = ('HGVs_2_rigid_axle', 'HGVs_3_rigid_axle', 'HGVs_4_or_more_rigid_axle')


def download(cache_dir):
    path = os.path.join(cache_dir, os.path.basename(URL))
    if not os.path.exists(path):
        print('  DfT: downloading AADF by direction (~30 MB)...')
        body = http_get(URL, timeout=600)
        os.makedirs(cache_dir, exist_ok=True)
        with open(path, 'wb') as f:
            f.write(body)
    return path


def _rows(path):
    if path.endswith('.zip'):
        with zipfile.ZipFile(path) as z:
            name = next(n for n in z.namelist() if n.endswith('.csv'))
            with z.open(name) as f:
                yield from csv.DictReader(io.TextIOWrapper(f, encoding='utf-8-sig'))
    else:
        with open(path, encoding='utf-8-sig') as f:
            yield from csv.DictReader(f)


def norm_ref(r):
    return str(r or '').replace(' ', '').upper()


def _f(v):
    try:
        return float(v)
    except (TypeError, ValueError):
        return 0.0


def read_points(path, categories=CATEGORIES, max_age=6):
    """The newest year of every count point and direction on the given road categories -> list of dicts:
    id, road, cat, dir, bearing (None for 'C' = both directions together), lat, lon, link_km, year, counted, aadf (this
    direction, or both for 'C'), cars, lgv, bus, rigid, artic, truck_pct, semi_pct, both (True for 'C')."""
    newest = {}
    years = set()
    for r in _rows(path):
        if r.get('road_category') not in categories:
            continue
        try:
            yr = int(r['year'])
        except (KeyError, ValueError):
            continue
        years.add(yr)
        k = (r['count_point_id'], r['direction_of_travel'])
        if k not in newest or yr > newest[k][0]:
            newest[k] = (yr, r)
    if not newest:
        raise NetError(f'no count points on {categories} in {path}')
    last = max(years)
    out = []
    for (cp, d), (yr, r) in newest.items():
        if yr < last - max_age:
            continue
        allmv = _f(r['all_motor_vehicles'])
        if allmv <= 0:
            continue
        artic = sum(_f(r[c]) for c in ARTIC)
        rigid = sum(_f(r[c]) for c in RIGID)
        out.append(dict(
            id=cp, road=norm_ref(r['road_name']), cat=r['road_category'], dir=d, bearing=DIR_BEARING.get(d),
            lat=_f(r['latitude']), lon=_f(r['longitude']), link_km=_f(r['link_length_km']), year=yr,
            counted=r.get('estimation_method') == 'Counted', method=r.get('estimation_method_detailed') or '',
            aadf=allmv, cars=_f(r['cars_and_taxis']), lgv=_f(r['LGVs']), bus=_f(r['buses_and_coaches']),
            rigid=rigid, artic=artic, truck_pct=round(100 * (rigid + artic) / allmv, 1),
            semi_pct=round(100 * artic / allmv, 1), both=d == 'C', region=r.get('region_name')))
    print(f'  DfT: {len(out)} count point directions on {"/".join(categories)} (newest year {last})')
    return out
