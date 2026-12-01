#!/usr/bin/env python3
"""Caltrans PeMS -> the detector CSV tools/build_us.py reads (--detectors). Needs a free PeMS account
(pems.dot.ca.gov > Data Clearinghouse): download a district's "Station Hour" files (one per month, .txt.gz) and the
same district's "Station Metadata" file, then:

    python tools/pems_to_csv.py --meta d04_text_meta_2025_06_01.txt --out pems_d04.csv d04_text_station_hour_2025_0*.txt.gz
    python tools/build_us.py --state CA --osm-pbf california-latest.osm.pbf --detectors pems_d04.csv

Mainline stations only; hours with less than 50 % observed data are dropped. Check PeMS's terms of use before you
share a build that includes its data.
"""
import argparse
import glob
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from usdata import feeds  # noqa: E402


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument('files', nargs='+', help='station_hour files (.txt or .txt.gz; globs ok)')
    ap.add_argument('--meta', required=True, help='the district station metadata file (tab separated)')
    ap.add_argument('--out', required=True)
    ap.add_argument('--min-observed', type=float, default=50.0)
    a = ap.parse_args(argv)
    files = [f for p in a.files for f in (sorted(glob.glob(p)) or [p])]
    return feeds.pems_to_csv(files, a.meta, a.out, a.min_observed)


if __name__ == '__main__':
    sys.exit(0 if main() else 1)
