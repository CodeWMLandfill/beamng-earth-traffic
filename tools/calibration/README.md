# Macro model calibration scripts

Offline experiments behind docs/CALIBRATION.md. They run the mod's own Lua (LuaJIT through lupa).

- Raw data: PEMS08 `traffic.csv` from github.com/AungCN/TrafficFlowPrediction_PEMS08 (Caltrans PeMS D8, 2016).
- `real.py traffic.csv real.json`: day shapes, volumes, breakdown/discharge flows, episodes, slow share by hour.
- `dpl.py`, `stprof.py`, `noise.py`, `dur.py` (take `traffic.csv`): station volumes per lane, per-station day
  shapes, 5-minute and day-to-day scatter, episode durations. `real.json`, `dpl.json`, `stprof.json` are checked in.
- `calib.py '<config overrides json>' [pems|station|default] [max veh/day/lane]`: the 60-corridor ensemble vs PeMS.
- `warm2.py '<overrides>' [corridors]`: warm-up length vs a continuous reference.
- `harness.py` / `harness.lua`: shared setup.

Needs `pip install lupa numpy pandas`. Not part of the mod zip.
