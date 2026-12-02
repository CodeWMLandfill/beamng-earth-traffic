"""OpenStreetMap motorways for a whole state -> one-way carriageway chains with lanes, speed limits and ramps.

OSM data is (c) OpenStreetMap contributors, ODbL 1.0: the chains are a derived database, so the files the builder
writes carry the attribution and stay under the ODbL (the traffic numbers from HPMS / TMAS are public domain).

Sources: the Overpass API (one query per state; big states can time out), a saved Overpass answer (JSON), or a
Geofabrik extract (.osm.pbf, needs `pip install osmium`), which is the reliable way for California, Texas and Florida.
"""
import json
import os
import urllib.parse

from .common import NetError, STATES, bbox, bearing, angle_diff, compass, dist_m, http_json, simplify

OVERPASS_MIRRORS = [
    'https://overpass-api.de/api/interpreter',
    'https://overpass.kumi.systems/api/interpreter',
    'https://overpass.private.coffee/api/interpreter',
]
MAIN = ('motorway',)
LINK = ('motorway_link',)


def overpass_query(state, trunk=False):
    hw = 'motorway|motorway_link' + ('|trunk|trunk_link' if trunk else '')
    return f"""[out:json][timeout:900][maxsize:2000000000];
area["ISO3166-2"="US-{state}"]["admin_level"="4"]->.a;
way["highway"~"^({hw})$"](area.a);
(._;>;);
out body;"""


def load_overpass(state, trunk=False, cache_dir=None, quiet_fail=False):
    cache = os.path.join(cache_dir, f'osm_{state}{"_trunk" if trunk else ""}.json') if cache_dir else None
    if cache and os.path.exists(cache):
        print(f'  OSM {state}: using {cache}')
        return load_json(cache)
    q = overpass_query(state, trunk)
    errors = []
    for url in OVERPASS_MIRRORS:
        host = urllib.parse.urlparse(url).netloc
        print(f'  OSM {state}: downloading from {host} (a few minutes for a big state)...')
        try:
            data = http_json(url, 'data=' + urllib.parse.quote(q), tries=2, timeout=1000, backoff=(30, 60))
            if not data.get('elements'):
                raise NetError('the answer had no roads in it (server-side timeout?)')
            if cache:
                os.makedirs(cache_dir, exist_ok=True)
                with open(cache, 'w') as f:
                    json.dump(data, f)
            return index(data)
        except NetError as e:
            errors.append(f'{host}: {e}')
            print(f'  {host} failed ({e})')
    if quiet_fail:
        raise NetError('; '.join(errors))
    raise NetError(f'could not download {STATES[state][1]} from any Overpass server:\n    ' + '\n    '.join(errors) +
                   '\n  Use a Geofabrik extract instead: download '
                   f'https://download.geofabrik.de/north-america/us/{STATES[state][1].lower().replace(" ", "-")}-latest.osm.pbf'
                   '\n  then: pip install osmium, and run again with --osm-pbf <that file>')


def tile_cells(sections, step=0.5):
    """The step-degree cells any HPMS section passes through: where a state's freeways are."""
    import math
    cells = set()
    for sec in sections:
        for part in sec['parts']:
            for lat, lon in part:
                cells.add((math.floor(lat / step), math.floor(lon / step)))
    return sorted(cells)


def tile_query(cell, step=0.5, trunk=False):
    hw = 'motorway|motorway_link' + ('|trunk|trunk_link' if trunk else '')
    s, w = cell[0] * step, cell[1] * step
    return f'[out:json][timeout:180];way["highway"~"^({hw})$"]({s},{w},{s + step},{w + step});(._;>;);out body;'


def load_overpass_tiles(state, cells, trunk=False, cache_dir=None, step=0.5, rounds=12, workers=3):
    """The state's motorways as many small bounding-box queries (cells from tile_cells), spread over the mirrors and
    retried for a while: busy mirrors answer small queries when the one big area query keeps timing out. Each tile is
    cached, so a stopped run picks up where it left off. Ways from over the state line come too; the caller trims them."""
    import concurrent.futures
    import time
    tdir = os.path.join(cache_dir or '.', f'osm_tiles_{state}{"_trunk" if trunk else ""}')
    os.makedirs(tdir, exist_ok=True)

    def fetch(cell):
        path = os.path.join(tdir, f'{cell[0]}_{cell[1]}.json')
        if os.path.exists(path):
            return cell, True
        q = 'data=' + urllib.parse.quote(tile_query(cell, step, trunk))
        for k in range(rounds * len(OVERPASS_MIRRORS)):
            url = OVERPASS_MIRRORS[(k + cell[1]) % len(OVERPASS_MIRRORS)]
            try:
                data = http_json(url, q, tries=1, timeout=240)
                if 'error' in str(data.get('remark', '')).lower():
                    raise NetError(data['remark'][:80])
                with open(path + '.tmp', 'w') as f:
                    json.dump(data, f)
                os.replace(path + '.tmp', path)
                return cell, True
            except NetError:
                time.sleep(10)
        return cell, False

    print(f'  OSM {state}: {len(cells)} tiles of {step} degrees from the Overpass mirrors (slow when they are busy)')
    done = failed = 0
    with concurrent.futures.ThreadPoolExecutor(workers) as ex:
        for cell, ok in ex.map(fetch, cells):
            done += ok
            failed += not ok
            print(f'  OSM {state}: tile {cell} {"ok" if ok else "FAILED"} ({done + failed}/{len(cells)})')
    if failed:
        raise NetError(f'{failed} of {len(cells)} OSM tiles could not be downloaded; run again to retry them '
                       f'(the {done} that came are cached in {tdir})')
    return load_json([os.path.join(tdir, f'{c[0]}_{c[1]}.json') for c in cells])


