# Flow model: traffic volumes for roads with no counts

Where no count reaches a road (no HPMS section, detector or nearby data), the mod used to guess
`lanes x a typical volume per lane` (22,000 two-way per lane in the builder, 40,000 urban / 12,500 rural in 0.8.x).
The flow model replaces that guess with a prediction from open, worldwide data.

Two parts:

- **Builder** (`tools/usdata/flowmodel.py`, `flowmodel.json`): gradient-boosted trees, 600 trees of 31 leaves,
  evaluated in pure Python. `build_us.py` runs it for every point it would have given the OSM default, so packs carry
  a predicted AADT and semi share there (`res: 'model'`, 15 resolution points, usually grade C or D). It needs
  `pip install numpy scipy rasterio pyarrow` and network access to the public Meta and Overture S3 buckets.
  Without them it prints a line and keeps the old default. `--no-flow-model` turns it off.
- **Game** (`mod/lua/ge/extensions/hwTraffic/flowdefaults.lua`): for road with no pack at all, a table of HPMS
  medians by lanes, motorway or not, and urban or rural when known. It replaces `DEFAULT_AADT_PER_LANE` in
  `corridor.lua` and `usdata.lua`. It also holds semi shares and weekend factors by class.
- **Game, anywhere in the world** (`worldflow.lua`, `mod/hwTraffic/worldflow.json`, 790 KB, about 250 KB zipped):
  when a corridor is built from the map's road under the player (`corridorLoad.buildHere`) on BeamNG.Earth, the
  road's volume comes from a small model (300 trees of 15 leaves) on its lanes per direction, whether it is divided,
  and the buildings within about 25, 75, 125 and 275 km. The buildings are a 0.25° world grid of Overture building
  counts shipped in the file. Off Earth, or without the file, the table above is used.

## Indicators

