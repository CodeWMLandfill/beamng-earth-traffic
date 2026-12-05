#!/usr/bin/env python3
"""Builds the German Autobahn data in the same format as the US data (tools/build_us.py): every Autobahn carriageway
from OpenStreetMap, with BASt permanent counting stations (hourly counts per direction for a whole year, trucks and,
at 8+1 classifier stations, articulated trucks counted separately). Each station-direction is a detector with its own
hourly profile and carries its volume and truck shares along the Autobahn to half way to the next station.

    python tools/build_de.py --osm-pbf germany-latest.osm.pbf            # downloads BASt 2025 (~270 MB)
    python tools/build_de.py --osm-pbf germany-latest.osm.pbf --b-roads  # + dual-carriageway Bundesstrassen (~150 MB)
    python tools/build_de.py --osm-pbf germany-latest.osm.pbf --year-data 2025 --stations Jawe2025.csv \\
        --hourly 2025_A_S.zip --hourly 2025_B_S.zip --b-roads

Output: region "DEU" in the same folder as the US data (mod/hwTraffic/us/ by default). Licences: BASt data
dl-de/by-2-0 (Bundesanstalt fuer Strassen- und Verkehrswesen), OSM ODbL.
OSM extract: https://download.openstreetmap.fr/extracts/europe/germany-latest.osm.pbf (or Geofabrik's).
"""
import argparse
import datetime
import json
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from build_gb import build_region, chain_refs, load_chains  # noqa: E402
from build_us import load_json, write_json  # noqa: E402
from usdata import bast  # noqa: E402

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
REGION = 'DEU'   # not DE: that is Delaware's key in the same us/ folder
ATTRIBUTION = ['Road geometry, lanes, speed limits, ramps: (c) OpenStreetMap contributors, ODbL 1.0',
               'Volumes, hourly profiles, truck and semi shares: Bundesanstalt fuer Strassen- und Verkehrswesen (BASt) '
               'automatic counting stations, dl-de/by-2-0']


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument('--osm-pbf', required=True)
    ap.add_argument('--year-data', type=int, default=2025, help='BASt year (published mid the following year)')
    ap.add_argument('--stations', help='Jawe<year>.csv station list (downloaded if not given)')
    ap.add_argument('--hourly', action='append', help='<year>_A_S.zip / _B_S.zip hourly values (downloaded if not given)')
    ap.add_argument('--b-roads', action='store_true', help='also Bundesstrassen: one-way (dual carriageway) OSM trunk '
                    'roads and the BASt B-road stations')
    ap.add_argument('--simplify', type=float, default=1.0)
    ap.add_argument('--out', default=os.path.join(ROOT, 'mod', 'hwTraffic', 'us'))
    ap.add_argument('--cache', default=os.path.join(ROOT, 'dist', 'de_cache'))
    ap.add_argument('--year', type=int, default=datetime.date.today().year)
    a = ap.parse_args(argv)
    kinds = ['A', 'B'] if a.b_roads else ['A']
    print(f'== {REGION} (Germany, {"Autobahn and Bundesstrassen" if a.b_roads else "Autobahn"})')
    stations_csv, hourly_zips = a.stations, a.hourly
    if not (a.stations and a.hourly):
        got = bast.download(a.year_data, kinds, a.cache)
        stations_csv = stations_csv or got['stations']
        hourly_zips = hourly_zips or [got[k] for k in kinds]
    stations = bast.read_stations(stations_csv, tuple(kinds))
    summary = os.path.join(a.cache, f'bast_{a.year_data}_{"".join(kinds)}_hourly_summary.json')
    if os.path.exists(summary):
        with open(summary) as f:
            hourly = {tuple(k.split('|')[:1]) + (int(k.split('|')[1]),): v for k, v in json.load(f).items()}
        print(f'  BASt: {len(hourly)} station-directions from {summary}')
    else:
        hourly = bast.read_hourly(hourly_zips, stations)
        os.makedirs(a.cache, exist_ok=True)
        with open(summary, 'w') as f:
            json.dump({f'{k[0]}|{k[1]}': v for k, v in hourly.items()}, f)
    points, dets = bast.points(stations, hourly)
    profiles = load_json(os.path.join(a.out, 'profiles.json'), {'v': 1, 'groups': {}})
    profiles['groups'].update(bast.group_profiles(stations, hourly, REGION))
    profiles['built'] = datetime.date.today().isoformat()
    write_json(os.path.join(a.out, 'profiles.json'), profiles)
    chains = load_chains(a.osm_pbf, a.b_roads, a.simplify)
    return build_region(a, REGION, dict(country='DE', name='Germany'), chains, points, dets, profiles['groups'],
                        ATTRIBUTION, by_ref=True, snap_m=150,
                        cls_of=lambda c: 1 if any(r.startswith('A') for r in chain_refs(c)) else 2,
                        src_fmt=lambda p: f"{p['src']}, {p['year']}")


if __name__ == '__main__':
    main()
