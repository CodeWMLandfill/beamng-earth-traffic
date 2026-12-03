"""Puts traffic data on the OSM chains. For every 100 m of a chain the best source available wins:

  1 detector   a TMAS continuous count station or a state detector (PeMS, WSDOT, ...) on this carriageway: its own
               measured AADT and hourly profile, over the HPMS section it sits in (at most 3 km each way)
  2 aadt       the HPMS section under the road (within 60 m, parallel): its AADT (halved unless the section is one-way)
               with the TMAS profile of its state, class and area type (else the national one for the class)
  3 transfer   no section matched here: the AADT of the nearest matched stretch of the same chain (within 10 km), or of
               the nearest HPMS section of the same class within ~10 km
  4 default    nothing near: OSM lanes x a typical volume per lane, typical profile (as the mod does on any road)

Runs of equal data are stored as [s0, s1, info index]; infos carry source, resolution, year, AADT and the grade.
"""
import math

from .common import STATES, Grid, angle_diff, bearing, dist_m, seg_project, to_xy
from .osm import heading_at, point_at
from .quality import score
from .tmas import group_key

STEP_M = 100
MATCH_M = 60
MATCH_DEG = 25
DEFAULT_AADT_PER_LANE = {True: 40000, False: 12500}  # two-way AADT per (one-direction) lane, as corridor.lua
DIR_BEARING = {1: 0, 2: 45, 3: 90, 4: 135, 5: 180, 6: 225, 7: 270, 8: 315}


class SectionIndex:
    """HPMS sections cut into their straight segments, in a 0.005 degree grid (fast nearest-segment lookups)."""

    def __init__(self, sections):
        self.grid = Grid(0.005)
        self.sections = sections
        self.centres = []
        for k, sec in enumerate(sections):
            for part in sec['parts']:
                for i in range(len(part) - 1):
                    a, b = part[i], part[i + 1]
                    self.grid.add((k, a, b, bearing(a, b)), [min(a[0], b[0]), min(a[1], b[1]), max(a[0], b[0]), max(a[1], b[1])])
            bb = sec['bbox']
            self.centres.append(((bb[0] + bb[2]) / 2, (bb[1] + bb[3]) / 2))

    def match(self, lat, lon, head, max_m=MATCH_M, max_deg=MATCH_DEG):
        """Best section at a point: parallel within max_deg (either way), within max_m; with AADT first, then lowest
        class, then nearest. Returns (index, distance m) or (None, None)."""
        pad = max_m / 111000 * 1.5
        best, bkey = None, None
        for k, a, b, h in self.grid.near(lat, lon, pad):
            if self.sections[k].get('directed'):   # one carriageway only (GB count points): same direction
                if angle_diff(head, h) > max_deg:
                    continue
            elif min(angle_diff(head, h), angle_diff(head, (h + 180) % 360)) > max_deg:
                continue
            _, d, _ = seg_project((0.0, 0.0), to_xy(a, lat, lon), to_xy(b, lat, lon))
            if d > max_m:
                continue
            sec = self.sections[k]
            key = (0 if sec['aadt'] else 1, sec['f_system'] or 9, d)
            if bkey is None or key < bkey:
                best, bkey = k, key
        return best, (bkey[2] if bkey else None)

    def nearest_similar(self, lat, lon, f_max, max_m=10000):
        """Nearest section with AADT and class <= f_max by its bbox centre (for gaps: a similar road nearby)."""
        best, bd = None, max_m
        for k, c in enumerate(self.centres):
            sec = self.sections[k]
            if not sec['aadt'] or (sec['f_system'] or 9) > f_max or abs(c[0] - lat) > 0.1 or abs(c[1] - lon) > 0.14:
                continue
            d = dist_m(c, (lat, lon))
            if d < bd:
                best, bd = k, d
        return best, (bd if best is not None else None)


def _dir_aadt(sec):
    return sec['aadt'] if sec['facility'] == 1 else sec['aadt'] * 0.5


def national_of(state):
    """'US' for a US state; the country for any other region ('GB' for 'GB', 'AU' for 'AU-NSW')."""
    return 'US' if len(state) == 2 and state in STATES else state.split('-')[0]


