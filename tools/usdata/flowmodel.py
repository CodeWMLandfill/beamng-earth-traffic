"""Flow model: predicted AADT and semi share for road with no counts (tier 4), instead of "lanes x a typical volume".

A gradient-boosted tree model (tools/usdata/flowmodel.json) trained on FHWA HPMS 2024 AADT for every US interstate,
freeway and principal arterial (3.5 million sections, Iowa left out), with features anyone can compute from open
world-wide data, so it also works outside the US:

  road        lanes per direction, motorway or not, route number class (interstate/national, US/state, major
              x0/x5 route, three-digit spur)                                                      from OSM
  people      population in squares of 1, 3, 10, 30, 100 and 300 km half-width               Meta HRSL (30 m)
  corridor    population 40 km and 120 km ahead of and behind the road (min and sum)          Meta HRSL
  cities      distance to the nearest dense core, metro over 1M and metro over 4M             Meta HRSL
  activity    shops, offices and other places within 1, 3, 10 and 30 km                       Overture places
  network     km of motorway within 3, 15, 50 km, km of ramps within 1.5 and 5 km,
              other motorway routes within 2 km                                               OSM (the build's chains)

Validation (held-out states, docs/FLOW_MODEL.md): median error 30 % on freeways against 169 % for lanes x 40000.
Training and evaluation scripts: tools/flowmodel/.

Needs numpy, scipy, rasterio and pyarrow (pip install numpy scipy rasterio pyarrow). Without them, or offline,
build_us.py keeps the old OSM default and says so.
"""
import json
import math
import os
import re

HERE = os.path.dirname(os.path.abspath(__file__))
MODEL_PATH = os.path.join(HERE, 'flowmodel.json')
RES = 32 / 3600.0                      # grid cell: 32 arc seconds (~1 km), the HRSL overview level used in training
HRSL = 'https://dataforgood-fb-data.s3.amazonaws.com/hrsl-cogs/hrsl_general/'
OVERTURE = 'overturemaps-us-west-2/release/2026-11-18.0/theme=places/type=place/'
# OSM chains are one-way carriageways (two per motorway); HPMS inventories one direction of a divided road
FWY_SCALE = 0.5
# km of HPMS ramp sections per OSM ramp (on or off) on a chain; fitted on Washington (tools/flowmodel/calibrate.py)
RAMP_KM = 0.55
# people per Overture building where HRSL has no tiles; HRSL / Overture buildings over Washington, 3-100 km boxes:
# 1.9-2.0 (log correlation 0.96-0.98). Over eastern Australia it gives 20 M people, about right.
PEOPLE_PER_BUILDING = 1.9
R_EARTH_KM = 6371.0


class Unavailable(Exception):
    """The model can't run here (missing package, no network); the caller falls back to the old default."""


def load(path=MODEL_PATH):
    with open(path, encoding='utf-8') as f:
        return json.load(f)


def eval_trees(model, x):
    """model: {'features': [...], 'trees': [[feat, thr, left, right, missing, value], ...]}; x: list of floats
    (nan for unknown). Same result as LightGBM's predict for the exported model."""
    s = 0.0
    for feat, thr, left, right, miss, val in model['trees']:
        i = 0
        while feat[i] >= 0:
            v = x[feat[i]]
            if v != v:
                go_left = (0.0 <= thr[i]) if miss[i] == 2 else miss[i] == 1
            else:
                go_left = v <= thr[i]
            i = left[i] if go_left else right[i]
        s += val[i]
    return s


# ------------------------------------------------------------------ road attributes from OSM tags
def ref_class(ref, motorway=True):
    """Route number -> (type, number) in the training's terms: 0 interstate-like, 1 US/national road, 2 state road,
    3 other. US: 'I 5' 0, 'US 395' 1, 'SR 520' / 'WA 520' 2. Elsewhere a motorway number (M1, A7 in Germany, E40,
    M23 in Australia) is 0; on other roads A/N/E routes are national (1) and B and the rest state-like (2)."""
    r = (ref or '').split(';')[0].strip().upper()
    m = re.search(r'(\d+)', r)
    num = float(m.group(1)) if m else None
    if num is None:
        return 3, None
    if re.match(r'^I[\s-]?\d', r) or re.match(r'^M[\s-]?\d', r):
        return 0, num
    if re.match(r'^US[\s-]?\d', r):
        return 1, num
    if re.match(r'^[ANE][\s-]?\d', r):
        return (0 if motorway else 1), num
    return 2, num


