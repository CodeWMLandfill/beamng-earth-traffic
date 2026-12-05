#!/usr/bin/env python3
"""Builds the Great Britain highway data in the same format as the US data (tools/build_us.py), so the mod loads it
by location the same way: every motorway carriageway (and, with --trunk, every dual-carriageway trunk road) from
OpenStreetMap, with
  * volumes from DfT road traffic statistics (AADF per count point and direction, newest year, with vehicle types:
    the share of trucks and of articulated trucks, "semis", is kept per piece of road),
  * hour-by-hour profiles from National Highways WebTRIS loop sites (15-minute counts, weekday / saturday / sunday),
    and the sampled WebTRIS sites themselves as detectors (own profile and length-band truck share).

    python tools/build_gb.py --osm-pbf united_kingdom-latest.osm.pbf            # motorways
    python tools/build_gb.py --osm-pbf united_kingdom-latest.osm.pbf --trunk    # + trunk dual carriageways

Output: region "GB" in the same folder as the US data (mod/hwTraffic/us/ by default): GB/index.json, GB/<id>.json,
GB entries in index.json and profiles.json (groups 'GB|1|U' motorway, 'GB|2|U' A road).

Licences: DfT statistics and WebTRIS are Open Government Licence v3.0; OSM is ODbL 1.0 (written into every file).
The OSM extract: https://download.openstreetmap.fr/extracts/europe/united_kingdom-latest.osm.pbf (or Geofabrik's).
"""
import argparse
import datetime
import glob
import json
import os
import sys
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from build_us import chain_file, load_json, write_json  # noqa: E402
from usdata import conflate, dft, osm, webtris  # noqa: E402
from usdata.common import STATES, angle_diff, bbox, seg_project, to_xy  # noqa: E402
from usdata.osm import heading_at, point_at  # noqa: E402

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
REGION = 'GB'
ATTRIBUTION = ['Road geometry, lanes, speed limits, ramps: (c) OpenStreetMap contributors, ODbL 1.0',
               'AADF and vehicle types: DfT road traffic statistics, Open Government Licence v3.0',
               'Hourly profiles and length bands: National Highways WebTRIS, Open Government Licence v3.0']
SNAP_M = 250          # a count point belongs to a carriageway within this distance
MAX_DIR_DEG = 80      # and whose heading is within this of the count point's direction of travel
MIN_REACH_M = 1500    # a count point covers at least this far each way along its road (then half its link)
MAX_REACH_M = 15000


def project(chain, lat, lon):
    """Nearest point of a chain: (s, distance m, heading there)."""
    best = (None, 1e18, None)
    pts, ss = chain['points'], chain['s']
    for i in range(len(pts) - 1):
        a, b = pts[i], pts[i + 1]
        if not (min(a[0], b[0]) - 0.004 <= lat <= max(a[0], b[0]) + 0.004 and
                min(a[1], b[1]) - 0.006 <= lon <= max(a[1], b[1]) + 0.006):
            continue
        t, d, _ = seg_project((0.0, 0.0), to_xy(a, lat, lon), to_xy(b, lat, lon))
        if d < best[1]:
            best = (ss[i] + t * (ss[i + 1] - ss[i]), d, heading_at(chain, ss[i] + t * (ss[i + 1] - ss[i])))
    return best


def sub_line(chain, s0, s1):
    pts = [point_at(chain, s0)]
    pts += [p for p, s in zip(chain['points'], chain['s']) if s0 < s < s1]
    pts.append(point_at(chain, s1))
    return pts


def chain_refs(chain):
    return set(r.replace(' ', '').upper() for r in str(chain['ref']).split(';') if r.strip())


