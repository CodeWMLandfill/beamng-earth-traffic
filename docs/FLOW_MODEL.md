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

FHWA HPMS 2024, functional classes 1-3, mainline sections (facility types 1 and 2) of all 50 states, DC and Puerto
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

### Outside the US (station files from the country builder, model trained on the US only)

| | GB counted points | NZ | AU-NSW |
|---|---|---|---|
| motorways, flow model | **22 %** (n 642) | **32 %** (626) | **44 %** (62) |
| motorways, lanes x 22,000 / x 40,000 | 52 % / 30 % | 49 % / 44 % | 134 % / 325 % |
| other dual carriageways, flow model | 45 % (1,350) | 74 % (359) | **34 %** (92) |
| other dual carriageways, lanes x 22,000 | 38 % | 40 % | 66 % |

Motorways transfer well. Non-motorway dual carriageways don't. US "other principal arterials" are mostly
secondary roads (15,000 AADT on 2+2 lanes), while British and New Zealand dual-carriageway A roads and state
highways carry the intercity traffic (30,000-40,000). Calling them motorways fixes New Zealand (38 %) and breaks
Britain (53 %), so the fix is to train on those countries' counts as well (next step). Some AU and GB station
points carry ramp-sized counts on a motorway; the medians above are robust to that, the biases are not.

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

## Limits

- HPMS AADT is itself an estimate on many sections (counted every few years, factored in between).
- The model learns US travel. Other countries need a calibration factor, or better, their counts in training.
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