def _profile_ref(groups, state, cls, urban):
    cls = cls if cls in (1, 2, 3) else 2
    urban = True if urban is None else urban
    nat = national_of(state)
    keys = ((group_key(state, cls, urban), 'state'),) + (((group_key(nat, cls, urban), 'national'),) if nat != state else ())
    for key, kind in keys:
        if key in groups:
            return key, kind, groups[key]['label']
    return None, 'default', 'typical urban interstate profile (no TMAS data loaded)'


def _info(res, prof_kind, year, now_year, **kw):
    sc, gr = score(res, prof_kind, year, now_year)
    d = dict(res=res, profKind=prof_kind, year=year, score=sc, grade=gr)
    d.update({k: v for k, v in kw.items() if v is not None})
    return d


def _mode_filter(keys, w=2):
    """Removes one-sample flickers between equal neighbours (a few metres of a parallel road matched)."""
    out = list(keys)
    for i in range(len(keys)):
        lo, hi = max(0, i - w), min(len(keys), i + w + 1)
        win = keys[lo:hi]
        best = max(set(win), key=win.count)
        if win.count(best) > len(win) // 2 and keys[i] != best and best is not None:
            out[i] = best
    return out


def conflate_chain(chain, sidx, groups, stations, detectors, state, now_year, flow=None):
    """Adds chain['data'] = {runs, infos}. stations / detectors: lists of dict(lat, lon, bearing|None, aadt_dir,
    profile, src, date, year). flow: a flowmodel.FlowModel for road with no data nearby (else lanes x default)."""
    L = chain['length_m']
    n = max(2, int(math.ceil(L / STEP_M)) + 1)
    ss = [min(L, i * L / (n - 1)) for i in range(n)]
    secs, heads, pts = [], [], []
    for s in ss:
        p = point_at(chain, s)
        h = heading_at(chain, s)
        k, _ = sidx.match(p[0], p[1], h)
        secs.append(k)
        heads.append(h)
        pts.append(p)
    secs = _mode_filter(secs)
    infos, keyof = [], {}

    def add(key, make):
        if key not in keyof:
            keyof[key] = len(infos)
            infos.append(make())
        return keyof[key]

    lanes_at = lambda i: chain['lanes'][min(len(chain['lanes']) - 1, max(0, _seg_i(chain, ss[i])))]  # noqa: E731
    per = [None] * n
    # 2 aadt
    for i, k in enumerate(secs):
        if k is None or not sidx.sections[k]['aadt']:
            continue
        sec = sidx.sections[k]
        pkey, pkind, plabel = _profile_ref(groups, state, sec['f_system'], sec['urban'])
        route = sec['route'] or ''
        per[i] = add(('aadt', k), lambda sec=sec, pkey=pkey, pkind=pkind, plabel=plabel, route=route: _info(
            'aadt', pkind, sec['aadt_year'], now_year, aadt=round(sec['aadt']), dirAadt=round(_dir_aadt(sec)),
            fclass=sec['f_system'], urban=sec['urban'], dataLanes=sec['lanes'], dirLanes=sec['dir_lanes'],
            truckPct=sec['truck_pct'], semiPct=sec.get('semi_pct'), speedMph=sec['speed_mph'], oneWay=sec['facility'] == 1,
            prof=pkey, profSrc=plabel,
            src=sec.get('src') or f"HPMS {sec['aadt_year'] or ''} {state} section".strip() + (f' (route {route})' if route else '')))
    # 1 detectors and stations
    for det in list(stations) + list(detectors):
        best, bd = None, MATCH_M
        for i, p in enumerate(pts):
            if abs(p[0] - det['lat']) > 0.002 or abs(p[1] - det['lon']) > 0.003:
                continue
            d = dist_m(p, (det['lat'], det['lon']))
            if d < bd and (det.get('bearing') is None or angle_diff(heads[i], det['bearing']) < 50):
                best, bd = i, d
        if best is None:
            continue
        reach = int(3000 / STEP_M) if secs[best] is not None else int(1500 / STEP_M)
        idx = add(('det', det['src']), lambda det=det: _info(
            'detector', 'own', det.get('year'), now_year, dirAadt=det['aadt_dir'], profile=det['profile'],
            src=det['src'], date=det.get('date'), prof='own', profSrc=f"measured at {det['src']}",
            truckPct=det.get('truck_pct'), semiPct=det.get('semi_pct')))
        for j in range(max(0, best - reach), min(n, best + reach + 1)):
            if secs[j] == secs[best]:
                per[j] = idx
    # 3 transfer along the chain, then from nearby sections; 4 default
    matched = [i for i in range(n) if per[i] is not None and infos[per[i]]['res'] in ('aadt', 'detector')]
    need = []
    for i in range(n):
        if per[i] is not None:
            continue
        near = min(matched, key=lambda j: abs(j - i)) if matched else None
        if near is not None and abs(near - i) * STEP_M <= 10000:
            src = infos[per[near]]
            km = abs(near - i) * L / (n - 1) / 1000
            km = next(b for b in (1, 2, 5, 10, 1e9) if km <= b)   # buckets: fewer runs, same meaning
            per[i] = add(('tr', per[near], km), lambda src=src, km=km: _info(
                'transfer', src['profKind'] if src['profKind'] != 'own' else 'state', src.get('year'), now_year,
                dirAadt=src['dirAadt'], aadt=src.get('aadt'), fclass=src.get('fclass'), urban=src.get('urban'),
                prof=src.get('prof'), profile=src.get('profile'), profSrc=src.get('profSrc'),
                truckPct=src.get('truckPct'), semiPct=src.get('semiPct'),
                src=f"{src['src']}, borrowed from within {km:.0f} km along this road"))
            continue
        k, d = sidx.nearest_similar(pts[i][0], pts[i][1], chain.get('fclass') or 2)
        if k is not None and sidx.sections[k]['aadt']:
            sec = sidx.sections[k]
            pkey, pkind, plabel = _profile_ref(groups, state, sec['f_system'], sec['urban'])
            per[i] = add(('trs', k), lambda sec=sec, d=d, pkey=pkey, pkind=pkind, plabel=plabel: _info(
                'transfer', pkind, sec['aadt_year'], now_year, aadt=round(sec['aadt']), dirAadt=round(_dir_aadt(sec)),
                fclass=sec['f_system'], urban=sec['urban'], prof=pkey, profSrc=plabel, truckPct=sec['truck_pct'],
                semiPct=sec.get('semi_pct'),
                src=(sec['src'] + f", {d / 1000:.1f} km away (similar road)") if sec.get('src') else f"HPMS {sec['aadt_year'] or ''} route {sec['route'] or '?'}, {d / 1000:.1f} km away (similar road)"))
            continue
        need.append(i)
    _fill_default(chain, need, per, pts, heads, lanes_at, add, groups, state, now_year, flow)
    # runs: boundaries half way between samples
    runs = []
    for i in range(n):
        s0 = 0.0 if i == 0 else (ss[i - 1] + ss[i]) / 2
        s1 = L if i == n - 1 else (ss[i] + ss[i + 1]) / 2
        if runs and runs[-1][2] == per[i]:
            runs[-1][1] = round(s1, 1)
        else:
            runs.append([round(s0, 1), round(s1, 1), per[i]])
    # drop unused infos (all are used) and record a summary
    chain['data'] = dict(runs=runs, infos=infos)
    km = {}
    for s0, s1, k in runs:
        g = infos[k]['grade']
        km[g] = km.get(g, 0) + (s1 - s0) / 1000
    chain['gradeKm'] = {g: round(v, 1) for g, v in sorted(km.items())}
    return chain