def place_points(chains, points, by_ref=True, snap_m=SNAP_M):
    """Count points onto chains -> {chain index: [(s, point)]}. A point goes to every carriageway it fits (same road
    number unless by_ref is False, within snap_m, heading with the direction of travel; a 'both directions' point
    fits both carriageways, at half its flow)."""
    by_road = {}
    for p in points:
        by_road.setdefault(p['road'] if by_ref else '', []).append(p)
    placed, used = {}, set()
    for ci, c in enumerate(chains):
        cand = [p for r in chain_refs(c) for p in by_road.get(r, [])] if by_ref else by_road.get('', [])
        bb = c['bbox']
        for p in cand:
            if not (bb[0] - 0.003 <= p['lat'] <= bb[2] + 0.003 and bb[1] - 0.005 <= p['lon'] <= bb[3] + 0.005):
                continue
            s, d, h = project(c, p['lat'], p['lon'])
            if s is None or d > snap_m:
                continue
            if p['bearing'] is not None and angle_diff(h, p['bearing']) > MAX_DIR_DEG:
                continue
            placed.setdefault(ci, []).append((s, d, p))
            used.add((p['id'], p['dir']))
    # one point per carriageway position: if a point fits two parallel chains, keep the nearer (dual-chain roads)
    best_for = {}
    for ci, lst in placed.items():
        for s, d, p in lst:
            k = (p['id'], p['dir'])
            if k not in best_for or d < best_for[k][0] - 5:
                best_for[k] = (d, ci)
    out = {}
    for ci, lst in placed.items():
        keep = sorted(((s, p) for s, d, p in lst if (p['both'] and not p.get('nearest_only')) or
                       best_for[(p['id'], p['dir'])][1] == ci or d <= best_for[(p['id'], p['dir'])][0] + 5),
                      key=lambda x: x[0])
        if keep:
            out[ci] = keep
    print(f'  count points: {len(used)} of {len(points)} station / count point directions placed on {len(out)} carriageways')
    return out


def sections_for(chain, placed, cls, region=REGION, src_fmt=None):
    """Pseudo HPMS sections along the chain, one per count point, reaching half way to its neighbours (at least
    MIN_REACH_M, at most half its link + 1 km, capped at MAX_REACH_M); gaps are left to conflate's transfer rules."""
    out = []
    L = chain['length_m']
    for k, (s, p) in enumerate(placed):
        reach = min(MAX_REACH_M, max(MIN_REACH_M, p['link_km'] * 500 + 1000))
        lo = max(0.0, s - reach, (placed[k - 1][0] + s) / 2 if k > 0 else -1)
        hi = min(L, s + reach, (placed[k + 1][0] + s) / 2 if k + 1 < len(placed) else L + 1)
        if hi - lo < 20:
            continue
        flow = p['aadf'] / 2 if p['both'] else p['aadf']
        part = sub_line(chain, lo, hi)
        how = 'counted' if p['counted'] else 'estimated'
        out.append(dict(
            parts=[part], bbox=bbox(part), f_system=cls, aadt=flow, aadt_year=p['year'], year=p['year'],
            facility=1, lanes=None, dir_lanes=None, urban=None, speed_mph=None, route=p['road'], dir_factor=None,
            k_factor=None, truck_pct=p['truck_pct'], semi_pct=p['semi_pct'], state=region, directed=True,
            src=src_fmt(p) if src_fmt else f"DfT AADF {p['year']} count point {p['id']} ({p['road']} {p['dir']}, {how})"))
    return out