def near_sections(nodes, ways, sections, pad_m=150):
    """Trims tiles to the state's own roads: a motorway way stays when one of its nodes is within pad_m of an HPMS
    section's line (sections are the state's, so roads over the state line drop out at the border); a link stays
    when it is that close too or joins a way that stayed (ramps can sit away from the HPMS centre line)."""
    import math
    step = pad_m / 111000.0
    grid = set()
    for sec in sections:
        for part in sec['parts']:
            for a, b in zip(part, part[1:] or part):
                n = max(1, int(dist_m(a, b) / (pad_m / 2)))
                for k in range(n + 1):
                    la, lo = a[0] + (b[0] - a[0]) * k / n, a[1] + (b[1] - a[1]) * k / n
                    grid.add((math.floor(la / step), math.floor(lo / step / 1.5)))

    def near(nid):
        p = nodes.get(nid)
        if not p:
            return False
        i, j = math.floor(p[0] / step), math.floor(p[1] / step / 1.5)
        return any((i + di, j + dj) in grid for di in (-1, 0, 1) for dj in (-1, 0, 1))

    keep = {w['id'] for w in ways if any(near(n) for n in w['nodes'])}
    links = [w for w in ways if w['id'] not in keep and w['tags'].get('highway', '').endswith('_link')]
    for _ in range(4):   # chains of link pieces
        kept_nodes = {n for w in ways if w['id'] in keep for n in (w['nodes'][0], w['nodes'][-1])}
        grew = [w for w in links if w['id'] not in keep and (w['nodes'][0] in kept_nodes or w['nodes'][-1] in kept_nodes)]
        if not grew:
            break
        keep.update(w['id'] for w in grew)
    return nodes, [w for w in ways if w['id'] in keep]


def load_json(path):
    """A saved Overpass answer, or a list of them (tiles), merged."""
    if isinstance(path, (list, tuple)):
        nodes, ways, seen = {}, [], set()
        for p in path:
            n, w = load_json(p)
            nodes.update(n)
            for x in w:
                if x['id'] not in seen:
                    seen.add(x['id'])
                    ways.append(x)
        return nodes, ways
    with open(path, encoding='utf-8-sig') as f:
        return index(json.load(f))


def index(osm):
    nodes, ways = {}, []
    for el in osm.get('elements', []):
        if el['type'] == 'node':
            nodes[el['id']] = (el['lat'], el['lon'])
        elif el['type'] == 'way' and el.get('tags'):
            ways.append(dict(id=el['id'], nodes=el['nodes'], tags=el['tags']))
    return nodes, ways


def load_pbf(path, trunk=False, bb=None):
    """Motorways (and trunks) from a .osm.pbf with pyosmium. bb = (s, w, n, e) keeps only ways touching it."""
    try:
        import osmium
    except ImportError:
        raise SystemExit('reading .osm.pbf needs pyosmium: pip install osmium')
    want = set(MAIN + LINK + (('trunk', 'trunk_link') if trunk else ()))
    nodes, ways = {}, []

    class H(osmium.SimpleHandler):
        def way(self, w):
            if w.tags.get('highway') not in want:
                return
            ids, ok = [], True
            for n in w.nodes:
                if not n.location.valid():
                    ok = False
                    break
                nodes[n.ref] = (n.location.lat, n.location.lon)
                ids.append(n.ref)
            if ok and len(ids) >= 2:
                if bb and not any(bb[0] <= nodes[i][0] <= bb[2] and bb[1] <= nodes[i][1] <= bb[3] for i in ids):
                    return
                ways.append(dict(id=w.id, nodes=ids, tags={t.k: t.v for t in w.tags}))

    print(f'  OSM: reading {os.path.basename(path)} (a minute or two)...')
    H().apply_file(path, locations=True)
    return nodes, ways


