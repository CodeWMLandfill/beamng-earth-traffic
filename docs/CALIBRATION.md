# Macro model calibration against real detector data (0.6.0)

A contrarian pass over the macro traffic model (CTM, `macro.lua` / `model.lua` / `corridor.lua`), checked against
real data wherever there was some. Everything here is offline: the mod's own Lua run in LuaJIT through lupa, and the
raw PeMS District 8 file. Nothing in this document was checked in game.

Scripts: `tools/calibration/` (see its README). Data: Caltrans PeMS D8 via the PEMS08 extract (170 detector
stations, 1 Jul - 31 Aug 2016, 5-minute flow / occupancy / speed; lanes per station estimated from occupancy).

## How the model was tested

A 60-corridor ensemble that looks like the PeMS district: carriageways 15-25 km, 2-4 lanes, an off/on ramp pair
every 1.5-3.5 km carrying 4-14% of the main flow, a daily volume per lane drawn from the PeMS station list and a
weekday day shape drawn from one real free-flowing PeMS station (so each corridor has a real directional AM or PM
peak). Each corridor runs one warm day and one measured day. Compared with PeMS weekdays:

- share of station-time (cell-time in the model) slower than 72 km/h (45 mph), by hour of day;
- duration of slow episodes (at least 20 min).

The score is the RMS difference of the hourly slow share, in percentage points (pp).

## What was wrong (and what the data says)

| # | Finding | Real data | Old model |
|---|---|---|---|
| 1 | **Realistic volumes almost never jam.** At up to 30,000 veh/day/lane (85% of PeMS stations) the old model was slow 0.9% of the time | 3.4% of station-time slow; 12% at 17:00 | 0.9%; 2.7% at 17:00 |
| 2 | **When it did jam, it stayed jammed.** Only the busiest 15% of corridors jammed, and then from the AM peak to past midnight | episodes: median 55-80 min, p75 130-165 | median 335 min, p75 810 |
| 3 | **Hidden entry queue.** A jam that reaches the corridor start piles thousands of cars into an invisible queue that then feeds the jam for hours after demand falls | - | 2,000+ cars queued at 19:00 in a 34k/lane test |
| 4 | **Smooth demand.** Real 5-minute counts scatter like Poisson arrivals and the same hour varies ~5% between weekdays; the model fed a perfectly smooth curve, so breakdown was all-or-nothing | 5-min CV 6.1% (Poisson 6.4%); day-to-day 4-6% | 0 |
| 5 | **Inconsistent fundamental diagram.** Wave speed 15 km/h with capacity 2160 puts jam density at 164 veh/km/lane, but the same PeMS fit says 133. NGSIM measured 21 km/h | kj 133, w 15 (IQR 8-22), NGSIM 21 | kj 164 |
| 6 | **Merges too strong.** On-ramp merges kept 95% of capacity. The breakdown flows actually seen before PeMS jams are lower | pre-breakdown 15-min flow median 1,785/lane | merge 2,052/lane |
| 7 | **Default day shape too peaky, nights too empty.** The built-in tier 4 profile was not the PeMS shape it claimed | peak hour 6.0% (one direction ~6.4%), night 1.1% | 7.3%, 0.6% |
| 8 | **Default volume too low.** Tier 4 (OSM only) gave 11,000 veh/day per lane each way | PeMS median 25,000, p10 17,000 | 11,000 |
| 9 | **Free-flow speed too high.** Posted x 1.10 | 108 km/h on 65 mph roads (x 1.03); 100 km/h near capacity | x 1.10 |
| 10 | **Warm-up too short for jams.** A fixed 1.5 h warm start from an empty road misses any jam that began more than ~1.5 h earlier | - | see below |

## What changed (0.6.0)

- Demand noise (`model.stepDemand`): one demand level per model day (sd 5%) and a Poisson-sized multiplier per
  source per 5 minutes of model time. (Per-step noise was tried first: it makes every 200 m cell flicker over
  critical density and jams everything, so the scatter is held over 5-minute blocks, which is what PeMS shows: the
  15-minute CV is 1/sqrt(3) of the 5-minute one.)
- Merge capacity 0.95 to **0.87** (fit; `mergeCapFactor`), lane drop factor now `laneDropCapFactor` (0.90, unchanged).
- Wave speed 15 to **20 km/h** (jam density 128, matches PeMS 133).
- Entry queue capped at **2 km** of jammed road (`entryQueueMax_m`); the rest divert and are booked as diverted so
  the conservation check still balances.
- **Capacity from data** (`model.fitCapacity`): if a road's own data peak hour is more than its merges could pass
  (so the real road must have more capacity), its capacity is raised to fit, by at most 20%.
- Tier 4 profile = measured PeMS free-flowing-station shape; tier 4 volume 40,000 two-way per one-direction lane
  (20,000 each way); free-flow speed = posted x **1.04**.
