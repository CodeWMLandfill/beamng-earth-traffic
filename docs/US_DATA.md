# Traffic data for every US highway

`tools/build_us.py` builds, on your PC, the data the mod needs to run traffic on any US motorway: the road itself
from OpenStreetMap, and how busy it is from federal and state traffic counts. Each piece of road carries its
source and a quality grade, which the in-game debug window shows (the **Data** tab and the **quality** overlay).

Nothing here is downloaded by the game. You build the data once per state, then copy one folder.

## Where the numbers come from

For each 100 m of every motorway carriageway, the builder uses the best source it has:

| | resolution | source | what you get |
|---|---|---|---|
| 1 | hourly detector | a TMAS continuous count station, or a state detector (Caltrans PeMS, or any feed in the CSV format below) on that carriageway | that road's measured daily volume and hour-by-hour profile, over its HPMS section (up to 3 km each way) |
| 2 | AADT + profile | FHWA HPMS: the section under the road (within 60 m, parallel) | its AADT (halved per direction unless it is a one-way section), shaped by the TMAS profile for its state, road class and area type (else the national one) |
| 3 | AADT borrowed | no HPMS section under this stretch | the AADT of the nearest matched stretch of the same road (within 10 km), else of the nearest similar HPMS road nearby |
| 4 | flow model | nothing near | AADT and semi share predicted from lanes, route, population, places and the motorway network (docs/FLOW_MODEL.md; needs numpy scipy rasterio pyarrow), state TMAS profile for its urban/rural class |
| 4 | OSM default | nothing near, no flow model | OSM lanes x 22,000 vehicles a day per lane, typical profile |

On-ramp and off-ramp volumes follow the data too: where the daily volume steps up across an on-ramp, the ramp carries
the increase; where it steps down at an off-ramp, the ramp takes the decrease.

### The quality grade

A score out of 100, from three parts, shown with its breakdown in the debug window:

- **resolution**: hourly detector 50, AADT 35, borrowed AADT 20, OSM default 5
- **profile** (the shape over the day): measured at this spot 25, state TMAS group 20, national TMAS class 12, built-in 5
- **age** of the data: 0-2 years 25, 3-5 years 15, 6-10 years 8, older or unknown 3

Grade **A** is 85 or more, **B** 70, **C** 55, **D** 35, **E** below. A recent HPMS AADT with your state's TMAS profile is
a B; a TMAS station or PeMS detector on the road is an A; the OSM default is an E.

## Build it (on your PC)

You need Python 3.8 or newer. From the repo folder (`git pull` the branch first):

### 1. One state, quick start

```
python tools/build_us.py --state WA
```

This downloads Washington's motorways from OpenStreetMap (Overpass) and its HPMS sections from
data.transportation.gov, and writes `mod/hwTraffic/us/`. It prints the km of road per grade at the end. Without TMAS
profiles (step 2) every road gets the built-in profile, so expect mostly C grades.

Downloads are cached in `dist/us_cache/`, so a second run is quick.

### 2. Hourly profiles from TMAS (recommended, once for all states)

1. Open FHWA's TMAS page: https://highways.dot.gov/policy/policy-information/data-programs/tmas
2. Under the newest year, download the 12 monthly files (for example `jan_2025_ccs_data.zip`) and the year's station
   file (`2025_station_data.zip`) into a folder, say `tmas/`. Two or three months is enough to start.
3. Build with them:

```
python tools/build_us.py --state WA --tmas "tmas/*_ccs_data.zip" --tmas-stations tmas/2025_station_data.zip
```

This reads every station in the country (a few minutes), saves the profiles to `mod/hwTraffic/us/profiles.json`, and
caches the stations in `dist/us_cache/`, so later runs for other states do not need `--tmas` again. The output says how
many station-days, stations and station locations it read; send me that output if any count is 0.

If FHWA's page refuses you (it blocks many cloud and VPN addresses), the same counts for 2021-2023 are on
data.transportation.gov, and the builder can fetch the states it builds from there (about 20 minutes a state, one
query per count station):

```
python tools/build_us.py --state WA --tmas-api 2023
```

This gives the state's hourly profiles (grade B roads), but no station locations, so no grade-A stretches at the
count stations themselves.

### 3. Several states, or all of them

```
python tools/build_us.py --state OR --state ID --state MT
python tools/build_us.py --all
```

`--all` takes hours, mostly for OpenStreetMap. The public Overpass servers often time out on big states (California,
Texas, Florida, New York). For those, download the state's extract from Geofabrik instead and build that state on
its own:

```
pip install osmium
python tools/build_us.py --state CA --osm-pbf california-latest.osm.pbf
```