def chain_class(chain):
    refs = chain_refs(chain)
    return 1 if any(r.startswith('M') or r.endswith('(M)') for r in refs) else 2


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument('--osm-pbf', required=True, help='a .osm.pbf covering Great Britain (pip install osmium)')
    ap.add_argument('--trunk', action='store_true', help='also dual-carriageway trunk roads')
    ap.add_argument('--dft', help='dft_traffic_counts_aadf_by_direction .zip or .csv (downloaded if not given)')
    ap.add_argument('--no-webtris', action='store_true')
    ap.add_argument('--webtris-spacing', type=float, default=12.0, help='km between sampled sites on a road')
    ap.add_argument('--simplify', type=float, default=1.0)
    ap.add_argument('--out', default=os.path.join(ROOT, 'mod', 'hwTraffic', 'us'))
    ap.add_argument('--cache', default=os.path.join(ROOT, 'dist', 'gb_cache'))
    ap.add_argument('--year', type=int, default=datetime.date.today().year)
    a = ap.parse_args(argv)
    built = time.strftime('%Y-%m-%d')
    print(f'== {REGION} (Great Britain)')
    points = dft.read_points(a.dft or dft.download(a.cache))
    profiles = load_json(os.path.join(a.out, 'profiles.json'), {'v': 1, 'groups': {}})
    dets = []
    summaries = {}
    if not a.no_webtris:
        sites = webtris.sample_sites(webtris.list_sites(a.cache), a.webtris_spacing)
        start, end = webtris.default_window()
        print(f'  WebTRIS: {len(sites)} sampled sites, {start} .. {end}')
        summaries = webtris.fetch_sites(sites, start, end, a.cache)
        groups = webtris.group_profiles(sites, summaries, REGION)
        profiles['groups'].update(groups)
        profiles['built'] = built
        dets = webtris.to_detectors(sites, summaries)
        print(f'  WebTRIS: {len(dets)} usable sites; mean length bands {webtris.mean_bands(summaries)}')
        write_json(os.path.join(a.out, 'profiles.json'), profiles)
    chains = load_chains(a.osm_pbf, a.trunk, a.simplify)
    return build_region(a, REGION, dict(country='GB', name='Great Britain'), chains, points, dets, profiles['groups'],
                        ATTRIBUTION)


def load_chains(pbf, trunk, simplify, bb=None):
    nodes, ways = osm.load_pbf(pbf, trunk, bb)
    print(f'  OSM: {len(nodes)} nodes, {len(ways)} ways')
    chains = osm.build_chains(nodes, ways, trunk, simplify)
    print(f'  chains: {len(chains)}, {sum(c["length_m"] for c in chains) / 1000:.0f} km')
    return chains


def export_stations(path, region, chains, placed, dets):
    """One JSON line per placed count point, with the road it sits on (OSM lanes, speed, ref, class) and, where the
    same place has an hourly detector, its profile: training rows for a fallback flow model (not shipped)."""
    det_at = {}
    for d in dets:
        det_at.setdefault((round(d['lat'], 3), round(d['lon'], 3)), []).append(d)
    os.makedirs(os.path.dirname(path), exist_ok=True)
    n = 0
    with open(path, 'w') as f:
        for ci, lst in placed.items():
            c = chains[ci]
            for s, p in lst:
                i = max(0, min(len(c['lanes']) - 1, osm._seg(c['s'], s)))
                near = [d for d in det_at.get((round(p['lat'], 3), round(p['lon'], 3)), [])
                        if d.get('bearing') is None or p.get('bearing') is None or
                        angle_diff(d['bearing'], p['bearing']) < 50]
                row = dict(region=region, id=p['id'], dir=p['dir'], road=p['road'], lat=p['lat'], lon=p['lon'],
                           year=p['year'], counted=p.get('counted'), dirAadt=p['aadf'] / 2 if p['both'] else p['aadf'],
                           both=p['both'], truckPct=p.get('truck_pct'), semiPct=p.get('semi_pct'),
                           chainRef=c['ref'], chainName=c['name'], fclass=c.get('fclass'), lanes=c['lanes'][i],
                           speedKmh=c['speed_kmh'][i], s=round(s), chainLength=round(c['length_m']),
                           rampsWithin2km=sum(1 for r in c['ramps'] if abs(r.get('s_m', 0) - s) < 2000),
                           profile=near[0]['profile'] if near else None)
                f.write(json.dumps(row) + '\n')
                n += 1
    print(f'  wrote {n} station rows to {path}')


