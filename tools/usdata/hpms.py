"""FHWA HPMS road sections: AADT, lanes, functional class, facility type, data year, for every interstate and freeway.

Sources (public domain, US government work):
  * the national "HPMS Spatial All Sections" GeoJSON on data.transportation.gov, queried per state through the
    dataset's API (download_state below), or
  * a file you downloaded yourself: GeoJSON, or an ESRI shapefile (.shp with its .dbf, or the .zip holding them) in
    WGS84 lat/lon. Older state shapefiles from FHWA's HPMS public release pages work too.

Every record becomes a plain dict (see normalise). Field names differ between years and formats (shapefiles cut
them to 10 letters), so each value is looked up under several names.
"""
import io
import json
import os
import struct
import urllib.parse
import zipfile

from .common import FIPS_TO_STATE, STATES, NetError, bbox, http_json

# data.transportation.gov dataset ids of "HPMS Spatial All Sections" by year (add newer years here)
DATASETS = {2024: '42um-tgh5'}
API = 'https://data.transportation.gov/resource/{id}.geojson'

ALIASES = {
    'f_system': ('f_system', 'fsystem', 'func_class', 'functional_class'),
    'aadt': ('aadt', 'aadt_vn', 'aadt_value'),
    'aadt_d': ('aadt_d', 'aadt_year', 'aadt_date'),
    'year': ('year_record', 'year_recor', 'data_year', 'year'),
    'facility': ('facility_type', 'facility_t', 'facility'),
    'lanes': ('through_lanes', 'through_la', 'thru_lanes'),
    'dir_lanes': ('dir_through_lanes', 'dir_throug', 'dir_thru_lanes'),
    'urban': ('urban_id', 'urban_code', 'urban_cod'),
    'speed': ('speed_limit', 'speed_limi', 'speed_lim'),
    'route_number': ('route_number', 'route_numb', 'routenumber'),
    'route_id': ('route_id', 'routeid'),
    'route_signing': ('route_signing', 'route_sign'),
    'dir_factor': ('dir_factor', 'dir_facto'),
    'k_factor': ('k_factor',),
    'su': ('aadt_single_unit', 'aadt_singl'),
    'comb': ('aadt_combination', 'aadt_combi'),
    'state': ('stateid', 'state_code', 'state_cod', 'statefp'),
}


def _num(v):
    if v is None:
        return None
    if isinstance(v, (int, float)):
        return float(v)
    try:
        return float(str(v).strip())
    except ValueError:
        return None


def _year(v):
    if v is None:
        return None
    if isinstance(v, (int, float)):
        return int(v) if 1950 < v < 2100 else None
    s = str(v)
    for i in range(len(s) - 3):
        if s[i:i + 4].isdigit():
            y = int(s[i:i + 4])
            if 1950 < y < 2100:
                return y
    return None


def _get(props, key):
    for name in ALIASES[key]:
        if name in props and props[name] not in (None, ''):
            return props[name]
    return None


def normalise(props, parts):
    """props: attribute dict (any key case); parts: list of [(lat, lon), ...] lines. Returns a section dict or None."""
    p = {str(k).lower(): v for k, v in props.items()}
    parts = [pt for pt in parts if len(pt) >= 2]
    if not parts:
        return None
    fs = _num(_get(p, 'f_system'))
    aadt = _num(_get(p, 'aadt'))
    urban = _num(_get(p, 'urban'))
    su, comb = _num(_get(p, 'su')), _num(_get(p, 'comb'))
    year = _year(_get(p, 'year'))
    route = _get(p, 'route_number') or _get(p, 'route_id')
    st = _num(_get(p, 'state'))
    allpts = [q for pt in parts for q in pt]
    return dict(
        parts=parts, bbox=bbox(allpts),
        f_system=int(fs) if fs else None,
        aadt=aadt if aadt and aadt > 0 else None,
        aadt_year=_year(_get(p, 'aadt_d')) or year,
        year=year,
        facility=int(_num(_get(p, 'facility')) or 0) or None,
        lanes=int(_num(_get(p, 'lanes')) or 0) or None,
        dir_lanes=int(_num(_get(p, 'dir_lanes')) or 0) or None,
        urban=None if urban is None else urban < 99999,
        speed_mph=_num(_get(p, 'speed')),
        route=str(route).strip() if route is not None else None,
        dir_factor=_num(_get(p, 'dir_factor')),
        k_factor=_num(_get(p, 'k_factor')),
        truck_pct=round(100 * ((su or 0) + (comb or 0)) / aadt, 1) if aadt and (su or comb) else None,
        semi_pct=round(100 * comb / aadt, 1) if aadt and comb else None,
        state=FIPS_TO_STATE.get(int(st)) if st else None,
    )


# ------------------------------------------------------------------ GeoJSON
def _geojson_parts(geom):
    if not geom:
        return []
    t = geom.get('type')
    if t == 'LineString':
        lines = [geom['coordinates']]
    elif t == 'MultiLineString':
        lines = geom['coordinates']
    else:
        return []
    return [[(c[1], c[0]) for c in line] for line in lines]


def read_geojson(data):
    out = []
    for ft in data.get('features', []):
        r = normalise(ft.get('properties') or {}, _geojson_parts(ft.get('geometry')))
        if r:
            out.append(r)
    return out


