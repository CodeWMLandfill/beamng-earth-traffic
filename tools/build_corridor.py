#!/usr/bin/env python3
"""Builds a corridor pack (the road + demand the hwTraffic model runs on) from open data. Run it on your PC: the
data hosts are not reachable from where the mod was written. Python 3.8+, standard library only.

    python tools/build_corridor.py                       # I-405 Bellevue (I-90) -> Lynnwood (I-5), both directions
    python tools/build_corridor.py --elev                # + USGS elevations (slower, ~300 requests)
    python tools/build_corridor.py --counts my.csv       # + your own hourly counts (best data tier)
    python tools/build_corridor.py --osm-file saved.json # use a saved Overpass answer instead of downloading

Output: mod/hwTraffic/corridors/<name>.json (the mod loads the first pack it finds when BeamNG.Earth is ready).
Copy it to <BeamNG user folder>/settings/hwTraffic/corridors/ if you installed the mod as a zip.

Sources and data tiers (the best one available wins, per carriageway; the pack records which and why):
  1  --counts CSV   your hourly directional counts (WSDOT loops, TMAS station files converted to CSV).
                    Columns: daytype (weekday|saturday|sunday), hour (0-23), veh_per_h. One direction.
  2  HPMS           FHWA HPMS AADT for the segments under the route, through an ArcGIS REST query (--hpms-url).
                    The default URL is a guess at FHWA's hosted layer; if it fails the script says so and moves on.
  3  --aadt N       a directional AADT you know (e.g. from WSDOT's traffic GeoPortal), with the default day shapes.
  4  OSM defaults   lanes x 22,000 AADT per lane (urban) with the default day shapes (corridor.lua).
Geometry: OpenStreetMap through Overpass (ODbL: the pack is a derived database; keep the attribution in it).
"""
import argparse
import json
import math
import os
import sys
import time
import urllib.error
import urllib.parse
import urllib.request

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
# Overpass servers, tried in order. The main one often answers 502/504 when busy; the mirrors carry the same data.
OVERPASS_MIRRORS = [
    'https://overpass-api.de/api/interpreter',
    'https://overpass.kumi.systems/api/interpreter',
    'https://overpass.private.coffee/api/interpreter',
    'https://maps.mail.ru/osm/tools/overpass/api/interpreter',
]
EPQS = 'https://epqs.nationalmap.gov/v1/json'
HPMS_DEFAULT = 'https://geo.dot.gov/server/rest/services/Hosted/HPMS_Full_WA_2022/FeatureServer/0/query'

PRESETS = {
    'i405': dict(name='I-405 Bellevue to Lynnwood', ref='I 405', bbox=(47.560, -122.300, 47.840, -122.140),
                 start=(47.5790, -122.1860), end=(47.8160, -122.2630), ids=('NB', 'SB'),
                 names=('I-405 northbound', 'I-405 southbound'), setting='urban'),
}

UA = {'User-Agent': 'hwTraffic-corridor-builder/1.0'}


class NetError(Exception):
    """A download that failed after all retries; main() prints it without a traceback."""


def short_err(e):
    if isinstance(e, urllib.error.HTTPError):
        return f'HTTP {e.code} {e.reason}'
    if isinstance(e, urllib.error.URLError):
        return f'network error: {e.reason}'
    return f'{type(e).__name__}: {e}'


def http_json(url, data=None, tries=3, timeout=120, backoff=(2, 5, 10, 20)):
    last = None
    for k in range(tries):
        try:
            req = urllib.request.Request(url, data=data.encode() if data else None, headers=UA)
            with urllib.request.urlopen(req, timeout=timeout) as r:
                body = r.read().decode('utf-8')
            try:
                return json.loads(body)
            except ValueError:
                # Overpass sometimes answers 200 with an HTML/XML error page when overloaded
                raise NetError('the server answered, but not with JSON (busy or rate limited)')
        except Exception as e:  # noqa: BLE001 - report and retry any network error
            last = e
            if isinstance(e, urllib.error.HTTPError) and e.code in (400, 404):
                break  # a bad query or URL: retrying will not help
            if k < tries - 1:
                wait = backoff[min(k, len(backoff) - 1)]
                print(f'  {short_err(e)}; retrying in {wait} s')
                time.sleep(wait)
    raise NetError(short_err(last))


