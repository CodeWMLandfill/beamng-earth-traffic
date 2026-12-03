#!/usr/bin/env python3
"""Builds Finnish motorway and dual-carriageway data in the same format as the US data (tools/build_us.py): OSM
motorways and one-way trunk roads, with Fintraffic Digitraffic TMS (LAM) stations as detectors. Each station records
every vehicle with its class, so volumes, hourly profiles, truck and semi (combination truck) shares all come from the
same counts. Days are sampled across the year (see usdata/digitraffic.py); only stations next to a dual carriageway
are fetched.

    python tools/build_fi.py --osm-pbf finland-latest.osm.pbf               # ~30-60 min, day summaries cached
    python tools/build_fi.py --osm-pbf finland-latest.osm.pbf --data-year 2025

OSM extract: https://download.openstreetmap.fr/extracts/europe/finland-latest.osm.pbf
Output: region "FI" next to the US data (mod/hwTraffic/us/ by default). Licences: Digitraffic CC BY 4.0, OSM ODbL.
"""
import argparse
import datetime
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from build_gb import build_region, load_chains, place_points  # noqa: E402
from build_us import load_json, write_json  # noqa: E402
from usdata import digitraffic  # noqa: E402

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
REGION = 'FI'
SNAP_M = 120
ATTRIBUTION = ['Road geometry, lanes, speed limits, ramps: (c) OpenStreetMap contributors, ODbL 1.0',
               'Volumes, hourly profiles, truck and semi shares: Fintraffic / digitraffic.fi TMS stations, CC BY 4.0']


def near_chains(chains, stations):
    """Stations that sit on a dual carriageway of their road, in either direction."""
    pts = [dict(id=str(s['id']), road=s['road'], dir=str(d), bearing=s[f'bearing{d}'], lat=s['lat'], lon=s['lon'],
                both=False, link_km=1.0) for s in stations for d in (1, 2)]
    placed = place_points(chains, pts, by_ref=True, snap_m=SNAP_M)
    ids = {p['id'] for lst in placed.values() for _, p in lst}
    return [s for s in stations if str(s['id']) in ids]


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument('--osm-pbf', required=True)
    ap.add_argument('--data-year', type=int, help='year to sample (default: last year)')
    ap.add_argument('--workers', type=int, default=8)
    ap.add_argument('--simplify', type=float, default=1.0)
    ap.add_argument('--out', default=os.path.join(ROOT, 'mod', 'hwTraffic', 'us'))
    ap.add_argument('--cache', default=os.path.join(ROOT, 'dist', 'fi_cache'))
    ap.add_argument('--year', type=int, default=datetime.date.today().year)
    a = ap.parse_args(argv)
    year = a.data_year or a.year - 1
    print(f'== {REGION} (Finland, motorways and dual carriageways)')
    chains = load_chains(a.osm_pbf, True, a.simplify)
    stations = near_chains(chains, digitraffic.list_stations(a.cache))
    days = digitraffic.sample_days(year)
    print(f'  Digitraffic: {len(stations)} stations on dual carriageways, {len(days)} sample days in {year}')
    summary = digitraffic.summarise(digitraffic.fetch(stations, days, a.cache, a.workers))
    points, dets = digitraffic.points(stations, summary)
    profiles = load_json(os.path.join(a.out, 'profiles.json'), {'v': 1, 'groups': {}})
    profiles['groups'].update(digitraffic.group_profiles(stations, summary, REGION))
    profiles['built'] = datetime.date.today().isoformat()
    write_json(os.path.join(a.out, 'profiles.json'), profiles)
    # Finnish dual carriageways are motorway grade (moottoritie / moottoriliikennetie): one class
    return build_region(a, REGION, dict(country='FI', name='Finland'), chains, points, dets, profiles['groups'],
                        ATTRIBUTION, by_ref=True, snap_m=SNAP_M, cls_of=lambda c: 1,
                        src_fmt=lambda p: f"{p['src']}, {p['year']}")


if __name__ == '__main__':
    main()