(https://download.geofabrik.de/north-america/us.html has one `.osm.pbf` per state.)

When Geofabrik is out of reach too and the whole-state Overpass query keeps failing, the builder falls back to asking
Overpass for 0.5-degree tiles where HPMS has freeways, retrying across the mirrors, and keeps each tile in the cache, so
a stopped run carries on where it left off. `--osm-tiles` goes straight to tiles. Tiles reach over the state line, so
the roads are trimmed to those within 150 m of the state's own HPMS sections. Washington took about 5 hours this way
from a cloud machine with busy mirrors; on a home connection the whole-state query is usually minutes.

### 4. If the HPMS download fails

The script then carries on with OSM defaults and tells you so. To use HPMS anyway, download it yourself:

1. Open https://data.transportation.gov/d/42um-tgh5 ("HPMS Spatial All Sections - 2024").
2. Filter `stateid` to your state's FIPS number (Washington is 53) and `f_system` to 1 and 2, then
   Export > GeoJSON. The whole country is several GB; filtering first keeps it small.
3. `python tools/build_us.py --state WA --hpms wa_hpms.geojson`

An HPMS shapefile in lat/lon (WGS84) works as well (`--hpms file.zip`).

### 5. Detector feeds (optional, best data)

**California (PeMS).** Make a free account at https://pems.dot.ca.gov, open the Data Clearinghouse, and download a
district's *Station Hour* files (one per month) and that district's *Station Metadata* file. Then:

```
python tools/pems_to_csv.py --meta d04_text_meta_2025_06_01.txt --out pems_d04.csv d04_text_station_hour_2025_*.txt.gz
python tools/build_us.py --state CA --osm-pbf california-latest.osm.pbf --detectors pems_d04.csv
```

**Any other feed** (WSDOT loops, your own counts): write a CSV with the header
`id,lat,lon,dir,daytype,hour,veh_per_h,source,date`, one row per detector, day type (`weekday`, `saturday`,
`sunday`) and hour. `dir` is the direction of travel (`N`, `SB`, ... or a bearing in degrees), `source` is the text the
game shows, `date` when the counts are from (`2025`, or `2025-01..2025-06`). Pass it with `--detectors file.csv`.

### Other options

- `--trunk` also takes divided trunk roads (expressways OSM tags as trunk), with `--classes 1,2,3` to match HPMS
  principal arterials to them.
- `--simplify 1.0` is the geometry tolerance in metres (smaller: bigger files).
- `--out <folder>` writes somewhere else.

## Install it

The output is the folder `mod/hwTraffic/us/` (`index.json`, `profiles.json`, one folder per state).

- Unpacked mod: copy it to `mods/unpacked/hwTraffic/hwTraffic/us/` in your BeamNG user folder.
- Zip build: copy it to `settings/hwTraffic/us/` in your user folder (the user folder wins where both have a state).

## In the game

1. Load BeamNG.Earth and go to any US motorway in a state you built. Spawn traffic as usual.
2. The mod loads the motorway under you by itself (15 km ahead, 5 km back, both directions). As you drive it moves
   the corridor on in 1 km chunks (`stream.lua`): each time you have covered a kilometre, the kilometre furthest behind
   is dropped and a new one is added ahead, and all the traffic on the road that stays (queues, the cars round you,
   real cars) carries on as it was. The new kilometre is warmed up over the frames before the move, so it arrives
   with the traffic a fresh load would have there, including a queue that its bottlenecks push back. A jump of more
   than 4 km (a teleport) reloads the whole corridor. It loads the new road 8 seconds after you leave the corridor
   for another motorway. **Data > Load the US highway under me** does it by hand; the Data tab shows the window and
   how often it moved.
3. The **Overview** tab shows one line about the data where you are. The **Data** tab shows, for the road you are on:
   the grade and score breakdown, the source, the resolution, the data year, the daily volume, the profile used, road
   class, lanes and trucks; then every data run along both carriageways, the ramps whose volumes came from the data,
   and the states installed.
4. Tick **quality overlay** (Data tab, or Overlays tab > quality) to see the road coloured by grade (A green to E red)
   with a label wherever the source changes.

With US data installed, the mod loads it instead of a corridor pack automatically; **Load corridor pack...** still
loads the I-405 pack by hand.

## Licences

- **OpenStreetMap** (geometry, lanes, speed limits, ramps): (c) OpenStreetMap contributors, ODbL 1.0. The state files
  are a derived database: if you publish them (in a mod zip, say), keep the attribution that is written into every
  file and offer them under the ODbL.
- **FHWA HPMS and TMAS**: US government works, public domain.
- **Caltrans PeMS and other state feeds**: their own terms. Check them before publishing a build that includes them.

## Known limits

- The traffic round you restarts when the corridor switches road (another motorway, or past the end of a chain in
  the data: the next chain is a new corridor with a new warm start). Moving on along the same road keeps it.
- Windows are snapped to 200 m along the chain, so the last < 200 m of a chain is left out.
- A corridor ends at a state line (each state is built on its own); the next state's road loads once you are past it,
  if that state is installed.
- Heights: the road starts at your altitude and is calibrated against the ground as you drive; far traffic on long
  climbs can float or sink a little.
- Express and HOV-only lanes are left out, as before.
- Run against the real servers for Washington (2026-12-02): the HPMS API query, Overpass tiles and the TMAS
  data.transportation.gov reader. Not yet run for real: the whole-state Overpass query (the mirrors were too busy),
  the TMAS monthly zip and station file layouts from FHWA's page (it refuses cloud machines), and Geofabrik extracts.
  The builder prints what it read at every step, so a problem shows up as a count of 0.