# ------------------------------------------------------------------ tags
def parse_lanes(tags):
    try:
        n = int(str(tags.get('lanes', '')).split(';')[0])
    except ValueError:
        return None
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
    """Express toll / HOV-only roadways beside the general lanes: left out (the model has no managed lanes yet)."""
    return tags.get('hov') == 'designated' or (tags.get('toll') == 'yes' and tags.get('hov') in ('designated', 'lane')) \
        or 'express' in str(tags.get('name', '')).lower()


def refs(tags):
    return set(x.strip().replace(' ', '').upper() for x in str(tags.get('ref', '')).split(';') if x.strip())


def is_main(tags, trunk):
    hw = tags.get('highway')
    if hw in MAIN:
        return not managed(tags)
    return trunk and hw == 'trunk' and tags.get('oneway') in ('yes', '-1') and not managed(tags)


def is_link(tags, trunk):
    return tags.get('highway') in LINK or (trunk and tags.get('highway') == 'trunk_link')


def directed(w):
    """Node list in travel direction, or both directions for a two-way motorway (rare)."""
    ow = w['tags'].get('oneway')
    if ow == '-1':
        return [list(reversed(w['nodes']))]
    if ow == 'no':
        return [w['nodes'], list(reversed(w['nodes']))]
    return [w['nodes']]


# ------------------------------------------------------------------ chains
def build_chains(nodes, ways, trunk=False, simplify_m=1.0, min_len_m=500):
    """One-way chains of main ways. Each way continues into the best way starting at its last node (same ref, then
    straightest, turn under 60 degrees); a way is the continuation of one way only (the best scoring)."""
    segs = []  # directed main ways: dict(w, nd)
    for w in ways:
        if not is_main(w['tags'], trunk):
            continue
        two_way = w['tags'].get('oneway') == 'no'
        for nd in directed(w):
            nd = [n for n in nd if n in nodes]
            if len(nd) >= 2:
                segs.append(dict(w=w, nd=nd, two_way=two_way, refs=refs(w['tags'])))
    by_first = {}
    for k, sg in enumerate(segs):
        by_first.setdefault(sg['nd'][0], []).append(k)

    def head(sg, end):
        nd = sg['nd']
        return bearing(nodes[nd[-2]], nodes[nd[-1]]) if end else bearing(nodes[nd[0]], nodes[nd[1]])

    offers = []  # (score, from, to)
    for k, sg in enumerate(segs):
        h0 = head(sg, True)
        for j in by_first.get(sg['nd'][-1], []):
            if j == k or segs[j]['nd'] == list(reversed(sg['nd'])):
                continue
            turn = angle_diff(h0, head(segs[j], False))
            if turn > 60:
                continue
            score = (2 if sg['refs'] & segs[j]['refs'] else 0) - turn / 45
            offers.append((score, k, j))
    offers.sort(reverse=True)
    nxt, prev = {}, {}
    for score, k, j in offers:
        if k not in nxt and j not in prev:
            nxt[k], prev[j] = j, k
    chains, used = [], set()
    starts = [k for k in range(len(segs)) if k not in prev] + list(range(len(segs)))  # then cycles
    for k0 in starts:
        if k0 in used:
            continue
        seq, k = [], k0
        while k is not None and k not in used:
            used.add(k)
            seq.append(segs[k])
            k = nxt.get(k)
        chains.append(seq)
    out = [c for c in (_chain_geometry(nodes, seq, simplify_m) for seq in chains) if c and c['length_m'] >= min_len_m]
    _add_ramps(out, nodes, ways, trunk)
    return out


def _fill(arr, default):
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