# ------------------------------------------------------------------ geometry helpers
def dist_m(a, b):
    lat0 = math.radians((a[0] + b[0]) / 2)
    dx = math.radians(b[1] - a[1]) * 6378137 * math.cos(lat0)
    dy = math.radians(b[0] - a[0]) * 6378137
    return math.hypot(dx, dy)


def heading(a, b):
    lat0 = math.radians((a[0] + b[0]) / 2)
    return math.atan2(math.radians(b[0] - a[0]), math.radians(b[1] - a[1]) * math.cos(lat0))


def parse_lanes(tags):
    try:
        n = int(str(tags.get('lanes', '')).split(';')[0])
    except ValueError:
        return None
    # managed lanes (express toll / HOV) mapped on the same way: count only general-purpose lanes
    hov = str(tags.get('hov:lanes', '') or tags.get('toll:lanes', ''))
    if hov:
        n -= sum(1 for x in hov.split('|') if x in ('designated', 'yes', 'lane'))
    return max(1, n)


def parse_speed(tags):
    s = str(tags.get('maxspeed', ''))
    try:
        if 'mph' in s:
            return float(s.replace('mph', '').strip()) * 1.609344
        return float(s)
    except ValueError:
        return None


def managed(tags):
    """Express toll / HOV-only ways run beside the general lanes: the model ignores them in v1."""
    return tags.get('hov') == 'designated' or tags.get('toll') == 'yes' and tags.get('hov') in ('designated', 'lane') \
        or 'express' in str(tags.get('name', '')).lower()


# ------------------------------------------------------------------ OSM
def overpass_query(p):
    s, w, n, e = p['bbox']
    return f"""[out:json][timeout:180];
(
  way["highway"="motorway"]["ref"~"{p['ref'].replace(' ', '.?')}"]({s},{w},{n},{e});
  way["highway"="motorway_link"]({s},{w},{n},{e});
);
(._;>;);
out body;"""


def load_osm(p, osm_file):
    if osm_file:
        with open(osm_file, encoding='utf-8-sig') as f:
            return json.load(f)
    q = overpass_query(p)
    data, errors = None, []
    for i, url in enumerate(OVERPASS_MIRRORS):
        host = urllib.parse.urlparse(url).netloc
        print(f'Downloading OSM from {host} (about a minute)...')
        try:
            data = http_json(url, 'data=' + urllib.parse.quote(q), tries=3, timeout=200, backoff=(10, 30))
            if not data.get('elements'):
                raise NetError('the answer had no roads in it (server-side timeout?)')
            break
        except NetError as e:
            errors.append(f'{host}: {e}')
            print(f'  {host} failed ({e})' + ('; trying the next server' if i < len(OVERPASS_MIRRORS) - 1 else ''))
    if data is None:
        cache = os.path.join(ROOT, 'dist', 'osm_cache.json')
        get_url = OVERPASS_MIRRORS[0] + '?data=' + urllib.parse.quote(q)
        raise NetError('could not download the road data from any Overpass server:\n    ' + '\n    '.join(errors) +
                       '\n\nThese public servers get busy; usually it works again in a few minutes. You can also:\n'
                       '  1. Wait a few minutes and run the same command again, or\n'
                       '  2. Open this link in a browser, save the page as a file, and run\n'
                       f'     python tools/build_corridor.py --osm-file <that file>\n\n  {get_url}\n\n'
                       f'     (saving it as {os.path.relpath(cache, ROOT)} keeps it with the other files)')
    cache = os.path.join(ROOT, 'dist', 'osm_cache.json')
    os.makedirs(os.path.dirname(cache), exist_ok=True)
    with open(cache, 'w') as f:
        json.dump(data, f)
    print(f'  saved a copy to {os.path.relpath(cache, ROOT)} (reuse with --osm-file)')
    return data


