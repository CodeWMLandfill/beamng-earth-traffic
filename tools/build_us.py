#!/usr/bin/env python3
"""Builds the all-US highway data the mod loads by location: every motorway carriageway in a state from OpenStreetMap,
with traffic volumes from FHWA HPMS, hour-by-hour profiles from FHWA TMAS, and optional state detector counts
(PeMS and others), each piece of road tagged with its source and a quality grade. Run it on your PC: the data hosts
are not reachable from where the mod was written. Python 3.8+, standard library only (plus `pip install osmium` for
.osm.pbf files).

    python tools/build_us.py --state WA                     # download what it can, build Washington
    python tools/build_us.py --state WA --state OR          # several states
    python tools/build_us.py --all                          # every state (hours; big states want --osm-pbf)
    python tools/build_us.py --state WA --tmas tmas/        # + TMAS profiles from the monthly zips in tmas/
    python tools/build_us.py --state CA --osm-pbf california-latest.osm.pbf --detectors pems.csv

Output (mod/hwTraffic/us/ by default; copy the folder to <user folder>/settings/hwTraffic/us/ for the zip build):
    index.json             states, their bounding boxes, km of road and km per grade
    profiles.json          TMAS hourly profiles per state / class / area type
    <ST>/index.json        the state's chains (one-way carriageways): ref, direction, bounding box, file
    <ST>/<id>.json         one chain: points, lanes, speeds, ramps, data runs (source, resolution, year, grade)

Licences: HPMS and TMAS are US government works (public domain). OSM is ODbL 1.0: the chain files are a derived
database and must keep "(c) OpenStreetMap contributors" (written into every file). PeMS and other state feeds have
their own terms: check them before you publish a build that includes them.
See docs/US_DATA.md for the downloads and a walk-through.
"""
import argparse
import datetime
import glob
import json
import os
import sys
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from usdata import conflate, feeds, flowmodel, hpms, osm, tmas  # noqa: E402
from usdata.common import STATES, NetError  # noqa: E402

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
ATTRIBUTION = ['Road geometry, lanes, speed limits, ramps: (c) OpenStreetMap contributors, ODbL 1.0',
               'AADT, lanes, class: FHWA Highway Performance Monitoring System (public domain)',
               'Hourly profiles: FHWA Travel Monitoring Analysis System (public domain)']


def expand(paths):
    out = []
    for p in paths or []:
        g = glob.glob(p)
        out.extend(sorted(g) if g else [p])
    return out


def load_json(path, default):
    try:
        with open(path, encoding='utf-8') as f:
            return json.load(f)
    except (OSError, ValueError):
        return default


def write_json(path, data):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, 'w', newline='\n') as f:
        json.dump(data, f, separators=(',', ':'))


def chain_file(c, state, cid, built):
    return dict(v=1, id=cid, state=state, ref=c['ref'], name=c['name'], direction=c['direction'], bearing=c['bearing'],
                length_m=round(c['length_m'], 1), bbox=[round(x, 5) for x in c['bbox']], built=built,
                attribution=ATTRIBUTION, points=[[round(p[0], 6), round(p[1], 6)] for p in c['points']],
                s=[round(x, 1) for x in c['s']], lanes=c['lanes'], speed_kmh=[round(x, 1) for x in c['speed_kmh']],
                ramps=c['ramps'], data=c['data'], gradeKm=c['gradeKm'], osmWays=len(c['osmWays']))