def road_features(lanes_dir, motorway, ref):
    t, num = ref_class(ref, motorway)
    nan = float('nan')
    us_i = re.match(r'^I[\s-]?\d', (ref or '').strip().upper()) is not None
    # major: US interstates ending in 0 or 5 (I-5, I-80, I-95); elsewhere one- or two-digit motorway numbers < 10
    return {
        'lanes_dir': float(min(8, max(1, lanes_dir or 2))),
        'access_full': 1.0 if motorway else 0.0,
        'ref_type': float(t),
        'ref_digits': math.floor(math.log10(max(1.0, num))) + 1 if num else nan,
        'ref_major': 1.0 if t == 0 and num is not None and (num < 100 and num % 5 == 0 if us_i else num < 10) else 0.0,
        'ref_spur': 1.0 if t == 0 and num is not None and num >= 100 else 0.0,
    }


# ------------------------------------------------------------------ gridded context (numpy from here on)
def _np():
    try:
        import numpy as np
        return np
    except ImportError as e:
        raise Unavailable('numpy is not installed (pip install numpy scipy rasterio pyarrow)') from e


class Grid:
    """A lat/lon grid of 32" cells with a summed-area table: box sums in O(1)."""

    def __init__(self, a, lon0, lat1):
        np = _np()
        self.a, self.lon0, self.lat1 = a, lon0, lat1
        self.S = np.zeros((a.shape[0] + 1, a.shape[1] + 1))
        self.S[1:, 1:] = a.cumsum(0).cumsum(1)

    def box(self, lon, lat, rkm):
        """Sum within a square of half-width rkm around each point (same arithmetic as the training)."""
        np = _np()
        H, W = self.a.shape
        r = (self.lat1 - lat) / RES
        c = (lon - self.lon0) / RES
        hr = rkm / (111.32 * RES)
        hc = hr / np.cos(np.radians(lat))
        r0 = np.clip(np.round(r - hr), 0, H).astype(int)
        r1 = np.clip(np.round(r + hr), 0, H).astype(int)
        c0 = np.clip(np.round(c - hc), 0, W).astype(int)
        c1 = np.clip(np.round(c + hc), 0, W).astype(int)
        S = self.S
        v = S[r1, c1] - S[r0, c1] - S[r1, c0] + S[r0, c0]
        area_true = (2 * hr) * (2 * hc)
        area = np.maximum((r1 - r0) * (c1 - c0), 1)
        return v * np.minimum(area_true / area, 4)

    def centres(self, mask):
        np = _np()
        rr, cc = np.nonzero(mask)
        return self.lon0 + (cc + 0.5) * RES, self.lat1 - (rr + 0.5) * RES

    @classmethod
    def empty(cls, bb):
        np = _np()
        lon0, lat0, lon1, lat1 = bb
        H = int(math.ceil((lat1 - lat0) / RES))
        W = int(math.ceil((lon1 - lon0) / RES))
        g = cls.__new__(cls)
        g.a, g.lon0, g.lat1 = np.zeros((H, W)), lon0, lat1
        return g

    def add_points(self, lon, lat, w):
        np = _np()
        H, W = self.a.shape
        r = ((self.lat1 - lat) / RES).astype(int)
        c = ((lon - self.lon0) / RES).astype(int)
        k = (r >= 0) & (r < H) & (c >= 0) & (c < W)
        np.add.at(self.a, (r[k], c[k]), w[k])

    def finish(self):
        self.__init__(self.a, self.lon0, self.lat1)
        return self


def _xyz(lon, lat):
    np = _np()
    lo, la = np.radians(lon), np.radians(lat)
    return np.c_[np.cos(la) * np.cos(lo), np.cos(la) * np.sin(lo), np.sin(la)] * R_EARTH_KM


