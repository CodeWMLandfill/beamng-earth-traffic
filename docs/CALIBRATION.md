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
| 5b | **Queues too dense and too slow, so jams took twice as long to clear** (see below) | inside jams: 30 veh/km/lane, 1,630 veh/h/lane, 56 km/h | 44 veh/km/lane, 1,720, 39 km/h (first 0.6.0 pass; the original was denser still) |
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
- **Two-regime fundamental diagram** (`congestedBranch = 'measured'`): a congested cell receives `w (kj - k)` with the
  PeMS congested-branch fit (w 15 km/h, kj 133), a free-flowing one its capacity. See "Why jams lasted too long".
- Merge capacity 0.95 to **0.83** (fit; `mergeCapFactor`), lane drop factor now `laneDropCapFactor` (0.90, unchanged).
- Wave speed of the closed triangle 15 to **20 km/h** (jam density 128, matches PeMS 133); only used with
  `congestedBranch = 'triangle'` (the dashboard golden test).
- Entry queue capped at **2 km** of jammed road (`entryQueueMax_m`); the rest divert and are booked as diverted so
  the conservation check still balances.
- **Capacity from data** (`model.fitCapacity`): if a road's own data peak hour is more than its merges could pass
  (so the real road must have more capacity), its capacity is raised so that peak sits at 95% of it, by at most 30%,
  with a **per-road headroom** (sd 8%, fixed per road by a hash of its id and length). One identical margin put every
  busy road exactly at capacity, so all of them flicked in and out of breakdown.
- **Breakdown hysteresis**: a cell breaks down above 1.05 x critical density and recovers only below 0.90
  (`congestedAt`, `recoverAt`).
- **Day-of-week volume** (`corridor.DAY_FACTOR`): day shapes that are shares of one day (the built-in ones) now
  scale by day type: weekday 1.024, Saturday 0.988, Sunday 0.886 of AADT (PeMS D8: Saturday 0.965, Sunday 0.865 of
  a weekday). Before, a Sunday carried as many cars as a Tuesday. Count-based profiles (TMAS, detectors) already
  carry their day-type volume and are unchanged.
- Tier 4 profile = measured PeMS free-flowing-station shape; tier 4 volume 40,000 two-way per one-direction lane
  (20,000 each way); free-flow speed = posted x **1.04**.
- **Warm start by default from the last 03:00** (below).

## Result

Hourly slow share, weekday, percent of station/cell time:

```
hour      0   2   4   6   7   8  10  12  14  15  16  17  18  19  20  22
PeMS     .5  .3  .2 3.4 6.8 5.4 2.1 2.6 5.8 8.6 11  12 7.2 2.0  .8  .9
old*     .0  .0  .0  .4 2.6 2.9  .6  .4  .5 1.4 2.5 2.7 2.3 1.0  .5  .2
0.6.0a*  .0  .0  .0 1.2 3.8 4.7 1.3  .3 1.1 3.2 6.5 9.3 8.3 4.8 1.4  .0
0.6.0b*  .0  .0  .0 2.2 6.1 5.3 2.0 1.0 2.3 5.9 10.5 12.2 10.0 5.0 1.0 .0
final**  .0  .0  .0 5.2 7.7 6.8 3.0 2.5 5.7 7.2 9.3 11.5 7.8 3.8 1.0  .2
```
(* corridors up to 30,000 veh/day/lane; ** all PeMS volumes, the district's real mix)

| | RMS error, up to 30k/lane | RMS error, all PeMS volumes | slow share overall (real 3.4%) | episode median (real 55-80 min) |
|---|---|---|---|---|
| old | 3.7 pp | 4.0 pp | 0.9% / 6.5% | 165 / 335 min |
| 0.6.0a (closed triangle, merges 0.87) | 2.3 pp | 2.9 pp | 2.1% / 4.8% | 145 / 180 min |
| 0.6.0b (two-regime, merges 0.83) | 1.4 pp | 2.9 pp | 2.9% / 5.4% | 55 / 30 min |
| **final** (+ per-road headroom, hysteresis, day factors) | **2.1 pp** | **0.9 pp** | 2.1% / **3.5%** | **55** / 30 min |

The final model trades a little at ordinary volumes (slightly calm) for a much better fit over the district's real
mix of roads (hourly error 0.9 points, total slow share 3.5% vs 3.4%).

Weekends (Saturday + Sunday, all volumes): slow share 1.29% vs PeMS 1.26%, with the midday peak at the right hours
(PeMS 13:00-14:00: 4.8%; model 3.6-3.9%).

Episode durations p25 / p50 / p75 / p90, roads up to 30k/lane: new 25 / 55 / 140 / 240 min; PeMS 30 / 55-80 / 130-165 /
240-270 (the range is with and without merging slow spells split by under 15 min of faster speeds).

## Why jams lasted too long (and the fix)

The closed triangular diagram forced every queue onto one line from capacity (2160 at 20 veh/km/lane) to jam
density. At the bottleneck's discharge flow (~1,700 veh/h/lane) that line sits at 44 veh/km/lane and 39 km/h.
PeMS detectors inside jams (speed < 45 mph) read a median 30 veh/km/lane, 1,630 veh/h/lane and 56 km/h: real queues
hold about a third fewer cars per km and move faster. The real diagram is not a closed triangle: its congested branch
(w 15 km/h, kj 133, fitted in the Freeway Traffic Lab) passes ~1,700 at critical density, well under the 2,160
free-flow capacity (the "inverse lambda"; the gap is the capacity drop).

Too many cars stored per km meant longer queues that drained slowly from the tail, and speeds far under the 72 km/h
"slow" line, so no cell came out of a jam early. With the measured branch:

| inside jams | real (PeMS) | closed triangle | two-regime |
|---|---|---|---|
| density, veh/km/lane (p25-p75) | 30 (24-42) | 44 (41-47) | 26 (24-30) |
| flow, veh/h/lane | 1,632 | 1,722 | 1,594 |
| speed, km/h | 56 (45-64) | 39 (36-43) | 61 (52-67) |
| episode median, min | 55-80 | 145 | 55 |

With faster-clearing jams the merges had to be weaker to keep the amount of congestion (0.87 to 0.83).

### Still wrong (open)

- **Jam tails still come in short pieces on busy roads** (median 30 min per slow spell on roads above
  30,000/lane): the queue tail moves back and forth with each 5-minute demand burst, and queue speeds (~60 km/h) sit
  close to the 72 km/h "slow" line. The amount and timing of jams on those roads are right now (above); only the
  spells are chopped. Tried: recovery hysteresis down to 0.75, steeper queue branch; neither changed it.
- **19:00 is a little busy** (3.8% vs 2.0%): real drivers leave early or divert when a jam is building, which a
  single corridor does not model.
- **No crashes, breakdowns or roadworks.** Real roads are slow 0.1-0.5% of the night. Not added on purpose: in game a
  macro incident would block a lane with nothing visible in it. A follow-up could add incidents with a stalled-car
  or cone prop, cleared before the player's window reaches them.
- **State-averaged TMAS profiles flatten the directional peak.** The all-US builder averages stations per state
  (`tools/usdata/tmas.py`), so each direction gets a mix of AM and PM peaks. Real directional peaks are ~10-20%
  higher. Needs the builder to keep direction (data build on Aidan's PC; not changed here).
- The ensemble is synthetic: real bottlenecks (weaves, lane drops, grades) differ from a uniform ramp pattern, and
  PeMS D8 is one Southern California district in 2016.
- The 15% of PeMS station-days above 30,000/lane are probably partly lane-count errors in the occupancy estimate;
  they are kept in the "all volumes" score anyway.

## Warm-up: how long the model needs

Free-flowing traffic is warm after one corridor travel time (~12 min). Jams are not: the state remembers back to the
last moment the road was free-flowing, which on a busy evening is mid-afternoon. 03:00 is the quietest hour of every
day type in PeMS and no model jam survives it, so the default warm start now runs from the last 03:00 to now
(min 0.75 h, max 16 h; `warmFrom_h`, `warmMin_h`, `warmMax_h`; `warmStart_h > 0` forces a fixed length), beginning
from the 03:00 free-flow state. The part older than the last hour runs at a 5 s step (inside the CTM's CFL limit;
same jams as the 2 s step within one cell), so 14.5 h at 17:30 costs ~60-95 ms per 20 km carriageway in LuaJIT
offline. The load message and `events.jsonl` (`corridor` event: `warm_h`, `warm_ms`) report the real cost in game.

With the two-regime diagram, near capacity a merge has two stable states and tiny differences decide when it breaks
down, so a warm-up cannot reproduce one particular day exactly (with the closed triangle, the run from 03:00
matched a continuous run in 768 of 768 starts; a fixed 1.5 h in 94%, wrong for most evening jams). What matters is
the amount of jam at each hour. Share of cells slow, 120 corridors (up to 30k/lane), demand noise on, final model:

```
hour            7    8    9   12   15   16   17   18   19   20   22
full history  1.0  2.5  2.3  1.0  3.9  5.9  7.2  7.8  5.7  3.2   .7
warm 15 min    .3   .4   .0   .0   .7  1.0  1.8   .7   .1   .0   .0   mean abs diff 3.3 pp
warm 1.5 h     .6  1.9  1.0   .7  1.8  5.4  6.2  4.8  1.8   .1   .0   1.5 pp
warm 4 h       .4  2.2  2.2   .6  2.0  3.3  7.1  6.5  3.0   .7   .1   1.2 pp
warm 8 h       .8  2.5  1.9   .2  2.7  3.7  6.4  4.7  2.7  1.7   .2   1.2 pp
auto (03:00)   .8  1.9  1.6   .5  2.9  5.6  5.7  4.8  3.5   .7   .1   1.2 pp
```

Jams here are rare and heavy-tailed (one road with 70 slow cells moves an hour's figure by half a point), so
differences of ~1-2 points are sampling noise. Two checks that nothing carries over 03:00: on 12 roads, every one
was fully clear with empty ramp and entry queues at 03:00 on both simulated days, and a road started empty at
midnight had the same 18:00 jam as one with a whole previous day (30/24, 32/19, 71/71 slow cells). In every batch,
1.5 h loses most of the 19:00-20:00 jams. Regression test: `test_macro.auto_warm_start_matches_a_full_day`.

## Stop-and-go waves (micro model)

Real queues pulse. NGSIM US-101 (07:50-08:05, traffic-lab): waves run upstream at 21 km/h (IQR 20-22); per lane the
speed swings between ~20-38 km/h (10th percentile) and 52-60 km/h (90th) with periods of 2-6 min. PeMS's 5-minute
counts cannot resolve waves this short, so NGSIM is the reference.

The mod's micro model already shared traffic-lab's IDM, MOBIL, zipper and courtesy rules and its IDM settings, but
not the two things that make waves: the reaction delay (traffic-lab fitted 0.7 s to the NGSIM wave speed) with
Human Driver Model anticipation, and per-driver settings from the NGSIM pool. Both are in now (`config.v.reaction_s`,
`anticipation`, `driverPool`). traffic-lab's freeway case (3 lanes, on-ramp 700 veh/h, demand up to 6000 veh/h),
run in the mod's own model over a 5 km micro window:

| | wave speed | slow phase (p10) | go phase (p90) | period |
|---|---|---|---|---|
| NGSIM US-101 | -21 km/h | 19-38 km/h per lane | 52-60 km/h | 2-6 min |
| mod before (no delay, one IDM setting) | -17 km/h, 1-4 pairs | 33 km/h | 75 km/h | 4 min |
| mod now | -24 / -27 km/h | 13 / 14 km/h | 57 / 60 km/h | 4 / 11 min |

Waves are a little fast and the slow phases a little deeper than US-101's (a mild 15 minutes of data); the regression
test `test_waves.queue_behind_a_merge_runs_in_waves` requires 14-32 km/h and slow phases under 30 km/h. At 1700-2000
veh/h/lane with no bottleneck the window does not jam on its own (same as before). The macro model is unchanged:
the waves live in the micro window round the player (and its puppets and real cars); far traffic drawn from macro
cells is still a smooth queue. Cost: ~3 us per car per micro step (was ~2.3), 200 cars at 5 Hz = 0.003 ms a frame.

## Not tested in game

- The warm-start hitch on load: offline 0.1-0.3 s for two 20 km carriageways at worst; in game unknown. Moving the
  US corridor on no longer reloads it (1 km chunks, `stream.lua`): offline the move itself takes ~0.2 ms and warming
  the new kilometre 10-25 ms spread over 1 ms per frame; in game the extra cost is BeamNG.Earth's `toGame` for the
  new window's points, not measured.
- Whether the new jam frequency feels right from the driver's seat, and how the micro window (unchanged) looks
  inside the denser rush hours.
- Corridors from the all-US data (their volumes and TMAS profiles were not available here; only the synthetic
  ensemble and the built-in tier 4 defaults were run).
