"""Geometry helpers (local metres around a point), downloads with retries, and a coarse lat/lon grid index."""
import json
import math
import time
import urllib.error
import urllib.request

R_EARTH = 6378137.0
UA = {'User-Agent': 'hwTraffic-us-builder/1.0'}

# FIPS state codes (HPMS state_code, TMAS SFIPS) and the state's name as OSM spells it (ISO3166-2 is US-<code>)
STATES = {
    'AL': (1, 'Alabama'), 'AK': (2, 'Alaska'), 'AZ': (4, 'Arizona'), 'AR': (5, 'Arkansas'), 'CA': (6, 'California'),
    'CO': (8, 'Colorado'), 'CT': (9, 'Connecticut'), 'DE': (10, 'Delaware'), 'DC': (11, 'District of Columbia'),
    'FL': (12, 'Florida'), 'GA': (13, 'Georgia'), 'HI': (15, 'Hawaii'), 'ID': (16, 'Idaho'), 'IL': (17, 'Illinois'),
    'IN': (18, 'Indiana'), 'IA': (19, 'Iowa'), 'KS': (20, 'Kansas'), 'KY': (21, 'Kentucky'), 'LA': (22, 'Louisiana'),
    'ME': (23, 'Maine'), 'MD': (24, 'Maryland'), 'MA': (25, 'Massachusetts'), 'MI': (26, 'Michigan'),
    'MN': (27, 'Minnesota'), 'MS': (28, 'Mississippi'), 'MO': (29, 'Missouri'), 'MT': (30, 'Montana'),
    'NE': (31, 'Nebraska'), 'NV': (32, 'Nevada'), 'NH': (33, 'New Hampshire'), 'NJ': (34, 'New Jersey'),
    'NM': (35, 'New Mexico'), 'NY': (36, 'New York'), 'NC': (37, 'North Carolina'), 'ND': (38, 'North Dakota'),
    'OH': (39, 'Ohio'), 'OK': (40, 'Oklahoma'), 'OR': (41, 'Oregon'), 'PA': (42, 'Pennsylvania'),
    'RI': (44, 'Rhode Island'), 'SC': (45, 'South Carolina'), 'SD': (46, 'South Dakota'), 'TN': (47, 'Tennessee'),
    'TX': (48, 'Texas'), 'UT': (49, 'Utah'), 'VT': (50, 'Vermont'), 'VA': (51, 'Virginia'), 'WA': (53, 'Washington'),
    'WV': (54, 'West Virginia'), 'WI': (55, 'Wisconsin'), 'WY': (56, 'Wyoming'),
}
FIPS_TO_STATE = {v[0]: k for k, v in STATES.items()}


class NetError(Exception):
    """A download that failed after all retries; the command prints it without a traceback."""


def short_err(e):
    if isinstance(e, urllib.error.HTTPError):
        return f'HTTP {e.code} {e.reason}'
    if isinstance(e, urllib.error.URLError):
        return f'network error: {e.reason}'
    return f'{type(e).__name__}: {e}'


def http_get(url, data=None, tries=3, timeout=300, backoff=(5, 20, 60)):
    last = None
    for k in range(tries):
        try:
            req = urllib.request.Request(url, data=data.encode() if data else None, headers=UA)
            with urllib.request.urlopen(req, timeout=timeout) as r:
                return r.read()
        except Exception as e:  # noqa: BLE001 - report and retry any network error
            last = e
            if isinstance(e, urllib.error.HTTPError) and e.code in (400, 403, 404):
                break
            if k < tries - 1:
                wait = backoff[min(k, len(backoff) - 1)]
                print(f'  {short_err(e)}; retrying in {wait} s')
                time.sleep(wait)
    raise NetError(short_err(last))


def http_json(url, data=None, **kw):
    body = http_get(url, data, **kw)
    try:
        return json.loads(body.decode('utf-8'))
    except ValueError:
        raise NetError('the server answered, but not with JSON (busy or rate limited)')