def index_osm(osm):
    nodes, ways = {}, []
    for el in osm.get('elements', []):
        if el['type'] == 'node':
            nodes[el['id']] = (el['lat'], el['lon'])
        elif el['type'] == 'way':
            ways.append(el)
    return nodes, ways


def chain(nodes, ways, ref, start, end):
    """Follow one-way motorway ways tagged `ref` from the node nearest `start` toward `end`."""
    main = [w for w in ways if w['tags'].get('highway') == 'motorway' and ref.replace(' ', '') in
            str(w['tags'].get('ref', '')).replace(' ', '') and not managed(w['tags'])]
    by_first = {}
    for w in main:
        nd = w['nodes'] if w['tags'].get('oneway') != '-1' else list(reversed(w['nodes']))
        w['_nd'] = nd
        by_first.setdefault(nd[0], []).append(w)
    # start: the way whose first node is nearest start and heads toward end
    best, bd = None, 1e18
    for w in main:
        a = nodes.get(w['_nd'][0])
        b = nodes.get(w['_nd'][-1])
        if not a or not b:
            continue
        toward = dist_m(b, end) < dist_m(a, end)
        d = dist_m(a, start)
        if toward and d < bd:
            best, bd = w, d
    if not best:
        raise SystemExit('no motorway way near the start point heading to the end point')
    out, seen = [], set()
    w = best
    while w and w['id'] not in seen:
        seen.add(w['id'])
        out.append(w)
        last = w['_nd'][-1]
        if dist_m(nodes[last], end) < 150:
            break
        nxt = [x for x in by_first.get(last, []) if x['id'] not in seen]
        if not nxt:
            break
        # straightest continuation that still gets closer to the end
        h0 = heading(nodes[w['_nd'][-2]], nodes[last])
        def score(x):
            h1 = heading(nodes[last], nodes[x['_nd'][1]])
            return abs((h1 - h0 + math.pi) % (2 * math.pi) - math.pi)
        nxt.sort(key=score)
        w = nxt[0]
    return out


def build_carriageway(nodes, ways, chain_ways, cid, name, setting):
    pts, lanes, speeds, node_s = [], [], [], {}
    s = 0.0
    for w in chain_ways:
        ln = parse_lanes(w['tags'])
        sp = parse_speed(w['tags'])
        for k, nid in enumerate(w['_nd']):
            if pts and k == 0:
                continue  # shared node with the previous way
            ll = nodes[nid]
            if pts:
                d = dist_m(pts[-1], ll)
                if d < 0.5:
                    continue
                s += d
                lanes.append(ln)
                speeds.append(sp)
            pts.append(ll)
            node_s[nid] = s
    # fill missing tags from neighbours (OSM gaps), then defaults
    for arr, default in ((lanes, 3), (speeds, 96.6)):
        last = None
        for i, v in enumerate(arr):
            if v is None:
                arr[i] = last
            else:
                last = v
        nxt = None
        for i in range(len(arr) - 1, -1, -1):
            if arr[i] is None:
                arr[i] = nxt if nxt is not None else default
            else:
                nxt = arr[i]
    # ramps: motorway_link ways that end on (on-ramp) or start from (off-ramp) a chain node
    ramps = []
    for w in ways:
        if w['tags'].get('highway') != 'motorway_link':
            continue
        nd = w['nodes'] if w['tags'].get('oneway') != '-1' else list(reversed(w['nodes']))
        ln = parse_lanes(w['tags']) or 1
        nm = w['tags'].get('destination') or w['tags'].get('name') or w['tags'].get('ref') or f'way {w["id"]}'
        if nd[-1] in node_s and nd[0] not in node_s:
            ramps.append(dict(s_m=round(node_s[nd[-1]], 1), kind='on', lanes=min(ln, 2), length_m=250, name=nm, osm=w['id']))
        elif nd[0] in node_s and nd[-1] not in node_s:
            ramps.append(dict(s_m=round(node_s[nd[0]], 1), kind='off', lanes=min(ln, 2), length_m=250, name=nm,
                              split=0.08, osm=w['id']))
    ramps.sort(key=lambda r: r['s_m'])
    # drop duplicates closer than 60 m of the same kind (a ramp split into two ways)
    clean = []
    for r in ramps:
        if clean and clean[-1]['kind'] == r['kind'] and r['s_m'] - clean[-1]['s_m'] < 60:
            continue
        clean.append(r)
    return dict(id=cid, name=name, points=[[round(p[0], 7), round(p[1], 7), 0.0] for p in pts], lanes=lanes,
                speed_kmh=[round(x, 1) for x in speeds], ramps=clean, length_m=round(s, 1),
                demand=dict(tier=4, setting=setting), osmWays=[w['id'] for w in chain_ways])


