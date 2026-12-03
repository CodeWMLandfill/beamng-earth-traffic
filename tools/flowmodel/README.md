# Flow model: training and checks

Scripts behind `tools/usdata/flowmodel.py` / `flowmodel.json` and `mod/lua/ge/extensions/hwTraffic/flowdefaults.lua`.
Results and method: `docs/FLOW_MODEL.md`. Research code: run from an empty work folder, in this order; they write
their data there (about 3 GB). Needs `pip install numpy scipy pandas pyarrow rasterio lightgbm scikit-learn numba`.
Network: data.transportation.gov and the public S3 buckets of Meta (dataforgood-fb-data) and Overture.

| step | script | what |
|---|---|---|
| 1 | `dl_hpms.py` | HPMS 2024 F1-F3 sections, all states (`hpms/<fips>.jsonl`, ~1 h) |
| 2 | `popgrid.py us -125,24,-66,50` (and `ak`, `hi`) | Meta HRSL population at 32" (~1 km) from the COG overviews (`curl` the VRT to `hrsl.vrt` first) |
| 3 | `places.py` | Overture places per 32" cell, US (~20 min) |
| 4 | `make_table.py` | features per section, count segments (`segments.parquet`) |
| 5 | `graphflow.py`, `augment.py` | gravity through-flow on the road graph (research only, not shipped), places features (`segments2.parquet`) |
| 6 | `train.py [drop,features]` | 10-fold leave-states-out CV of AADT, baselines; `LGBP`/`NR` env for parameters |
| 7 | `train_truck.py` | the same for semi and single-unit truck shares |
| 8 | `export.py` | final model -> `flowmodel.json` (`EXCL=<fips>` leaves a state out, `OUT=` names the file) |
| 9 | `dl_tmas.py`, `tmas_prof.py`, `prof_eval.py` | TMAS 2023 hourly profiles, profile and weekend checks, `flowprofiles.json` |
| 10 | `validate_osm.py` | end-to-end on a built US state pack (OSM features) |
| 11 | `fetch_region.py`, `fetch_buildings.py`, `validate_stations.py` | outside the US: grids for a region, station files from the country builder |
| 12 | `station_feats.py <region> <stations.jsonl> <pack folder> <pop npz> <places npz>` | features for a country's stations (`st_<region>.parquet`) |
| 13 | `multi.py`, `multi2.py` | leave-one-country-out and within-country block CV; `FOREIGN=GB,NZ,AU-NSW export.py` trains the shipped model |
| 14 | `world_buildings.py`, `liteplus.py` | the game's world fallback: Overture buildings counted on a 0.05° world grid (~35 min), then a small model on a 0.25° grid -> `mod/hwTraffic/worldflow.json` (`OUT=`, `MORE=DE` adds a country's `st_<region>.parquet`). It prints held-out errors and the REF rows `tests/lua/test_worldflow.lua` checks |