def fetch_population(bb, cache_dir=None):
    """Meta HRSL people per 32" cell over bb = (lon0, lat0, lon1, lat1), from the public COGs' 1/32 overviews (which
    hold sums). Cached as .npz. CC BY 4.0, Meta / CIESIN."""
    np = _np()
    key = 'pop_%.2f_%.2f_%.2f_%.2f.npz' % bb
    cache = os.path.join(cache_dir, key) if cache_dir else None
    if cache and os.path.exists(cache):
        z = np.load(cache)
        return Grid(z['a'], float(z['lon0']), float(z['lat1']))
    try:
        import rasterio
    except ImportError as e:
        raise Unavailable('rasterio is not installed (pip install rasterio)') from e
    from .common import http_get
    vrt = http_get(HRSL + 'hrsl_general-latest.vrt').decode('utf-8')
    srcs = sorted(set(re.findall(r'relativeToVRT="1">([^<]+)<', vrt)))
    g = Grid.empty(bb)
    H, W = g.a.shape
    F = 32
    with rasterio.Env(GDAL_DISABLE_READDIR_ON_OPEN='EMPTY_DIR'):
        for s in srcs:
            # the file name gives the tile's south-west corner; tiles span at most 10 degrees
            m = re.search(r'lat_(-?\d+)_lon_(-?\d+)', s)
            la, lo = int(m.group(1)), int(m.group(2))
            if lo > bb[2] or lo + 10 < bb[0] or la > bb[3] or la + 10 < bb[1]:
                continue
            with rasterio.open('/vsicurl/' + HRSL + s) as d:
                b = d.bounds
                if b.right < bb[0] or b.left > bb[2] or b.top < bb[1] or b.bottom > bb[3]:
                    continue
                a = np.nan_to_num(d.read(1, out_shape=(d.height // F, d.width // F))).astype(np.float64)
            h, w = a.shape
            lons = b.left + (np.arange(w) + 0.5) * (b.right - b.left) / w
            lats = b.top - (np.arange(h) + 0.5) * (b.top - b.bottom) / h
            ci = ((lons - bb[0]) / RES).astype(int)
            ri = ((bb[3] - lats) / RES).astype(int)
            okc, okr = (ci >= 0) & (ci < W), (ri >= 0) & (ri < H)
            if okc.any() and okr.any():
                np.add.at(g.a, (ri[okr][:, None], ci[okc][None, :]), a[np.ix_(okr, okc)])
    if cache:
        os.makedirs(cache_dir, exist_ok=True)
        np.savez_compressed(cache, a=g.a.astype(np.float32), lon0=g.lon0, lat1=g.lat1)
    return g.finish()


def fetch_places(bb, cache_dir=None):
    """Overture places (confidence > 0.5) per 32" cell over bb, read straight from the public S3 bucket (only the
    row groups whose bbox statistics overlap). CDLA Permissive 2.0 / ODbL (Overture)."""
    return _overture_counts(OVERTURE, bb, cache_dir, 'places', True)


def fetch_buildings(bb, cache_dir=None):
    """Overture buildings per 32" cell over bb (ODbL / CDLA). Stand-in for population where HRSL has no tiles
    (Australia among others): HRSL itself spreads census counts over detected buildings."""
    return _overture_counts(OVERTURE.replace('theme=places/type=place', 'theme=buildings/type=building'), bb,
                            cache_dir, 'buildings', False)


def _overture_counts(base, bb, cache_dir, name, conf_filter):
    np = _np()
    key = name + '_%.2f_%.2f_%.2f_%.2f.npz' % bb
    cache = os.path.join(cache_dir, key) if cache_dir else None
    if cache and os.path.exists(cache):
        z = np.load(cache)
        return Grid(z['a'], float(z['lon0']), float(z['lat1']))
    try:
        import pyarrow.fs as pfs
        import pyarrow.parquet as pq
    except ImportError as e:
        raise Unavailable('pyarrow is not installed (pip install pyarrow)') from e
    fs = pfs.S3FileSystem(anonymous=True, region='us-west-2')
    files = [f.path for f in fs.get_file_info(pfs.FileSelector(base)) if f.path.endswith('.parquet')]
    g = Grid.empty(bb)
    for f in files:
        pf = pq.ParquetFile(f, filesystem=fs)
        for rg in range(pf.num_row_groups):
            md = pf.metadata.row_group(rg)
            keep = True
            for ci in range(md.num_columns):
                c = md.column(ci)
                st = c.statistics
                if st is None or not st.has_min_max:
                    continue
                if c.path_in_schema == 'bbox.xmin' and (st.max < bb[0] or st.min > bb[2]):
                    keep = False
                if c.path_in_schema == 'bbox.ymin' and (st.max < bb[1] or st.min > bb[3]):
                    keep = False
            if not keep:
                continue
            tb = pf.read_row_group(rg, columns=['bbox', 'confidence'] if conf_filter else ['bbox'])
            box = tb['bbox'].combine_chunks()
            x = box.field('xmin').to_numpy()
            y = box.field('ymin').to_numpy()
            k = (x >= bb[0]) & (x < bb[2]) & (y >= bb[1]) & (y < bb[3])
            if conf_filter:
                k &= tb['confidence'].to_numpy(zero_copy_only=False) > 0.5
            g.add_points(x[k], y[k], np.ones(int(k.sum())))
    if cache:
        os.makedirs(cache_dir, exist_ok=True)
        np.savez_compressed(cache, a=g.a.astype(np.float32), lon0=g.lon0, lat1=g.lat1)
    return g.finish()


class Context:
    """Population, places and the motorway network around a set of chains: everything the features need."""

    def __init__(self, chains, pop, places, motorway=lambda c: True):
        np = _np()
        try:
            from scipy.spatial import cKDTree
        except ImportError as e:
            raise Unavailable('scipy is not installed (pip install scipy)') from e
        self.pop, self.places, self.KD = pop, places, cKDTree
        lon, lat, km, refs, rlon, rlat = [], [], [], [], [], []
        for c in chains:
            pts, s = c['points'], c['s']
            ref = (c.get('ref') or c.get('name') or '').split(';')[0].strip()
            mw = motorway(c)
            for k in range(1, len(pts)):
                lat.append((pts[k][0] + pts[k - 1][0]) / 2)
                lon.append((pts[k][1] + pts[k - 1][1]) / 2)
                km.append((s[k] - s[k - 1]) / 1000.0 if mw else 0.0)
                refs.append(ref)
            for r in c.get('ramps', []):
                k = min(len(s) - 1, max(1, _bisect(s, r['s_m'])))
                rlat.append(pts[k][0])
                rlon.append(pts[k][1])
        lon, lat, km = np.array(lon), np.array(lat), np.array(km)
        bb = (pop.lon0, pop.lat1 - pop.a.shape[0] * RES, pop.lon0 + pop.a.shape[1] * RES, pop.lat1)
        self.fwy = Grid.empty(bb)
        self.fwy.add_points(lon, lat, km * FWY_SCALE)
        self.fwy.finish()
        self.ramp = Grid.empty(bb)
        if rlon:
            self.ramp.add_points(np.array(rlon), np.array(rlat), np.full(len(rlon), RAMP_KM))
        self.ramp.finish()
        self.ref_pts = cKDTree(_xyz(lon, lat))
        self.refs = np.array(refs, dtype=object)
        # city cells, as in training: dense cores >= 3000 people/km2; metros: such cells with >= 1M (4M) within 25 km
        a = pop.a
        H, W = a.shape
        lat_r = pop.lat1 - (np.arange(H) + 0.5) * RES
        area = (RES * 111.32) ** 2 * np.cos(np.radians(lat_r))[:, None]
        core = a / area >= 3000
        clon, clat = pop.centres(core)
        pb = pop.box(clon, clat, 25)
        self.cities = {}
        for name, need in (('core', 0), ('metro', 1.0e6), ('bigmetro', 4.0e6)):
            k = pb >= need
            self.cities[name] = cKDTree(_xyz(clon[k], clat[k])) if k.any() else None

    def features(self, lon, lat, hdg, road):
        """lon, lat, hdg (radians, east = 0, north = pi/2): arrays; road: list of road_features dicts.
        Returns a list of feature dicts."""
        np = _np()
        lon, lat, hdg = np.asarray(lon, float), np.asarray(lat, float), np.asarray(hdg, float)
        f = {}
        for r in (1, 3, 10, 30, 100, 300):
            f['pop%d' % r] = np.log1p(self.pop.box(lon, lat, r))
        for D, rb in ((40, 20), (120, 40)):
            dx = D * np.cos(hdg) / (111.32 * np.cos(np.radians(lat)))
            dy = D * np.sin(hdg) / 111.32
            p1 = self.pop.box(lon + dx, lat + dy, rb)
            p2 = self.pop.box(lon - dx, lat - dy, rb)
            f['corr%d_min' % D] = np.log1p(np.minimum(p1, p2))
            f['corr%d_sum' % D] = np.log1p(p1 + p2)
        X = _xyz(lon, lat)
        for name, t in self.cities.items():
            f['d_' + name] = np.log1p(t.query(X)[0]) if t is not None else np.full(len(lon), np.log1p(1000.0))
        for r in (3, 15, 50):
            f['fwy_km%d' % r] = np.log1p(self.fwy.box(lon, lat, r))
        for r in (1.5, 5):
            f['ramp_km%s' % r] = np.log1p(self.ramp.box(lon, lat, r))
        own = [rd.get('_ref', '') for rd in road]
        near = self.ref_pts.query_ball_point(X, 2 * R_EARTH_KM * math.sin(2.0 / (2 * R_EARTH_KM)))
        f['routes2'] = np.array([len({x for x in self.refs[i] if x} - {own[k]}) for k, i in enumerate(near)], float)
        for r in (1, 3, 10, 30):
            f['poi%d' % r] = np.log1p(self.places.box(lon, lat, r))
        out = []
        for k in range(len(lon)):
            d = {n: float(v[k]) for n, v in f.items()}
            d.update({n: v for n, v in road[k].items() if not n.startswith('_')})
            out.append(d)
        return out


def chain_is_motorway(c):
    """A built chain is motorway (vs trunk): its data runs' class (1) by length, else a motorway-style ref
    (M1, A1(M), I 5), else what the build said (fclass <= 2 means motorway-only build)."""
    runs = (c.get('data') or {}).get('runs') or []
    infos = (c.get('data') or {}).get('infos') or []
    w = {}
    for s0, s1, i in runs:
        fc = infos[i].get('fclass') if i < len(infos) else None
        if fc is not None:
            w[fc] = w.get(fc, 0) + (s1 - s0)
    if w:
        # US packs carry HPMS functional class (1 interstate, 2 other freeway); country packs 1 motorway, 2 trunk
        from .common import STATES
        top = 2 if c.get('state') in STATES else 1
        return max(w, key=w.get) <= top
    ref = (c.get('ref') or '').upper()
    if re.match(r'^(I|M)[\s-]?\d', ref) or '(M)' in ref:
        return True
    return (c.get('fclass') or 2) <= 2 and not ref


def _bisect(s, x):
    lo, hi = 0, len(s)
    while lo < hi:
        mid = (lo + hi) // 2
        if s[mid] < x:
            lo = mid + 1
        else:
            hi = mid
    return lo


class FlowModel:
    """Predicts two-way AADT, semi share and urban/rural for points on the build's chains."""

    def __init__(self, chains, cache_dir=None, model=None, motorway=lambda c: True, log=print):
        self.m = model or load()
        if not chains:
            raise Unavailable('no chains')
        lat = [p[0] for c in chains for p in c['points']]
        lon = [p[1] for c in chains for p in c['points']]
        # margin: the widest feature looks 300 km around and 120 + 40 km along the road
        mlat = 4.0
        mlon = 4.0 / max(0.2, math.cos(math.radians(max(abs(min(lat)), abs(max(lat))))))
        bb = (round(min(lon) - mlon, 2), round(max(-89.0, min(lat) - mlat), 2), round(max(lon) + mlon, 2),
              round(min(89.0, max(lat) + mlat), 2))
        log(f'  flow model: population grid {bb} (Meta HRSL)')
        try:
            pop = fetch_population(bb, cache_dir)
            np = _np()
            if pop.box(np.array(lon[::50]), np.array(lat[::50]), 30).mean() < 1000:
                log('  flow model: no HRSL population here; using Overture buildings x %.1f people instead '
                    '(a few minutes)' % PEOPLE_PER_BUILDING)
                b = fetch_buildings(bb, cache_dir)
                pop = Grid(b.a * PEOPLE_PER_BUILDING, b.lon0, b.lat1)
            pb = (round(min(lon) - 0.5, 2), round(min(lat) - 0.4, 2), round(max(lon) + 0.5, 2), round(max(lat) + 0.4, 2))
            log('  flow model: places (Overture, a few minutes the first time)')
            places = fetch_places(pb, cache_dir)
            # places grid in the population grid's frame, so both share one box() geometry
            pg = Grid.empty(bb)
            plon, plat = places.centres(places.a > 0)
            pg.add_points(plon, plat, places.a[places.a > 0])
            places = pg.finish()
        except Unavailable:
            raise
        except Exception as e:  # network trouble: fall back, never stop the build
            raise Unavailable(f'{type(e).__name__}: {e}') from e
        self.ctx = Context(chains, pop, places, motorway)
        self.urban_cut = self.m.get('urban_pop3_log1p', 7.9)

    def predict(self, lon, lat, hdg, road):
        """Lists of points -> list of dict(aadt, semi, urban)."""
        feats = self.ctx.features(lon, lat, hdg, road)
        names_a = self.m['aadt']['features']
        names_s = self.m['semi_share']['features']
        out = []
        for f in feats:
            a = math.exp(eval_trees(self.m['aadt'], [f.get(n, float('nan')) for n in names_a]))
            s = eval_trees(self.m['semi_share'], [f.get(n, float('nan')) for n in names_s])
            out.append(dict(aadt=a, semi=min(0.6, max(0.0, s)), urban=f['pop3'] >= self.urban_cut))
        return out
