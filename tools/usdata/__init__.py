"""Offline builder for the all-US highway data the mod loads by location (tools/build_us.py is the command).

Modules:
  common    geometry helpers, downloads, a coarse grid index
  hpms      FHWA HPMS road sections (AADT, lanes, class, year) from GeoJSON, shapefiles or the data.transportation.gov API
  tmas      FHWA TMAS continuous-count volume files -> hourly / day-of-week profiles per state, class and area type
  feeds     hourly detector counts (generic CSV; converter for Caltrans PeMS station_hour files)
  osm       OpenStreetMap motorways (Overpass, a saved answer, or a Geofabrik .osm.pbf) -> one-way carriageway chains
  quality   the data-quality grade (A to E) and score shown in the game's debug window
  conflate  puts HPMS / TMAS / detector data on the chains as runs, with a fallback chain so every metre has data
"""