| group | features | source (all open and worldwide) |
|---|---|---|
| road | lanes per direction, motorway or not, route class (interstate or national motorway, US or national road, state road), major route (I-x0/x5, or a 1-digit motorway number abroad), 3-digit spur | OSM `lanes`, `highway`, `ref` |
| people | population within 1, 3, 10, 30, 100 and 300 km (square boxes) | Meta HRSL 30 m (CC BY 4.0). Where HRSL has no tiles (Australia), Overture buildings x 1.9 people |
| corridor | population 40 km and 120 km ahead of and behind the road (the smaller side and the sum) | HRSL |
| cities | distance to the nearest dense core (3,000/km²), metro over 1M and metro over 4M | HRSL |
| activity (jobs proxy) | Overture places (shops, offices, services) within 1, 3, 10 and 30 km | Overture places (CDLA / ODbL) |
| network | km of motorway within 3, 15 and 50 km, km of ramps within 1.5 and 5 km, other motorway routes within 2 km | OSM (the build's own chains and ramps) |

Tried and left out of the shipped model: gravity through-flow on the road graph (zones about 50 km apart send trips
to each other along shortest paths). It gained 0.7 points of median error, and abroad it would need the whole
trunk and primary road graph. The literature finds the same thing: betweenness-type measures help only a little and
transfer badly. Terrain is not in the model (not tested).

Prior work: van Strien & Grêt-Regamey (2024, *Scientific Data*) built a global AADT model for roads outside cities
from road, population, socio-economic and network features, with quantile regression forests (pseudo-R² 0.74). US
state DOTs estimate AADT for roads they don't count with regression, random forests or Gaussian processes.

## Training data

FHWA HPMS 2024 (plus counted stations from GB, NZ and AU-NSW, see below), functional classes 1-3, mainline sections (facility types 1 and 2) of all 50 states, DC and Puerto
Rico: 3.5 million sections, merged into 244,000 count segments (same route, AADT and lanes within a 0.1° cell).
Weighted by length. Iowa is left out: it codes divided freeways as one-way facilities with both directions' lanes,
so its lanes per direction can't be read. TMAS 2023 (data.transportation.gov) gives 6,960 station-directions for
the profile work.

## Results

### US, 10-fold cross-validation by state

Every state is predicted by a model that never saw it. The figures are length-weighted, on full-access-control
freeways. Error is |predicted / real - 1| in log terms.

| | median error | within ±25 % | within 2x | bias |
|---|---|---|---|---|
| **flow model** | **29.6 %** | 44 % | 90 % | -2 % |
| road only (lanes, class, route) | 54.5 % | 27 % | 71 % | +2 % |
| lanes x 22,000 (builder) | 76 % | 21 % | 59 % | +60 % |
| lanes x 40,000 (0.8.x mod, no data means urban) | 169 % | 13 % | 36 % | +191 % |
| lanes x 40,000 / 12,500 with the true urban/rural flag | 70 % | 23 % | 61 % | +72 % |

In the first run the per-state median ran from 20 % (South Dakota) to 60 % (Texas) and 64 % (DC). Adding the
network features takes the median from 35 % to 31 %, places from 31 % to 30 %. On other principal arterials: 38 %.

### Washington pack, OSM features end to end

The model was trained without Washington. Features were computed from the pack's OSM chains exactly as
`build_us.py` does, and compared with the pack's HPMS runs. Runs where HPMS lanes disagree with OSM by more than
one per direction are left out (547 km, mostly the conflation bug below).

| | median error | within 2x | bias |
|---|---|---|---|
| flow model | 27.7 % | 94 % | -6 % |
| lanes x 22,000 | 73 % | 64 % | +32 % |
| lanes x 40,000 | 134 % | 43 % | +141 % |

Conflation bug found on the way: `conflate.py` matches HPMS ramp sections (facility type 4) onto the mainline.
430 km of Washington's grade-B runs carry ramp AADT (for example 3,205 on I-90 near Spokane). The fix belongs in the
builder: drop facility types 4-6 before matching.

### Outside the US (station files from the country builder)

Counting stations from the country packs: GB (DfT counted points; DfT's own estimates left out), NZ (NZTA sites)
and AU-NSW (TfNSW permanent counters). Network features come from each pack's OSM chains. A chain counts as
motorway by its data's road class (1), else a motorway-style ref (M1, A1(M)), so trunk roads don't inflate the
motorway-km features. Getting that wrong had cost British A roads 15 points (45 % vs 30 %).

Median error by station:

| | trained on the US only | on the US + the other two countries | on the US + all three, this country's counts in other 1° blocks |
|---|---|---|---|
| GB motorways (n 606) | 23.6 % | 20.1 % | **18.8 %** |
| GB other dual carriageways (1,314) | 30.0 % | 32.1 % | **29.1 %** |
| NZ motorways (626) | 31.8 % | 34.1 % | **24.8 %** |
| NZ other (359) | 59.2 % | 57.1 % | **31.9 %** |
| AU-NSW motorways (62) | 45.5 % | 42.6 % | **44.4 %** |
| AU-NSW other (92) | 38.7 % | 37.9 % | **33.6 %** |

Old defaults on the same stations: GB motorways 52 % (x 22,000) and 30 % (x 40,000), NZ motorways 49 % and 44 %,
NSW motorways 134 % and 325 %, GB other 38 % (x 22,000), NZ other 40 %, NSW other 66 %.

What this means:
- For a new country with no counts at all (the middle column), expect 20-45 % on motorways. Other roads range from
  30 % to 57 %. The error there is mostly one bias per country and road class: New Zealand's state highways carry
  about 1.5x what the US model expects.
- With some of the country's own counts in training (the right column, the normal case for a country pack), it's
  19-44 %. Shifting the US model by one offset per road class does almost as well on motorways (GB 20 %, NZ 29 %).
- The shipped model (`flowmodel.json`) is trained on the US plus every counted station in GB, NZ and AU-NSW
  (weight 5 miles of HPMS road each). Add Germany and others with `station_feats.py` and `export.py FOREIGN=...`.
- Some NSW and GB stations carry ramp-sized counts on a motorway (1,200-5,500 next to 25,000). The medians are
  robust to that; the biases are not.

### Trucks

Semi (combination truck) share, held-out states, freeways: the model's mean absolute error is 6.7 points against
10.2 for the mod's fixed 8 %. The real US freeway mean is 15 % (rural 22 %, urban 9 %). Single-unit trucks: the
model is no better than a constant 5 %. In Britain, where HGVs are 4.5 % of traffic, the US-trained model says
7.2 %: truck share is national and needs local data.

### Hourly profile, direction split, weekends (TMAS 2023, leave one state out)

- Share of the day's traffic put in the wrong hour: national class profile (road class x urban/rural) 7.3 %. Adding a
  volume band gives 7.2 %. The state's own TMAS group (what grade B packs use) gives 6.8 %. A class profile plus an
  inbound/outbound asymmetry term gives **6.4 %** when the inbound direction is known (toward the city in the
  morning). The game could take the inbound direction from the heading relative to the nearest dense core; this is
  not wired yet. Tables: `tools/usdata/flowprofiles.json`.
- Daily direction split: 50/50. The median of the morning-heavy direction's share is 0.500 (10th-90th percentile
  0.486-0.515), so a per-road split model isn't worth having. Direction matters within the day (the profile).
- Weekends relative to a weekday: rural motorways barely drop (Sat 0.98, Sun 0.97). Urban motorways do (0.88, 0.75).
  Rural arterials sit at 0.91 and 0.80, urban arterials at 0.86 and 0.71. The mod's single `DAY_FACTOR` sits in
  between. The values are in `flowdefaults.WEEKEND`, not wired.

### World fallback in the game

The in-game model can't carry the population and network grids the builder uses, so it works from buildings on a
0.25° grid (Overture 2026-11-18, 2.5 billion buildings) and the road itself. Median error on roads it never saw
(US by held-out state, other countries left out of training), against the lanes table it replaces:

| | world model | lanes table (`flowdefaults`) |
|---|---|---|
| US freeways | 39 % | 54 % |
| GB motorways | 21 % | 39 % |
| NZ motorways | 39 % | 52 % |
| AU-NSW motorways | 49 % | 92 % |
| GB other dual carriageways | 89 % | 154 % |
| NZ other | 85 % | 138 % |
| AU-NSW other | 36 % | 38 % |

Motorways land within the builder model's range. Other roads abroad stay poor: the model is mostly US arterials, and
the station files' roads are a different mix. A country pack with counts beats both by far.

## Limits

- HPMS AADT is itself an estimate on many sections (counted every few years, factored in between).
- The model is mostly US travel. Other countries do best with their own counts in training (see above).
- HRSL has no Australia; Overture buildings x 1.9 stands in for it, which held within a few % over Washington at
  3-100 km.
- The flow model gives one AADT per place. Ramps and the change across interchanges still come from the pack's
  data or the mod's defaults.

## Reproduce

`tools/flowmodel/README.md` lists the scripts in order. Checks on any built pack:

```sh
python tools/flowmodel/validate_osm.py --pack <folder with us/WA> --state WA --pop pop_us.npz --places placesgrid_us.npz
python tools/flowmodel/validate_stations.py --stations GB_stations.jsonl --pack <folder with us/GB> --region GB \
    --pop <npz> --places <npz> --counted-only
```