def build_region(a, region, meta, chains, points, dets, groups, attribution, by_ref=True, snap_m=SNAP_M,
                 cls_of=chain_class, src_fmt=None):
    """Count points + detectors onto the chains of one region, conflated and written as <out>/<region>/ with an entry
    in <out>/index.json. points: see place_points; dets: detector dicts (conflate)."""
    if region in STATES:     # regions share us/ (and profile group keys) with the US states: DE is Delaware
        raise SystemExit(f'region key {region!r} is a US state code; pick another (Germany is DEU)')
    built = time.strftime('%Y-%m-%d')
    placed = place_points(chains, points, by_ref, snap_m)
    sections = []
    for ci, c in enumerate(chains):
        c['fclass'] = cls_of(c)
        sections.extend(sections_for(c, placed.get(ci, []), c['fclass'], region, src_fmt))
    print(f'  sections: {len(sections)} from count points')
    if getattr(a, 'cache', None):
        export_stations(os.path.join(a.cache, f'{region}_stations.jsonl'), region, chains, placed, dets)
    sidx = conflate.SectionIndex(sections)
    by_road_dets = {}
    for d in dets:
        by_road_dets.setdefault(d['road'] if by_ref else '', []).append(d)
    out_dir = os.path.join(a.out, region)
    for old in glob.glob(os.path.join(out_dir, '*.json')):
        os.remove(old)
    entries, grade_km, t0 = [], {}, time.time()
    for k, c in enumerate(sorted(chains, key=lambda c: -c['length_m'])):
        if by_ref:
            cd = [d for r in chain_refs(c) for d in by_road_dets.get(r, [])]
        else:
            bb = c['bbox']
            cd = [d for d in by_road_dets.get('', []) if bb[0] - 0.002 <= d['lat'] <= bb[2] + 0.002 and
                  bb[1] - 0.003 <= d['lon'] <= bb[3] + 0.003]
        conflate.conflate_chain(c, sidx, groups, [], cd, region, a.year)
        cid = f'{region}{k + 1:04d}'
        cf = chain_file(c, region, cid, built)
        cf['attribution'] = attribution
        write_json(os.path.join(out_dir, cid + '.json'), cf)
        entries.append(dict(id=cid, ref=c['ref'], name=c['name'], direction=c['direction'],
                            bbox=[round(x, 5) for x in c['bbox']], length_m=round(c['length_m']), file=cid + '.json',
                            gradeKm=c['gradeKm']))
        for g, km in c['gradeKm'].items():
            grade_km[g] = grade_km.get(g, 0) + km
        if (k + 1) % 200 == 0:
            print(f'  conflated {k + 1}/{len(chains)} chains ({time.time() - t0:.0f} s)', flush=True)
    write_json(os.path.join(out_dir, 'index.json'), dict(v=1, state=region, built=built, attribution=attribution,
                                                         chains=entries))
    km = sum(e['length_m'] for e in entries) / 1000
    print(f'  {region}: {len(entries)} chains, {km:.0f} km; km by grade: ' +
          ', '.join(f'{g} {v:.0f}' for g, v in sorted(grade_km.items())))
    bb = [min(e['bbox'][0] for e in entries), min(e['bbox'][1] for e in entries),
          max(e['bbox'][2] for e in entries), max(e['bbox'][3] for e in entries)]
    index = load_json(os.path.join(a.out, 'index.json'), {'v': 1, 'states': {}})
    entry = dict(bbox=bb, chains=len(entries), km=round(km), gradeKm={g: round(v) for g, v in sorted(grade_km.items())},
                 built=built, file=f'{region}/index.json', countPoints=len(sections), detectors=len(dets))
    entry.update(meta)
    index['states'][region] = entry
    index['built'] = built
    write_json(os.path.join(a.out, 'index.json'), index)
    print(f'\nwrote {a.out}')
    return index


if __name__ == '__main__':
    main()
