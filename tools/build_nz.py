#!/usr/bin/env python3
"""Builds New Zealand state highway data in the same format as the US data (tools/build_us.py): motorways and
dual-carriageway trunk roads from OpenStreetMap, with AADT and heavy vehicle share from NZTA's state highway traffic
monitoring sites (CC BY 4.0). No open hourly counts: the built-in typical profile is used.

    python tools/build_nz.py --osm-json nz_overpass.json      # Overpass answer for NZ motorway|trunk (+ links)
    python tools/build_nz.py --osm-pbf new-zealand-latest.osm.pbf

Overpass query (maps.mail.ru/osm/tools/overpass answered from the cloud on 2026-12-03):
  [out:json][timeout:250];way["highway"~"^(motorway|motorway_link|trunk|trunk_link)$"](-47.5,166,-34,179);
  (._;>;);out body;
Output: region "NZ" in the same folder as the US data (mod/hwTraffic/us/ by default).
"""
import argparse
import datetime
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from build_gb import build_region, load_chains  # noqa: E402
from usdata import nzta, osm  # noqa: E402

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
ATTRIBUTION = ['Road geometry, lanes, speed limits, ramps: (c) OpenStreetMap contributors, ODbL 1.0',
               'AADT and heavy vehicle share: NZ Transport Agency state highway traffic monitoring sites, CC BY 4.0']


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument('--osm-json', help='saved Overpass answer (JSON)')
    ap.add_argument('--osm-pbf')
    ap.add_argument('--data-year', type=int, help='the year "aadt1yearago" is (default: last year)')
    ap.add_argument('--simplify', type=float, default=1.0)
    ap.add_argument('--out', default=os.path.join(ROOT, 'mod', 'hwTraffic', 'us'))
    ap.add_argument('--cache', default=os.path.join(ROOT, 'dist', 'nz_cache'))
    ap.add_argument('--year', type=int, default=datetime.date.today().year)
    a = ap.parse_args(argv)
    if not (a.osm_json or a.osm_pbf):
        ap.error('give --osm-json or --osm-pbf')
    print('== NZ (New Zealand)')
    pts = nzta.points(nzta.download(a.cache), a.data_year or a.year - 1)
    if a.osm_pbf:
        chains = load_chains(a.osm_pbf, True, a.simplify)
    else:
        nodes, ways = osm.load_json([a.osm_json])
        chains = osm.build_chains(nodes, ways, True, a.simplify)
        print(f'  chains: {len(chains)}, {sum(c["length_m"] for c in chains) / 1000:.0f} km')
    return build_region(a, 'NZ', dict(country='NZ', name='New Zealand'), chains, pts, [], {}, ATTRIBUTION,
                        by_ref=False, snap_m=60, cls_of=lambda c: 1 if 'motorway' in (c.get('name') or '').lower() else 2,
                        src_fmt=lambda p: f"{p['src']}, {p['year']}")


if __name__ == '__main__':
    main()
