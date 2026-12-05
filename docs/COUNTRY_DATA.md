# Traffic data outside the US

The country builders write the same files as the US builder (see [US_DATA.md](US_DATA.md)), so the mod loads them by
location the same way and shows source and quality grade in the Data tab. Each country is a *region* next to the US
states in `hwTraffic/us/`: `GB`, `AU-NSW`, `DEU` (not `DE`, which is Delaware), `NZ`, `FI`. Profile groups are keyed like the US ones (`GB|1|U` = motorway,
`GB|2|U` = A road / trunk road; urban and rural share a profile).

| Region | Builder | Volumes | Hourly profile | Trucks / semis | Licence |
| --- | --- | --- | --- | --- | --- |
| `GB` Great Britain | `tools/build_gb.py` | DfT AADF per count point and direction, newest year (2025), all GB motorways and A roads | National Highways WebTRIS loop sites (England), 8 autumn weeks, sampled every 12 km per road and direction | DfT: rigid and articulated HGVs per count point. WebTRIS: length bands, >11.6 m = semi | OGL v3.0 |
| `AU-NSW` New South Wales | `tools/build_au.py` | Transport for NSW permanent stations (hourly, last 2 full years) and yearly averages since 6 years back | Each permanent station-direction's own | Light / heavy only (heavy = rigid + articulated + buses): truck share, no semi share | CC BY 4.0 |
| `DEU` Germany | `tools/build_de.py` | BASt permanent stations, a whole year (2025) of hourly counts per direction; Autobahn, and with `--b-roads` dual-carriageway Bundesstrassen | Each station-direction's own | Lkw share everywhere; Sattelzug (semi) share at 8+1 classifier stations | dl-de/by-2-0 |
| `NZ` New Zealand | `tools/build_nz.py` | NZTA state highway monitoring sites: AADT one year back (else 2-3), both directions or one carriageway | None open: the built-in typical profile (grade C at best) | Heavy vehicle share (no semi share) | CC BY 4.0 |
| `FI` Finland | `tools/build_fi.py` | Fintraffic Digitraffic TMS stations: every vehicle, 34 days sampled across last year | Each station-direction's own | Per-vehicle class: trucks = classes 2, 4, 5; semis = 4 (semi-trailer) and 5 (full trailer) | CC BY 4.0 |

Roads: OSM motorways; with `--trunk` (GB), `--b-roads` (DE) or by default (AU, NZ, FI) also one-way (dual
carriageway) trunk roads. Geometry,
lanes, speeds and ramps come from OSM exactly as for the US.

## How counts become road data

Count stations are points, not road sections. Each station-direction is snapped to the carriageway going its way
(same road number for GB and DE, within 250 m / 150 m; nearest carriageway within 80 m for NSW, where station records
carry road names that do not match OSM refs). Its volume then covers the road half way to the next station, at
least 1.5 km and at most half its link + 1 km (15 km cap) each way. The rest of the road falls back as for the US:
volume borrowed along the same road within 10 km (grade D), a similar road nearby, else the OSM lanes default (E).
Stations with hourly counts (WebTRIS sites, NSW permanent stations, BASt stations) are also *detectors*: the stretch
round them carries their own hourly profile (grade A).

These pseudo sections belong to one carriageway (`directed`), so a count in one direction never lands on the other.

## Car vs semi share

Chain data runs carry `truckPct` (all trucks) and, where the source separates them, `semiPct` (articulated trucks).
In game, the micro sim takes the road's `semiPct` as its truck share (the pool's truck is a semi), capped at 40 %,
and uses `config.truckShare` (8 %) where the data has none. US HPMS sections now give `semiPct` from combination-unit
AADT too.

## Running them

All three read big downloads; run them where the hosts are reachable (the cloud environment "BeamNG traffic (data
servers)" allows them, or your PC). OSM extracts: `download.openstreetmap.fr/extracts/...` (Geofabrik and
overpass-api.de reset cloud connections).

```sh
pip install osmium
python tools/build_gb.py --osm-pbf united_kingdom-latest.osm.pbf --trunk       # ~20 min, WebTRIS fetch cached
python tools/build_au.py --region NSW --osm-pbf new_south_wales-latest.osm.pbf  # ~5 min, 900 MB hourly zip
python tools/build_de.py --osm-pbf germany-latest.osm.pbf --b-roads             # ~20 min, 420 MB hourly zips
python tools/build_nz.py --osm-json nz_overpass.json                            # ~1 min (query in the script)
python tools/build_fi.py --osm-pbf finland-latest.osm.pbf                       # ~1 h first time, days cached
```

Caches go to `dist/<country>_cache/`. Not available from the cloud on 2026-12-03: Victoria's open data downloads
(error page), WebTRIS 2026 data (not yet published; the builder uses last year's autumn), any Canadian open data
host (not on the environment's allow list; Ontario's open AADT stops at 2016 and has no coordinates anyway), and an
NZ OSM extract (openstreetmap.fr has none: the NZ builder takes an Overpass answer from maps.mail.ru instead).

## Station rows for the fallback model

Every builder also writes `<cache>/<region>_stations.jsonl`: one row per count point direction with its volume, truck
and semi shares, and the road it snapped to (class, lanes, speed limit, ramps nearby). These are the training rows
for a model that fills roads without counts.