def build_state(st, a, groups, station_prof, station_loc, dets, built, now_year):
    print(f'\n== {st} ({STATES[st][1]})')
    classes = [int(x) for x in a.classes.split(',')]
    sections = []
    if not a.no_hpms:
        if a.hpms:
            for p in expand(a.hpms):
                sections.extend(hpms.read_file(p))
        else:
            try:
                sections = hpms.download_state(st, classes, a.hpms_year, a.cache)
            except NetError as e:
                print(f'  HPMS download failed ({e}).\n  Download the state from data.transportation.gov yourself '
                      '(see docs/US_DATA.md) and pass --hpms <file>. Carrying on with OSM defaults.')
        sections = [s for s in sections if (s['state'] in (None, st)) and (s['f_system'] or 9) in classes]
    print(f'  HPMS: {len(sections)} sections ({sum(1 for s in sections if s["aadt"])} with AADT)')
    tiled = False
    if a.osm_file:
        nodes, ways = osm.load_json(expand(a.osm_file))
        tiled = len(a.osm_file) > 1 or any(ch in ''.join(a.osm_file) for ch in '*?')
    elif a.osm_pbf:
        nodes, ways = osm.load_pbf(a.osm_pbf, a.trunk)
    else:
        try:
            if a.osm_tiles:
                raise NetError('tiles asked for')
            nodes, ways = osm.load_overpass(st, a.trunk, a.cache, quiet_fail=bool(sections))
        except NetError as e:
            if not sections:
                raise
            print(f'  OSM {st}: the whole-state query did not come through ({str(e).splitlines()[0]}); '
                  'asking for small tiles instead')
            nodes, ways = osm.load_overpass_tiles(st, osm.tile_cells(sections), a.trunk, a.cache)
            tiled = True
    if tiled and sections:
        n0 = len(ways)
        nodes, ways = osm.near_sections(nodes, ways, sections)
        print(f'  OSM: kept {len(ways)} of {n0} ways near {st} HPMS sections (tiles reach over the state line)')
    print(f'  OSM: {len(nodes)} nodes, {len(ways)} ways')
    chains = osm.build_chains(nodes, ways, a.trunk, a.simplify)
    print(f'  chains: {len(chains)}, {sum(c["length_m"] for c in chains) / 1000:.0f} km')
    sidx = conflate.SectionIndex(sections)
    stations = conflate.station_list(station_prof, station_loc, st, groups)
    detectors = conflate.detector_list(dets)
    out_dir = os.path.join(a.out, st)
    for old in glob.glob(os.path.join(out_dir, '*.json')):
        os.remove(old)
    flow = None
    if not a.no_flow_model and chains:
        try:
            flow = flowmodel.FlowModel(chains, a.cache)
        except flowmodel.Unavailable as e:
            print(f'  flow model not used ({e}); road with no data nearby gets the OSM default')
    entries, grade_km, t0 = [], {}, time.time()
    for k, c in enumerate(sorted(chains, key=lambda c: -c['length_m'])):
        c['fclass'] = 3 if a.trunk else 2
        conflate.conflate_chain(c, sidx, groups, stations, detectors, st, now_year, flow)
        cid = f'{st}{k + 1:04d}'
        write_json(os.path.join(out_dir, cid + '.json'), chain_file(c, st, cid, built))
        entries.append(dict(id=cid, ref=c['ref'], name=c['name'], direction=c['direction'],
                            bbox=[round(x, 5) for x in c['bbox']], length_m=round(c['length_m']), file=cid + '.json',
                            gradeKm=c['gradeKm']))
        for g, km in c['gradeKm'].items():
            grade_km[g] = grade_km.get(g, 0) + km
        if (k + 1) % 50 == 0:
            print(f'  conflated {k + 1}/{len(chains)} chains ({time.time() - t0:.0f} s)')
    write_json(os.path.join(out_dir, 'index.json'), dict(v=1, state=st, built=built, attribution=ATTRIBUTION,
                                                         chains=entries))
    km = sum(e['length_m'] for e in entries) / 1000
    print(f'  {st}: {len(entries)} chains, {km:.0f} km; km by grade: ' +
          ', '.join(f'{g} {v:.0f}' for g, v in sorted(grade_km.items())))
    bb = [min(e['bbox'][0] for e in entries), min(e['bbox'][1] for e in entries),
          max(e['bbox'][2] for e in entries), max(e['bbox'][3] for e in entries)] if entries else None
    return dict(bbox=bb, chains=len(entries), km=round(km), gradeKm={g: round(v) for g, v in sorted(grade_km.items())},
                built=built, file=f'{st}/index.json', hpms=len(sections), tmasStations=len(stations),
                detectors=len(detectors))


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument('--state', action='append', help='two-letter state code; repeat for several')
    ap.add_argument('--all', action='store_true', help='every state and DC')
    ap.add_argument('--osm-file', action='append',
                    help='saved Overpass answer(s) (JSON, globs ok: tiles are merged) for the one state given')
    ap.add_argument('--osm-tiles', action='store_true',
                    help='skip the whole-state Overpass query and ask for 0.5-degree tiles where HPMS has roads')
    ap.add_argument('--osm-pbf', help='a Geofabrik .osm.pbf for the one state given (pip install osmium)')
    ap.add_argument('--trunk', action='store_true', help='also divided trunk roads (expressways tagged trunk)')
    ap.add_argument('--hpms', action='append', help='HPMS file(s): GeoJSON, or a WGS84 shapefile (.shp/.zip); a '
                    'national file is fine, sections are filtered by state')
    ap.add_argument('--hpms-year', type=int, default=2024)
    ap.add_argument('--no-hpms', action='store_true')
    ap.add_argument('--classes', default='1,2', help='HPMS functional classes to use (1 interstate, 2 other '
                    'freeway/expressway, 3 other principal arterial)')
    ap.add_argument('--tmas', action='append', help='TMAS monthly volume zips / folders (globs ok)')
    ap.add_argument('--tmas-api', type=int, metavar='YEAR',
                    help='download TMAS volumes for the states built from data.transportation.gov (2021-2023), '
                         'when FHWA\'s TMAS page is out of reach; gives state profiles, no station locations')
    ap.add_argument('--tmas-stations', action='append', help='TMAS station files / zips, for station locations')
    ap.add_argument('--detectors', action='append', help='detector CSV(s) (see tools/usdata/feeds.py)')
    ap.add_argument('--no-flow-model', action='store_true', help='road with no data nearby gets lanes x a typical '
                    'volume instead of the flow model (which needs numpy scipy rasterio pyarrow and the network)')
    ap.add_argument('--simplify', type=float, default=1.0, help='geometry simplification tolerance, m')
    ap.add_argument('--out', default=os.path.join(ROOT, 'mod', 'hwTraffic', 'us'))
    ap.add_argument('--cache', default=os.path.join(ROOT, 'dist', 'us_cache'))
    ap.add_argument('--year', type=int, default=datetime.date.today().year, help='"now" for the data-age score')
    a = ap.parse_args(argv)
    states = sorted(STATES) if a.all else [s.upper() for s in (a.state or [])]
    if not states:
        ap.error('give --state XX (repeatable) or --all')
    bad = [s for s in states if s not in STATES]
    if bad:
        ap.error(f'unknown state code(s): {bad}')
    if (a.osm_file or a.osm_pbf) and len(states) > 1:
        ap.error('--osm-file / --osm-pbf hold one state: build one state per run with them')
    built = time.strftime('%Y-%m-%d')
    # profiles: every state's stations feed the national fallback, so read TMAS once for all states
    profiles = load_json(os.path.join(a.out, 'profiles.json'), {'v': 1, 'groups': {}})
    station_prof, station_loc = {}, {}
    if a.tmas or a.tmas_api:
        print('Reading TMAS volumes...')
        acc = tmas.read_volumes(expand(a.tmas)) if a.tmas else {}
        for st in states if a.tmas_api else []:
            acc.update(tmas.download_state_volumes(st, a.tmas_api, a.cache))
        station_prof = tmas.station_profiles(acc)
        groups = tmas.group_profiles(station_prof)
        profiles['groups'].update(groups)
        profiles['built'] = built
        print(f'  TMAS: {len(station_prof)} station-directions, {len(groups)} profile groups')
        if a.tmas_stations:
            station_loc = tmas.read_stations(expand(a.tmas_stations))
        write_json(os.path.join(a.out, 'profiles.json'), profiles)
        # station profiles + locations for later runs without --tmas (builder cache, not shipped)
        write_json(os.path.join(a.cache, 'tmas_stations.json'),
                   [[list(k), v, station_loc.get(k)] for k, v in station_prof.items()])
    else:
        cached = load_json(os.path.join(a.cache, 'tmas_stations.json'), [])
        for k, v, loc in cached:
            station_prof[tuple(k)] = v
            if loc:
                station_loc[tuple(k)] = tuple(loc)
        if cached:
            print(f'TMAS: {len(cached)} station-directions from the cache of an earlier run')
    dets = {}
    for p in a.detectors or []:
        dets.update(feeds.read_detectors(p))
    index = load_json(os.path.join(a.out, 'index.json'), {'v': 1, 'states': {}})
    for st in states:
        try:
            index['states'][st] = build_state(st, a, profiles['groups'], station_prof, station_loc, dets, built, a.year)
        except NetError as e:
            print(f'  {st} STOPPED: {e}')
            if len(states) == 1:
                raise
        index['built'] = built
        index['attribution'] = ATTRIBUTION
        write_json(os.path.join(a.out, 'index.json'), index)
    print(f'\nwrote {os.path.relpath(a.out, ROOT) if a.out.startswith(ROOT) else a.out}')
    return index


if __name__ == '__main__':
    try:
        main()
    except NetError as e:
        print(f'\nSTOPPED: {e}')
        sys.exit(2)
    except KeyboardInterrupt:
        print('\nstopped')
        sys.exit(130)