# ------------------------------------------------------------------ shapefile (polyline) + dbf, no dependencies
def read_dbf(buf):
    nrec = struct.unpack('<I', buf[4:8])[0]
    hlen, rlen = struct.unpack('<HH', buf[8:12])
    fields, off = [], 32
    while off < hlen - 1 and buf[off] != 0x0D:
        name = buf[off:off + 11].split(b'\0')[0].decode('latin-1').strip()
        ftype = chr(buf[off + 11])
        flen = buf[off + 16]
        fields.append((name, ftype, flen))
        off += 32
    rows = []
    for i in range(nrec):
        rec = buf[hlen + i * rlen: hlen + (i + 1) * rlen]
        if not rec or rec[0:1] == b'*':
            rows.append(None)
            continue
        pos, row = 1, {}
        for name, ftype, flen in fields:
            raw = rec[pos:pos + flen].decode('latin-1').strip()
            pos += flen
            if ftype in 'NF':
                try:
                    row[name] = float(raw) if raw else None
                except ValueError:
                    row[name] = None
            else:
                row[name] = raw
        rows.append(row)
    return rows


def read_shp(buf):
    """Polyline shapes (types 3, 13, 23) as lists of parts of (x, y); None for null shapes."""
    out, off = [], 100
    while off + 8 <= len(buf):
        clen = struct.unpack('>i', buf[off + 4:off + 8])[0] * 2
        rec = buf[off + 8: off + 8 + clen]
        off += 8 + clen
        stype = struct.unpack('<i', rec[0:4])[0] if len(rec) >= 4 else 0
        if stype not in (3, 13, 23):
            out.append(None)
            continue
        nparts, npts = struct.unpack('<ii', rec[36:44])
        parts = list(struct.unpack('<%di' % nparts, rec[44:44 + 4 * nparts]))
        p0 = 44 + 4 * nparts
        xy = struct.unpack('<%dd' % (2 * npts), rec[p0:p0 + 16 * npts])
        pts = [(xy[2 * k], xy[2 * k + 1]) for k in range(npts)]
        parts.append(npts)
        out.append([pts[parts[k]:parts[k + 1]] for k in range(nparts)])
    return out


def read_shapefile(path):
    """path: .shp (with .dbf and .prj beside it) or a .zip holding one shapefile."""
    if path.lower().endswith('.zip'):
        with zipfile.ZipFile(path) as z:
            names = z.namelist()
            shp = [n for n in names if n.lower().endswith('.shp')]
            if not shp:
                raise ValueError(f'{path}: no .shp inside')
            base = shp[0][:-4]
            get = {ext: next((n for n in names if n.lower() == (base + ext).lower()), None) for ext in ('.shp', '.dbf', '.prj')}
            shp_b, dbf_b = z.read(get['.shp']), z.read(get['.dbf'])
            prj = z.read(get['.prj']).decode('latin-1') if get['.prj'] else ''
    else:
        base = path[:-4]
        with open(path, 'rb') as f:
            shp_b = f.read()
        with open(base + '.dbf', 'rb') as f:
            dbf_b = f.read()
        prj = ''
        if os.path.exists(base + '.prj'):
            with open(base + '.prj', encoding='latin-1') as f:
                prj = f.read()
    if prj and not prj.strip().upper().startswith('GEOGCS'):
        raise ValueError(f'{path}: the shapefile is in a projected coordinate system ({prj[:60]}...). Convert it to '
                         f'WGS84 lat/lon first, e.g. ogr2ogr -t_srs EPSG:4326 out.geojson {os.path.basename(path)}')
    shapes, rows = read_shp(shp_b), read_dbf(dbf_b)
    out = []
    for parts, row in zip(shapes, rows):
        if parts and row:
            r = normalise(row, [[(y, x) for x, y in part] for part in parts])
            if r:
                out.append(r)
    return out


def read_file(path):
    low = path.lower()
    if low.endswith(('.geojson', '.json')):
        with open(path, encoding='utf-8-sig') as f:
            return read_geojson(json.load(f))
    if low.endswith(('.shp', '.zip')):
        return read_shapefile(path)
    raise ValueError(f'{path}: use a .geojson, .json, .shp or .zip (shapefile) file')


# ------------------------------------------------------------------ download through the dataset's API
def download_state(state, classes, year=2024, cache_dir=None, page=20000):
    """Every section of the state's chosen functional classes from data.transportation.gov, cached as GeoJSON."""
    ds = DATASETS.get(year)
    if not ds:
        raise NetError(f'no HPMS dataset id known for {year} (known: {sorted(DATASETS)}); use --hpms with a file')
    cache = os.path.join(cache_dir, f'hpms_{year}_{state}.geojson') if cache_dir else None
    if cache and os.path.exists(cache):
        print(f'  HPMS {state}: using {cache}')
        with open(cache, encoding='utf-8') as f:
            return read_geojson(json.load(f))
    fips = STATES[state][0]
    where = f"stateid={fips} AND f_system in({','.join(str(c) for c in classes)})"
    feats, off = [], 0
    while True:
        q = urllib.parse.urlencode({'$where': where, '$limit': page, '$offset': off, '$order': ':id'})
        url = API.format(id=ds) + '?' + q
        print(f'  HPMS {state}: sections {off}..{off + page}')
        d = http_json(url, timeout=600)
        got = d.get('features', [])
        feats.extend(got)
        if len(got) < page:
            break
        off += page
    data = dict(type='FeatureCollection', features=feats)
    if cache:
        os.makedirs(cache_dir, exist_ok=True)
        with io.open(cache, 'w', encoding='utf-8') as f:
            json.dump(data, f)
    return read_geojson(data)