def _chain_geometry(nodes, seq, simplify_m):
    pts, nids, lanes, speeds = [], [], [], []
    for sg in seq:
        ln = parse_lanes(sg['w']['tags'])
        if ln and sg['two_way']:
            ln = max(1, ln // 2)
        sp = parse_speed(sg['w']['tags'])
        for k, nid in enumerate(sg['nd']):
            if pts and k == 0:
                continue
            ll = nodes[nid]
            if pts:
                if dist_m(pts[-1], ll) < 0.3:
                    continue
                lanes.append(ln)
                speeds.append(sp)
            pts.append(ll)
            nids.append(nid)
    if len(pts) < 2:
        return None
    _fill(lanes, 2)
    _fill(speeds, 104.6)  # 65 mph
    keep = set(simplify(pts, simplify_m) if simplify_m > 0 else range(len(pts)))
    # a lane or speed change starts a new segment: keep the point where it happens
    keep.update(i for i in range(1, len(lanes)) if lanes[i] != lanes[i - 1] or speeds[i] != speeds[i - 1])
    keep = sorted(keep)
    s_full = [0.0]
    for i in range(1, len(pts)):
        s_full.append(s_full[-1] + dist_m(pts[i - 1], pts[i]))
    node_s = {nid: s_full[i] for i, nid in enumerate(nids)}
    kl, ks = [], []
    for a, b in zip(keep, keep[1:]):
        kl.append(min(lanes[a:b]))
        ks.append(min(speeds[a:b]))
    kp = [pts[i] for i in keep]
    rc = {}
    for sg in seq:
        n = len(sg['nd'])
        for r in sg['refs']:
            rc[r] = rc.get(r, 0) + n
    ref = max(rc, key=rc.get) if rc else ''
    names = [sg['w']['tags'].get('name') for sg in seq if sg['w']['tags'].get('name')]
    b = bearing(kp[0], kp[-1]) if dist_m(kp[0], kp[-1]) > 200 else bearing(kp[0], kp[1])
    return dict(points=kp, s=[s_full[i] for i in keep], lanes=kl, speed_kmh=ks, node_s=node_s, length_m=s_full[-1],
                ref=_pretty_ref(ref), name=max(set(names), key=names.count) if names else '', bearing=round(b),
                direction=compass(b), first=nids[0], last=nids[-1], osmWays=[sg['w']['id'] for sg in seq], ramps=[],
                bbox=bbox(kp))


def _pretty_ref(r):
    for p in ('I', 'US', 'SR', 'CA', 'TX', 'FL'):
        if r.startswith(p) and r[len(p):].replace('-', '')[:1].isdigit():
            return f'{p} {r[len(p):].lstrip("-")}'
    return r


def _add_ramps(chains, nodes, ways, trunk):
    on_node = {}
    for ci, c in enumerate(chains):
        for nid, s in c['node_s'].items():
            on_node.setdefault(nid, []).append((ci, s))
    for w in ways:
        if not is_link(w['tags'], trunk):
            continue
        ln = parse_lanes(w['tags']) or 1
        nm = w['tags'].get('destination') or w['tags'].get('destination:ref') or w['tags'].get('name') or \
            w['tags'].get('ref') or f'way {w["id"]}'
        for nd in directed(w):
            for ci, s in on_node.get(nd[-1], []):
                if nd[0] not in chains[ci]['node_s']:
                    chains[ci]['ramps'].append(dict(s_m=round(s, 1), kind='on', lanes=min(ln, 2), length_m=250,
                                                    name=nm, osm=w['id']))
            for ci, s in on_node.get(nd[0], []):
                if nd[-1] not in chains[ci]['node_s']:
                    chains[ci]['ramps'].append(dict(s_m=round(s, 1), kind='off', lanes=min(ln, 2), length_m=250,
                                                    name=nm, split=0.08, osm=w['id']))
    # one chain ending inside another is a motorway merge; one starting inside another a motorway split
    for ci, c in enumerate(chains):
        for cj, s in on_node.get(c['last'], []):
            if cj != ci and s > 1:
                chains[cj]['ramps'].append(dict(s_m=round(s, 1), kind='on', lanes=min(c['lanes'][-1], 2), length_m=400,
                                                name=f"{c['ref'] or 'motorway'} merge", motorway=True))
        for cj, s in on_node.get(c['first'], []):
            if cj != ci and s < chains[cj]['length_m'] - 1:
                chains[cj]['ramps'].append(dict(s_m=round(s, 1), kind='off', lanes=min(c['lanes'][0], 2), length_m=400,
                                                name=f"{c['ref'] or 'motorway'} split", split=0.3, motorway=True))
    for c in chains:
        c['ramps'].sort(key=lambda r: r['s_m'])
        clean = []
        for r in c['ramps']:
            if clean and clean[-1]['kind'] == r['kind'] and r['s_m'] - clean[-1]['s_m'] < 60:
                continue
            clean.append(r)
        c['ramps'] = clean


def heading_at(c, s):
    """Compass bearing of chain c at distance s."""
    i = max(0, min(len(c['s']) - 2, _seg(c['s'], s)))
    return bearing(c['points'][i], c['points'][i + 1])


def _seg(ss, s):
    lo, hi = 0, len(ss) - 1
    while hi - lo > 1:
        mid = (lo + hi) // 2
        if ss[mid] <= s:
            lo = mid
        else:
            hi = mid
    return lo


def point_at(c, s):
    i = _seg(c['s'], s)
    if i >= len(c['points']) - 1:
        return c['points'][-1]
    a, b = c['points'][i], c['points'][i + 1]
    t = (s - c['s'][i]) / max(c['s'][i + 1] - c['s'][i], 1e-9)
    t = max(0.0, min(1.0, t))
    return (a[0] + (b[0] - a[0]) * t, a[1] + (b[1] - a[1]) * t)

