#!/usr/bin/env python3
"""Builds Australian highway data in the same format as the US data (tools/build_us.py), region by region.

  AU-NSW  New South Wales: Transport for NSW permanent stations (hourly counts per day, light / heavy vehicles),
          averaged over the last two full years without public holidays; every station-direction is a detector with
          its own hourly profile, and carries its AADT along the road to half way to the next station. Stations with
          only a yearly average (sample counts, older years) add their AADT the same way, with the NSW profile.

    python tools/build_au.py --region NSW --osm-pbf new_south_wales-latest.osm.pbf

Roads: motorways and dual-carriageway trunk roads (most of Australia's highways are tagged trunk). Output: region
"AU-NSW" in the same folder as the US data (mod/hwTraffic/us/ by default). Licences: TfNSW data CC BY 4.0, OSM ODbL.
OSM extract: https://download.openstreetmap.fr/extracts/oceania/australia/new_south_wales-latest.osm.pbf
"""
import argparse
import datetime
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from build_gb import build_region, load_chains  # noqa: E402
from build_us import load_json, write_json  # noqa: E402
from usdata import nsw  # noqa: E402

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
OSM = 'Road geometry, lanes, speed limits, ramps: (c) OpenStreetMap contributors, ODbL 1.0'
REGIONS = {
    'NSW': dict(name='New South Wales', attribution=[
        OSM, 'Volumes, hourly profiles, heavy vehicle share: Transport for NSW traffic counts, CC BY 4.0']),
}


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument('--region', default='NSW', choices=sorted(REGIONS))
    ap.add_argument('--osm-pbf', required=True)
    ap.add_argument('--no-trunk', action='store_true', help='motorways only')
    ap.add_argument('--stations', help='road_traffic_counts_station_reference.csv (downloaded if not given)')
    ap.add_argument('--hourly', help='road_traffic_counts_hourly_permanent.zip (downloaded if not given)')
    ap.add_argument('--yearly', help='road_traffic_counts_yearly_summary.csv (downloaded if not given)')
    ap.add_argument('--min-year', type=int, help='oldest yearly average to use (default: 6 years back)')
    ap.add_argument('--years', help='comma separated years to average (default: the last two full years)')
    ap.add_argument('--simplify', type=float, default=1.0)
    ap.add_argument('--out', default=os.path.join(ROOT, 'mod', 'hwTraffic', 'us'))
    ap.add_argument('--cache', default=os.path.join(ROOT, 'dist', 'au_cache'))
    ap.add_argument('--year', type=int, default=datetime.date.today().year)
    a = ap.parse_args(argv)
    region = f'AU-{a.region}'
    meta = REGIONS[a.region]
    print(f'== {region} ({meta["name"]})')
    files = dict(stations=a.stations, hourly=a.hourly, yearly=a.yearly)
    if not (a.stations and a.hourly and a.yearly):
        files.update({k: v for k, v in nsw.download(a.cache).items() if not files.get(k)})
    years = set(int(y) for y in a.years.split(',')) if a.years else nsw.default_years()
    stations = nsw.read_stations(files['stations'])
    hourly = nsw.read_hourly(files['hourly'], stations, years)
    yearly = nsw.read_yearly(files['yearly'], stations, a.min_year or (a.year - 6))
    points, dets = nsw.points(stations, hourly, yearly)
    profiles = load_json(os.path.join(a.out, 'profiles.json'), {'v': 1, 'groups': {}})
    profiles['groups'].update(nsw.group_profiles(stations, hourly, region))
    profiles['built'] = datetime.date.today().isoformat()
    write_json(os.path.join(a.out, 'profiles.json'), profiles)
    chains = load_chains(a.osm_pbf, not a.no_trunk, a.simplify)
    return build_region(a, region, dict(country='AU', name=meta['name']), chains, points, dets, profiles['groups'],
                        meta['attribution'], by_ref=False, snap_m=80,
                        cls_of=lambda c: 1 if 'motorway' in str(c.get('name', '')).lower() or
                        str(c.get('ref', '')).upper().startswith('M') else 2,
                        src_fmt=lambda p: f"{p['src']}, {p['year']}")


if __name__ == '__main__':
    main()