- **Warm start by default from the last 03:00** (below).

## Result

Hourly slow share, weekday, percent of station/cell time:

```
hour      0   2   4   6   7   8  10  12  14  15  16  17  18  19  20  22
PeMS     .5  .3  .2 3.4 6.8 5.4 2.1 2.6 5.8 8.6 11  12 7.2 2.0  .8  .9
old*     .0  .0  .0  .4 2.6 2.9  .6  .4  .5 1.4 2.5 2.7 2.3 1.0  .5  .2
new*     .0  .0  .0 1.2 3.8 4.7 1.3  .3 1.1 3.2 6.5 9.3 8.3 4.8 1.4  .0
```
(* corridors up to 30,000 veh/day/lane)

| | RMS error, up to 30k/lane | RMS error, all PeMS volumes | slow share overall (real 3.4%) | episode median (real 55-80 min) |
|---|---|---|---|---|
| old | 3.7 pp | 4.0 pp | 0.9% / 6.5% | 165 / 335 min |
| new | **2.3 pp** (1.9 with capacity fit off) | **2.9 pp** (7.2 with it off) | 2.1% / 4.8% | 145 / 180 min |

### Still wrong (open)

- **Jams still last about twice as long as real ones** (median ~2.5-3 h vs ~1-1.3 h) and the evening peak runs about
  an hour late (most jams at 17:00-18:00, PeMS at 16:00-17:00). At ordinary volumes the model is now a little too
  calm (2.1% slow vs 3.4%); over all volumes a little too busy (4.8%). A CTM only clears when demand falls under the queue discharge rate; real
  drivers also leave early, divert and spread the peak. Fixing it needs elastic demand or a network, not a knob.
- **No night or weekend incidents.** Real roads are slow 0.3-0.9% of the night (crashes, roadworks); the model is 0.
- **State-averaged TMAS profiles flatten the directional peak.** The all-US builder averages stations per state
  (`tools/usdata/tmas.py`), so each direction gets a mix of AM and PM peaks. Real directional peaks are ~10-20%
  higher. Needs the builder to keep direction (data build on Aidan's PC; not changed here).
- The ensemble is synthetic: real bottlenecks (weaves, lane drops, grades) differ from a uniform ramp pattern, and
  PeMS D8 is one Southern California district in 2016.
- The 15% of PeMS station-days above 30,000/lane are probably partly lane-count errors in the occupancy estimate;
  they are kept in the "all volumes" score anyway.

## Warm-up: how long the model needs

Measured on 16 ensemble corridors x 48 half-hours (768 starts), demand noise off so the reference is exact.
Reference: the same corridor run continuously from midnight the day before. A start counts as warm when the cars on
the corridor are within 5% of the reference and at most 2% of cells differ in slow/fast.

| warm-up from an empty road | warm | worst car-count error | misses (by time of day) | LuaJIT cost, 20 km |
|---|---|---|---|---|
| 15 min | 92.6% | 59% | 08:00-24:00 | 3 ms |
| 1.5 h (old default) | 94.0% | 57% | mostly 16:00-22:00 | 19 ms |
| 3 h | 96.6% | 52% | 10:00-24:00 | 38 ms |
| 6 h | 99.0% | 35% | 12:00-18:00, 22:00 | 76 ms |
| 8 h | 99.5% | 35% | 14:00-18:00 | 102 ms |
| **from the last 03:00** | **100%** | **0%** | none | 13-150 ms (median 150) |

Free-flowing traffic is warm after one corridor travel time (~12 min). Jams are not: the state remembers back to the
last moment the road was free-flowing, which on a busy evening is mid-afternoon. 03:00 is the quietest hour of every
day type in PeMS and no model jam survives it, so the default warm start now runs from the last 03:00 to now
(min 0.75 h, max 16 h; `warmFrom_h`, `warmMin_h`, `warmMax_h`; `warmStart_h > 0` forces a fixed length). The part
older than the last hour runs at a 5 s step (inside the CTM's CFL limit; same jams as the 2 s step within one cell),
so 14.5 h at 17:30 costs ~95 ms per 20 km carriageway in LuaJIT offline. The load message and `events.jsonl`
(`corridor` event: `warm_h`, `warm_ms`) report the real cost in game.

Regression test: `test_macro.auto_warm_start_matches_a_full_day` (evening jam at 18:30: reference 9 slow cells,
auto warm-up 9, old fixed 1.5 h 2).

## Not tested in game

- The warm-start hitch on load and on each US-corridor move (`usFollow`, which reloads the corridor while driving):
  offline 0.1-0.3 s for two 20 km carriageways at worst; in game unknown.
- Whether the new jam frequency feels right from the driver's seat, and how the micro window (unchanged) looks
  inside the denser rush hours.
- Corridors from the all-US data (their volumes and TMAS profiles were not available here; only the synthetic
  ensemble and the built-in tier 4 defaults were run).