# ------------------------------------------------------------------ demand
def load_counts(path):
    prof = {}
    with open(path) as f:
        header = [h.strip().lower() for h in f.readline().split(',')]
        for line in f:
            if not line.strip():
                continue
            row = dict(zip(header, [x.strip() for x in line.split(',')]))
            prof.setdefault(row['daytype'], [0.0] * 24)[int(row['hour'])] = float(row['veh_per_h'])
    daily = {k: sum(v) for k, v in prof.items()}
    shares = {k: [x / max(daily[k], 1) for x in v] for k, v in prof.items()}
    return daily, shares


def hpms_aadt(url, cw):
    """Median AADT of HPMS segments near the carriageway's points (both directions; the caller halves it)."""
    vals = []
    pts = cw['points'][::max(1, len(cw['points']) // 12)]
    for p in pts:
        q = dict(geometry=f'{p[1]},{p[0]}', geometryType='esriGeometryPoint', inSR='4326', distance='60',
                 units='esriSRUnit_Meter', spatialRel='esriSpatialRelIntersects', outFields='*', returnGeometry='false',
                 f='json')
        d = http_json(url + '?' + urllib.parse.urlencode(q))
        for ft in d.get('features', []):
            a = ft.get('attributes', {})
            for k in ('aadt', 'AADT', 'aadt_vn', 'AADT_VN'):
                if a.get(k):
                    vals.append(float(a[k]))
                    break
    if not vals:
        return None
    vals.sort()
    return vals[len(vals) // 2]


def elevations(cw, step_m=200):
    pts = cw['points']
    s, last_s, out = 0.0, -1e9, {}
    for i, p in enumerate(pts):
        if i:
            s += dist_m(pts[i - 1], p)
        if s - last_s >= step_m or i == len(pts) - 1:
            q = urllib.parse.urlencode(dict(x=p[1], y=p[0], units='Meters', wkid=4326, includeDate='false'))
            try:
                d = http_json(EPQS + '?' + q)
                out[i] = float(d.get('value'))
                last_s = s
            except Exception as e:  # noqa: BLE001
                print(f'  elevation failed at point {i}: {e}')
    # interpolate the rest by distance
    keys = sorted(out)
    if not keys:
        return False
    s_at = [0.0]
    for i in range(1, len(pts)):
        s_at.append(s_at[-1] + dist_m(pts[i - 1], pts[i]))
    for i in range(len(pts)):
        lo = max([k for k in keys if k <= i], default=keys[0])
        hi = min([k for k in keys if k >= i], default=keys[-1])
        if lo == hi:
            pts[i][2] = round(out[lo], 2)
        else:
            t = (s_at[i] - s_at[lo]) / max(s_at[hi] - s_at[lo], 1e-6)
            pts[i][2] = round(out[lo] + (out[hi] - out[lo]) * t, 2)
    return True


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument('--preset', default='i405', choices=sorted(PRESETS))
    ap.add_argument('--osm-file')
    ap.add_argument('--counts', help='CSV of hourly directional counts (tier 1); applies to both directions unless --counts-sb')
    ap.add_argument('--counts-sb', help='CSV for the second direction')
    ap.add_argument('--aadt', type=float, help='directional AADT (tier 3)')
    ap.add_argument('--hpms-url', default=HPMS_DEFAULT)
    ap.add_argument('--no-hpms', action='store_true')
    ap.add_argument('--elev', action='store_true', help='USGS elevations every 200 m')
    ap.add_argument('--out', help='output file (default mod/hwTraffic/corridors/<preset>.json)')
    a = ap.parse_args(argv)
    p = PRESETS[a.preset]
    osm = load_osm(p, a.osm_file)
    nodes, ways = index_osm(osm)
    print(f'OSM: {len(nodes)} nodes, {len(ways)} ways')
    cws = []
    for k, (start, end) in enumerate(((p['start'], p['end']), (p['end'], p['start']))):
        ch = chain(nodes, ways, p['ref'], start, end)
        cw = build_carriageway(nodes, ways, ch, p['ids'][k], p['names'][k], p['setting'])
        cw['opposite'] = p['ids'][1 - k]
        reach = dist_m(cw['points'][-1], end)
        print(f"{cw['name']}: {cw['length_m'] / 1000:.1f} km, {len(cw['points'])} points, "
              f"{sum(1 for r in cw['ramps'] if r['kind'] == 'on')} on-ramps, "
              f"{sum(1 for r in cw['ramps'] if r['kind'] == 'off')} off-ramps, ends {reach:.0f} m from the target")
        if reach > 1000:
            print('  WARNING: the chain stopped early (an OSM gap or a managed-lane split); the corridor is shorter')
        cws.append(cw)
    provenance = []
    for k, cw in enumerate(cws):
        d = cw['demand']
        counts = a.counts if k == 0 else (a.counts_sb or a.counts)
        if counts:
            daily, shares = load_counts(counts)
            d.update(tier=1, tiers={'1': dict(dirAadt=daily.get('weekday'), profile=shares)},
                     provenance=f'tier 1: hourly counts from {os.path.basename(counts)}')
        else:
            aadt = None
            if not a.no_hpms:
                try:
                    aadt = hpms_aadt(a.hpms_url, cw)
                    if aadt:
                        d.update(tier=2, tiers={'2': dict(aadt=aadt, directionalSplit=0.5)},
                                 provenance=f'tier 2: HPMS AADT {aadt:.0f} (two-way, median under the route), split 50/50')
                except Exception as e:  # noqa: BLE001
                    print(f'  HPMS query failed ({e}); falling back')
            if not aadt and a.aadt:
                d.update(tier=3, tiers={'3': dict(dirAadt=a.aadt)}, provenance=f'tier 3: directional AADT {a.aadt:.0f} given on the command line')
            elif not aadt:
                d['provenance'] = 'tier 4: OSM lanes x default AADT per lane, default day shapes'
        provenance.append(f"{cw['id']}: {d['provenance']}")
        print('  demand ' + d['provenance'])
        if a.elev:
            print(f"  elevations for {cw['id']}...")
            elevations(cw)
    pack = dict(version=1, name=p['name'], created=time.strftime('%Y-%m-%d %H:%M'), provenance=provenance,
                sources=['OpenStreetMap contributors (ODbL 1.0), via Overpass API',
                         'FHWA HPMS (public domain) when tier 2', 'USGS 3DEP via EPQS (public domain) when --elev'],
                carriageways=cws)
    out = a.out or os.path.join(ROOT, 'mod', 'hwTraffic', 'corridors', a.preset + '.json')
    os.makedirs(os.path.dirname(out), exist_ok=True)
    with open(out, 'w', newline='\n') as f:
        json.dump(pack, f, separators=(',', ':'))
    print(f'wrote {out}')
    return pack


if __name__ == '__main__':
    try:
        ok = main()
    except NetError as e:
        print(f'\nSTOPPED: {e}')
        sys.exit(2)
    except KeyboardInterrupt:
        print('\nstopped')
        sys.exit(130)
    sys.exit(0 if ok else 1)