MODEL_STEP = 0.04   # predicted AADT is rounded to 4 % steps, so neighbouring samples share one info


def _fill_default(chain, need, per, pts, heads, lanes_at, add, groups, state, now_year, flow):
    """Tier 4: the flow model's prediction where it can run, else OSM lanes x a typical volume."""
    if not need:
        return
    preds = None
    if flow is not None:
        from . import flowmodel
        ref = chain.get('ref') or ''
        road = []
        for i in need:
            r = flowmodel.road_features(lanes_at(i), (chain.get('fclass') or 2) <= 2, ref)
            r['_ref'] = (ref or chain.get('name') or '').split(';')[0].strip()
            road.append(r)
        # heading in radians, east = 0, north = pi / 2 (compass bearings are clockwise from north)
        preds = flow.predict([pts[i][1] for i in need], [pts[i][0] for i in need],
                             [math.radians(90 - heads[i]) for i in need], road)
        preds = _smooth(need, preds)
    for j, i in enumerate(need):
        ln = lanes_at(i)
        if preds:
            p = preds[j]
            aadt = round(math.exp(round(math.log(p['aadt']) / MODEL_STEP) * MODEL_STEP), -1)
            semi = round(100 * p['semi'])
            pkey, pkind, plabel = _profile_ref(groups, state, chain.get('fclass') or 1, p['urban'])
            per[i] = add(('model', aadt, semi, p['urban'], pkey), lambda aadt=aadt, semi=semi, u=p['urban'], pkey=pkey,
                         pkind=pkind, plabel=plabel: _info(
                'model', 'default' if pkind == 'default' else pkind, flowmodel_year(), now_year,
                aadt=int(aadt), dirAadt=round(aadt * 0.5), urban=u, semiPct=semi, prof=pkey, profSrc=plabel,
                src=f'flow model: predicted from lanes, route, population, places and the motorway network '
                    f'(trained on HPMS 2024; typical error 30 %)'))
            continue
        pkey, pkind, plabel = _profile_ref(groups, state, 1, True)
        per[i] = add(('def', ln), lambda ln=ln, pkey=pkey, pkind=pkind, plabel=plabel: _info(
            'default', 'default' if pkind == 'default' else pkind, None, now_year,
            dirAadt=round(ln * DEFAULT_AADT_PER_LANE[True] * 0.5), prof=pkey, profSrc=plabel,
            src=f'OSM default: {ln} lanes x {DEFAULT_AADT_PER_LANE[True]} veh/day per lane, halved per direction'))