# ------------------------------------------------------------------ geometry (WGS84 degrees <-> local metres)
def dist_m(a, b):
    lat0 = math.radians((a[0] + b[0]) / 2)
    dx = math.radians(b[1] - a[1]) * R_EARTH * math.cos(lat0)
    dy = math.radians(b[0] - a[0]) * R_EARTH
    return math.hypot(dx, dy)


def to_xy(p, lat0, lon0):
    """(lat, lon) -> metres east, north of (lat0, lon0); fine within ~100 km."""
    return (math.radians(p[1] - lon0) * R_EARTH * math.cos(math.radians(lat0)), math.radians(p[0] - lat0) * R_EARTH)


def bearing(a, b):
    """Compass bearing a -> b, degrees clockwise from north."""
    lat0 = math.radians((a[0] + b[0]) / 2)
    dx = math.radians(b[1] - a[1]) * math.cos(lat0)
    dy = math.radians(b[0] - a[0])
    return math.degrees(math.atan2(dx, dy)) % 360


def angle_diff(a, b):
    return abs((a - b + 180) % 360 - 180)


def compass(b):
    return ('northbound', 'eastbound', 'southbound', 'westbound')[int(((b + 45) % 360) // 90)]


def seg_project(p, a, b):
    """Point p onto segment a-b (all (x, y) metres): (t 0..1, distance, signed lateral, + = left of a->b)."""
    dx, dy = b[0] - a[0], b[1] - a[1]
    l2 = dx * dx + dy * dy
    t = 0.0 if l2 < 1e-9 else max(0.0, min(1.0, ((p[0] - a[0]) * dx + (p[1] - a[1]) * dy) / l2))
    qx, qy = a[0] + dx * t, a[1] + dy * t
    d = math.hypot(p[0] - qx, p[1] - qy)
    side = dx * (p[1] - a[1]) - dy * (p[0] - a[0])
    return t, d, d if side >= 0 else -d


def simplify(pts, tol_m):
    """Douglas-Peucker on (lat, lon) points; returns the kept indices (first and last always kept)."""
    n = len(pts)
    if n < 3:
        return list(range(n))
    lat0, lon0 = pts[0][0], pts[0][1]
    xy = [to_xy(p, lat0, lon0) for p in pts]
    keep = [False] * n
    keep[0] = keep[-1] = True
    stack = [(0, n - 1)]
    while stack:
        i, j = stack.pop()
        best, bd = -1, tol_m
        for k in range(i + 1, j):
            _, d, _ = seg_project(xy[k], xy[i], xy[j])
            if d > bd:
                best, bd = k, d
        if best >= 0:
            keep[best] = True
            stack.append((i, best))
            stack.append((best, j))
    return [i for i in range(n) if keep[i]]


def bbox(pts):
    lats = [p[0] for p in pts]
    lons = [p[1] for p in pts]
    return [min(lats), min(lons), max(lats), max(lons)]


def cum_dist(pts):
    s = [0.0]
    for i in range(1, len(pts)):
        s.append(s[-1] + dist_m(pts[i - 1], pts[i]))
    return s


class Grid:
    """Items with a bbox in cells of `cell` degrees; query returns the items whose cells touch a padded point."""

    def __init__(self, cell=0.01):
        self.cell = cell
        self.cells = {}

    def _key(self, lat, lon):
        return int(math.floor(lat / self.cell)), int(math.floor(lon / self.cell))

    def add(self, item, bb):
        a = self._key(bb[0], bb[1])
        b = self._key(bb[2], bb[3])
        for i in range(a[0], b[0] + 1):
            for j in range(a[1], b[1] + 1):
                self.cells.setdefault((i, j), []).append(item)

    def near(self, lat, lon, pad_deg=0.0):
        a = self._key(lat - pad_deg, lon - pad_deg)
        b = self._key(lat + pad_deg, lon + pad_deg)
        seen, out = set(), []
        for i in range(a[0], b[0] + 1):
            for j in range(a[1], b[1] + 1):
                for it in self.cells.get((i, j), ()):
                    if id(it) not in seen:
                        seen.add(id(it))
                        out.append(it)
        return out