SMOOTH_SAMPLES = 10   # +-1 km at STEP_M 100: the model's point estimates jitter with the local grid cells


def _smooth(need, preds):
    """Median of log AADT over +-SMOOTH_SAMPLES neighbours within each unbroken stretch of model samples, so the
    volume steps at real changes (lanes, cities) and not every few hundred metres."""
    out = [dict(p) for p in preds]
    start = 0
    for j in range(1, len(need) + 1):
        if j == len(need) or need[j] != need[j - 1] + 1:
            seg = range(start, j)
            logs = [math.log(preds[k]['aadt']) for k in seg]
            for n, k in enumerate(seg):
                lo, hi = max(0, n - SMOOTH_SAMPLES), min(len(logs), n + SMOOTH_SAMPLES + 1)
                w = sorted(logs[lo:hi])
                out[k]['aadt'] = math.exp(w[len(w) // 2])
            start = j
    return out


def flowmodel_year():
    return 2024   # the year of the HPMS counts the model was trained on


def _seg_i(chain, s):
    ss = chain['s']
    lo, hi = 0, len(ss) - 1
    while hi - lo > 1:
        mid = (lo + hi) // 2
        if ss[mid] <= s:
            lo = mid
        else:
            hi = mid
    return lo


def station_list(stations_prof, locations, state, groups):
    """TMAS stations with a location in `state` as detector dicts (bearing from the TMAS direction code)."""
    out = []
    for key, sp in stations_prof.items():
        st, sid, d = key
        if st != state or key not in locations or d in (0, 9):
            continue
        lat, lon = locations[key]
        years = sp['years']
        out.append(dict(lat=lat, lon=lon, bearing=DIR_BEARING.get(d), aadt_dir=sp['aadt_dir'], profile=sp['profile'],
                        src=f'TMAS station {sid} ({st})', date=f'{years[0]}..{years[-1]}' if years else '',
                        year=years[-1] if years else None))
    return out


def detector_list(dets):
    out = []
    for k, d in dets.items():
        yr = None
        for tok in str(d.get('date', '')).replace('..', ' ').replace('-', ' ').split():
            if tok.isdigit() and len(tok) == 4:
                yr = max(yr or 0, int(tok))
        out.append(dict(lat=d['lat'], lon=d['lon'], bearing=d['bearing'], aadt_dir=d['aadt_dir'], profile=d['profile'],
                        src=d['source'], date=d.get('date'), year=yr))
    return out
