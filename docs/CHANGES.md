# Changes

## 0.9.2-test+playtest2+map (traffic map, debug window rebuilt, 2026-12-03)

- **Traffic map.** Owner: "a debug window that shows off the entirety of the current traffic simulated area with you
  at the center". New `debugmap.lua`: a top-down, north-up map centred on the player, in the debug window's new
  **Map** tab or a window of its own (ESC > Traffic > Debug > *Traffic map window*, key binding *hwTraffic: show /
  hide the traffic map*, console `hwTraffic_main.toggleMap()`). It shows every loaded carriageway cut into its macro
  cells (colour = speed against free flow, width = density per lane), the micro windows, every model car by LOD
  (soft body at its physics position, LOD 0, LOD 1, LOD 2, LOD 3), wrecks, our standby and parked pool cars, the
  game's own traffic that is not ours, swaps of the last 10 s, the LOD ranges now, where BeamNG.Earth has ground
  (the far ground rays every 200 m) and the physics-car budget against its cap. Wheel zooms, drag pans, hover names
  a car, right-click sends it to the car inspector. Swap records carry their position (`real.swaps[*].x/y`).
- **Debug window regrouped** (owner chose "regroup and drop old tools"): 14 tabs became 8: Map, Overview, LODs
  (slots, candidates, swaps, car inspector), Road (micro windows, macro cells), Data, Tune (presets, switches,
  tunables, overlays, freeze / isolate), Tools (scenarios, recorder), Log (with the engine API checks). The M0 probe
  pack, the GIF capture and the mesh lineup left the window: console `hwTraffic_main.runProbe('P1')`,
  `captureStart()`, `lineup(d)` / `lineupClear()`.
- **Debug costs nothing when off.** The debug window, map and overlay modules are loaded only the first time debug
  mode is on, and the recorder (last 10 min for a replay) keeps nothing while it is off (it built a table of every
  car twice a second for every player).
- Tests: `test_debugmap` runs the whole mod on the fake engine with debug mode off (nothing loaded or kept) and on
  (every tab and the map window draw without errors, ImGui balanced). The fake engine's ImGui gained the draw-list
  calls and table flags: before this the debug window had not run in the tests since debug mode went off by default
  in 0.8.2. `tools/render_debugmap.py` turns the map's recorded draw calls into PNGs (`HW_MAP_DUMP=map.json`).

## 0.9.2-test+playtest2+world (the game's traffic off the highways, 2026-12-03)

- **The game's own traffic on every other road** (Aidan: "add standard beam traffic outside of the highways when
  enabled"). New `worldtraffic.lua`, on by default (`worldTraffic`, ESC > Traffic > Other roads). The mod starts the
  game's traffic (`gameplay_traffic.setupTraffic`, simplified vehicles) once a level and the player's car are there, or
  uses the game's traffic if the player already started it. Our highways stay the mod's; every other road is the game's.
- **One physics budget of 10** (`physicsCap`). Our bound soft bodies plus the game's active traffic cars stay at or
  under it: the game gets `worldMax` (8) away from our highways and at most `worldNearHighway` (2) on or beside one,
  less when our wanted soft bodies need the slots (`setActiveAmount`, the game's vehicle pooling parks the rest). Our
  soft-body slots are what the game's active cars leave (`tiers` ctx.slotCap). The 2 standby cars stay outside the
  cap as before.
- **The game's cars stay off our highways.** A game car inside one of our carriageways' lanes, heading along it, for
  1 s is respawned elsewhere by the game (`forceTeleport`) once hidden (out of view or past 150 m). Until then, within
  400 m, it is pinned into our model like the player, so model cars and puppets follow it instead of driving through.
- **No fighting over vehicles.** While this is on, the game's traffic is never taken over (`autoTakeover` waits); a car
  of our pool that ends up in the game's traffic list is taken out again. Turning the mod off removes the game
  traffic the mod started and leaves traffic the player started alone.
- **In-game fix (run 20261203_130722_worldtraffic, I-405 at 17:00).** `setActiveAmount(2)` ran but left 8 cars
  active (physics 8-11, our soft bodies starved at 0-3), and `forceTeleport` put cars straight back near the player
  and onto the motorway (208 respawns in 10 min, 2-7 game cars on our lanes). Now the mod parks game cars itself:
  out of the game's traffic list and vehicle pool, switched off. A game car on our highway is parked once hidden; extra
  cars over the share are parked farthest hidden first (as many as it takes, never one in view). Parked cars go back
  to the game one every 3 s (`worldUnparkCool_s`), and only away from our highways.
- Engine calls are unverified (all pcall'd); without `setActiveAmount` the mod parks the farthest hidden extra game
  cars itself. Needs an in-game check: where the game spawns and re-activates its cars, and its respawns on Earth.

## 0.9.2-test (PR 19 merged with the overnight branch, PR 20; close cars in a jam, 2026-12-03)

- **Merged with the overnight bug pass (`fix/overnight-bugs`).** Conflicts in config, impostors (the LOD 2 boxes keep
  the overnight haze and view-scale and take the fade alpha and the LOD 1 profile), main and nearmodels (headlight
  beams run after LOD 0).
- **LOD 0 slots go to the nearest cars.** In the I-405 17:00 jam (run 20261203_054930_loadi405) the car right beside
  the player was drawn with the LOD 1 mesh made from LOD 0 about 5 m away: the slots went by screen size, and a car
  partly off screen beside you scored low against cars ahead. Now nearest first (a near car's distance counts
  `nearHysteresis` less).
- **LOD 1 made from LOD 0 only from 40 m out** (`lod1MinDist_m`, 15 % hysteresis). Nearer, a car without a LOD 0 slot
  is the hand-built lookalike; soft bodies demoted or failing a swap go to the lookalike too.

## 0.9.1-test (fixes from the first in-game `lod1` run, 20261203_042623_lod1, 2026-12-03)

- **LOD 1 keeps LOD 0's size.** Every LOD 1 came out smaller than its LOD 0 (11 of 20 past the bar; worst bastion
  23 cm narrower, bottom 10 cm higher): edge collapse moves a vertex to an end or the middle of an edge, so it cut
  mirror tips and the round bottoms of the tyres. The vertices on the faces of the model's box now carry a heavy plane
  for that face, so collapses keep them on it, and the result is fitted onto the shell's box at the end (pessima:
  box now within 1 mm; the fit moves it by about 1 mm). Cache files are now `_l1v2`, so every config is built again.
- **No more TSStatic alpha by default.** The engine ignores the distance-fade fields on TSStatic (alphaFadeEnable is
  only a dynamic field; the cars stayed solid at alpha 0.1). New `fadeStatic`: 'off' (default) never fades a static
  and never draws two for one car: LOD 0 <-> LOD 1 (the same outline now) swaps in one frame, and a static leaving for
  a soft body or a LOD 2 box stays solid under it while that fades in. Soft bodies (setMeshAlpha) and LOD 2 (debug
  draw alpha) still fade. 'instance' tries the alpha of instanceColor (unverified, the `lod1` suite judges it);
  'distance' is the old method.

## 0.9.0-test (LOD 1 made from the LOD 0 models, fades between LODs, 2026-12-03)

- **LOD 1 is now the car's own LOD 0 model, simplified.** Aidan: "model a new suite of LOD 1+ cars based on the LOD 0
  models. The overall shape is most important, so they can seamlessly change." For every config LOD 0 has a model
  for, `meshlod.lua` makes a LOD 1 model from that LOD 0 file on the player's PC (after the LOD 0 models, in the
  background, `lod1BuildMs` 3 ms a frame) and keeps it next to it: `settings/hwTraffic/near/<LOD 0 name>_l1v1.dae`,
  outline in `settings/hwTraffic/lod1/`. Nothing of the game's ships with the mod, as with LOD 0. The hand-built
  lookalikes stay for cars without a LOD 0 model (the semi) and while the models are still being made
  (`lod1FromNear` off = lookalikes only).
- **How.** Simplifying the LOD 0 model as it is tears it apart (dozens of separate panels, an engine bay). So the car
  is shrink-wrapped first: drawn into 4 cm cubes, the outside air flooded in from the edges (glass lets it through, so
  the seats and dashboard behind the windows stay), the faces between outside air and the car form one closed skin,
  each corner of it pulled onto the nearest point of the real model and given that point's material, texture
  coordinates, normal and colour; the glass panes are added back as they are. Edge collapse (Garland-Heckbert
  quadrics, link condition, material borders kept) then brings it to `lod1Tris` (2500). Pessima: 45 k -> 2.5 k
  triangles, about 4 s of LuaJIT once per config. Same frame and origin as LOD 0, and placed by LOD 0's box, so the
  two sit exactly on top of each other; same materials by name, so the paint is the same instance colour.
- **LOD 2 boxes take the same outline.** The day boxes of a car with a LOD 1 model use that model's height, bonnet
  line, cabin length and cabin position (`meshlod.profile`).
- **Fades on every LOD change** (`fade.lua`, `fade_s` 0.5 s, `fadeMode` 'auto' / 'off'). LOD 0 <-> LOD 1 and
  lookalike changes cross-fade (the old object fades out where the car is while the new one fades in); LOD 1 <-> LOD 2
  boxes and lights fade the same way; a soft body fades in at the swap while the model car fades out. A demotion (soft
  body -> LOD 0) shows LOD 0 at once: the soft body is gone that frame, and demotions wait for a hidden moment.
  Objects only carry fade settings while they fade. UNVERIFIED in game: TSStatic draws alpha from Torque's distance
  fade fields (`alphaFadeEnable`, `alphaFadeStart`, `alphaFadeEnd`), set each frame round the object's distance to get
  the alpha wanted; vehicles use `setMeshAlpha`. If the engine ignores the fields, set `fadeMode` 'off' (else a car
  shows both looks for 0.5 s at a change).
- **Fix:** `daetrim.index` skipped the "<" of a "</node>" right after "</instance_geometry>", so in our own LOD 0
  files every node nested in the one before and the transforms multiplied up (only seen when reading those files
  back, which LOD 1 does).
- In-game suite `lod1` (tools/harness/lod1_check.lua, criteria in its header): builds, boxes, placement, fade field
  probe, a held-alpha screenshot, frame time with LOD 1 from LOD 0 on/off and fades on/off.

## 0.8.0-test (LOD 0: the game's simplified traffic models on rails, 2026-12-02)

- **New LOD 0 between the soft-body cars and LOD 1.** The nearest cars (by screen size, at most `nearCap`: 8 / 14 / 20
  for Low / Medium / High, within `nearRange_m` 160 m in view, scaled by the LOD 1 weights) are drawn with the game's
  own simplified traffic model of the same config their soft body would be, still on rails (no physics). Under load
  the range shrinks with `config.rangeScale()`, never the count. Debug window: Overview LOD table, isolate `near`,
  overlay colour cyan; ESC menu settings `nearTier`, `nearCap`, `nearRange_m`.
- **The soft-body pool is the simplified traffic models.** "Soft body" means the game's traffic models (Aidan,
  2026-12-02), so `fleet.lua` spawns `simple_traffic` configs: each kind (`config.POOL[*].bodies`) takes configs whose
  `simple_traffic_model` slot is one of its bodies, read from the .pc files at runtime (parked twins and emergency
  vehicles skipped, `config.SIMPLE_SKIP`). Full models only as a fallback and for the semi (the game has no simplified
  semi; it stays LOD 1 until the soft body).
- **How the model is made.** The game's traffic_<body>.dae files hold every optional part side by side, so a static
  mesh of one would draw them all. `nearbuild.lua` reads the pool car's vehicle data (flexbodies, and the wheels /
  hubcaps / discs that driving configs carry as props, placed like the tire of their corner), and `daetrim.lua` writes
  one trimmed .dae per config to `settings/hwTraffic/near/` in the player's user folder (built once, reused while the
  config's parts stay the same). Nothing of the game's ships with the mod.
- **Seamless swaps both ways.** A swap prefers the pool car of exactly the config LOD 0 shows (`matchNearBonus`); a
  demoted soft body becomes LOD 0 in the same frame. Paint is the car's own colour on LOD 0 (`instanceColor`),
  matching the paint thread's plan to recolour the soft body to the LOD colour at bind.
- **The exact soft body more often.** In game only ~45 % of swaps out of LOD 0 got the pool car of the very model
  LOD 0 showed: every miss was a forced swap (a car close to the player) whose model had no free pool car. Now LOD 0
  picks the model with the most free pool cars per LOD 0 car already showing it; a car near its swap whose model has
  none free takes another of its look while out of view; a demoted soft body shows the model it was; and the pool
  default is 24 cars (was 17; a config.json saved before 0.8 with 17 takes the new default). Offline with a parked
  player for 10 min: 53 % before, 58 % with the picks alone, 85 % with pool 24, 92 % with 32. Swap records carry
  `tier`, `nearCfg`, `nearFree`, `cfg`; `real.stats.nearSwaps` / `nearSame` count them.
- Unverified in game: a built .dae loads as a TSStatic with the vehicle's materials; `getObjBox`; vehicles face -Y
  (`nearFlip`); `instanceColor` drives the `traffic_paint` palette; `core_vehicle_manager.getVehicleData`,
  `readFile` / `writeFile` on `/settings/...`; spawning with `config = 'vehicles/simple_traffic/<cfg>.pc'`.

## Unreleased (PR 12: test harness, 2026-12-02)

- **The mod's logs were never written in the game.** `log.jsonl` and `events.jsonl` were opened by their real path
  (C:\...), which the game's Lua sandbox refuses, so `settings/hwTraffic/logs/` stayed empty. They are now opened by
  the virtual path (`/settings/hwTraffic/logs/...`), with the real path as a fallback outside the game; the Overview's
  Engine API checks show `logFile.log` / `logFile.events`. Found by the automated test harness (docs/HARNESS.md).

## 0.7.2-test (LOD 1 cars stop bouncing, soft-body cars land on the road, 2026-12-02)

- **LOD 1 cars bouncing.** A drawn car's height now changes no faster than a car can climb (|v| x 0.12 + 1 m/s,
  `ground.limit`); a car shown again after a pause or off by more than 12 m is placed at once. Past the end of the
  road profile cars follow the profile's grade over the last 50 m instead of its last height held flat (on an 8 %
  grade that was up to 24 m off, then a jump when the profile reached them). A seed ray that misses (another
  carriageway on another level, the player in the air) no longer overwrites a measured sample with the player's
  wheel height.
- **Soft-body cars dropping in.** A swap put the reference node a fixed 0.5 m (own pool) or a ray-measured
  0.2-1.2 m (taken-over cars, measured while driving) above the road. Now each vehicle's ride height comes from its
  bounding box (reference node above the tyres, `world.vehRefClear`, once per vehicle) plus 5 cm, and the road
  height is the one its LOD 1 model was just drawn at, so the swap does not jump. The semi's trailer gets the same.
  Probes use it too.

## 0.7.1-test (puppets keep their paint, glass and lamps; a message when there is no road data, 2026-12-02)

- **White LOD 1 cars.** The materials file was `hwTraffic.materials.json`; BeamNG looks for `main.materials.json`
  next to a shape. Not finding ours, the game wrote grey stand-ins for all 7 `hwt_*` materials to
  `<user folder>/art/shapes/hwTraffic/main.materials.json`, which then shadowed ours on every start. Now: the file is
  `main.materials.json`; on load the mod removes a stand-in copy from the user folder (ours always has
  `instanceDiffuse` on `hwt_body`), registers the materials on mission start before any puppet loads, and writes our
  values onto any `hwt_*` material already registered (`shapes.MATERIALS`, generated with the meshes). Debug window >
  Models shows the result.
- **No road data.** The zip ships no corridor pack or US data (both are built on the player's PC). With neither, the
  status line now says so and where to put them (`settings/hwTraffic/corridors/` or `settings/hwTraffic/us/`, which
  survive mod updates) instead of just "no corridor loaded".
- `puppetLodShapes` stays off until the Models > lineup check passes in game.

## 0.7.0-test (combined test build: PR 8 + PR 9 + PR 10, 2026-12-01)

- One build with everything from 0.5.2 (PR 8), 0.6.0 swaps / pool / ESC tab (PR 9) and 0.6.0 calibrated macro,
  chunk streaming and stop-and-go (PR 10). Both PR 9 and PR 10 were numbered 0.6.0; their notes follow below.
- Where they overlapped: the LOD 2 (impostor) range keeps PR 9's adaptive range (the slider is the max, the range
  pulls in when the cap fills) and PR 10's slow-PC shrink (`config.rangeScale()`, down to 40 %) scales that max.
  The near-player density cap stays off (PR 10); PR 9's pool size and LOD 1 / LOD 2 caps are unchanged.

## 0.6.0 / PR 9 (the right kind of car on every swap, our own pool with semis, Traffic tab in the ESC menu, 2026-12-01)

- **Swaps keep the kind of car.** A swap used to take the first free real car, so a semi could turn into a sedan
  and a sedan into a pickup. `match.lua` now scores every free car against the model car: body first (same look 0,
  same kind 1, near kinds such as estate and crossover 3, other kinds 4-8), then length and height, then paint.
  Above `matchMaxCost` (4) the swap waits and the car stays a moving model. A car about to touch you (safety
  bubble, overlap, forced reach time) always gets a soft body: the most similar free car, even a semi for a car or a
  car for a semi (cost `matchSemiMismatch` 20), so you never drive through a car. Such a stand-in keeps the model
  car's own look and length, and a semi standing in for a car leaves its trailer parked.
- **The model car keeps the real car's look.** After a swap the model car takes the real car's look and paint, so
  when it goes back to a moving model later it looks like the car you just saw.
- **Our own pool** (`fleet.lua`, `config.POOL`). The game's traffic never spawns semis, so the mod spawns its own
  17 vehicles by default (sedans, full-size, hatchbacks, estate, SUVs, crossovers, pickups, van, minivan, and a semi with a dry
  van trailer) one every 0.5 s out of sight once you are on a highway. At most 10 drive at once; the rest stay parked
  and cost no physics. Turning the mod off deletes them. The game's own traffic cars, if any, still join the pool.
  Each car's kind comes from the game's body style for its model, else from its size.
- **LOD ranges follow the traffic.** Each level fills its count cap with the nearest cars first, so its range
  shrinks in heavy traffic and reaches out to the max range on quiet roads (LOD 2 in the offline test: 5.6 km on a
  200,000 vehicles/day road, the full 10 km on an 8,000 vehicles/day road). LOD 1 already ranked by screen size;
  LOD 2 now pulls its range in by 3% a frame while full and lets it out by 2% a frame while under 85% (switch
  `adaptiveRange`). The debug window's Overview and the ESC menu's Performance page show each level's cars, cap,
  range now and max range.
- **Quiet roads show their far cars.** LOD 2 rounded each 200 m cell's car count, so a road with under half a car
  per cell showed none; a fixed per-cell offset now keeps the right average and a steady count.
- **LOD 1 and LOD 2 settings** (ESC menu > Traffic > Performance): max LOD 1 models (10 to 300) and LOD 1 range,
  max LOD 2 cars (0 to 5000) and LOD 2 range by day and at night (1 to 10 km). They start from the preset; changing
  one makes the preset "Custom".
- **Pool size setting** (`poolSize`, 11 to 40, ESC menu > Traffic > Performance): one of each kind first, the
  rest by the default mix. A change applies at once: missing cars spawn, spare parked ones are deleted.
- **Standby by kind.** The cars kept ready for an instant swap are the best stand-ins for the next cars to be swapped
  (a semi coming up gets the semi ready).
- **Semis with trailers.** The model semi is as long as the real tractor + trailer; the trailer is placed behind
  the tractor on the same lane at the same speed and hitched (`hwTrafficVE.couple`).
- **LOD names.** What the menus, the debug window and the overlays show is now, nearest to farthest: **LOD Soft
  Body** (physics car, was "real"), **LOD 1** (moving model, was "puppet"), **LOD 2** (far cars and lights, was
  "impostor"), **LOD 3** (simulated, not drawn, was "micro-only") and **LOD 4** (traffic flow only, was "macro").
  The debug window's Tiers tab is now **LODs**. Code and config keys keep their old names (`config.LOD`).
- **Traffic tab in the ESC menu** through the game's own pause menu API (`ui_pause_actions.registerModTab`,
  `pausetab.lua`, Vue cards in `ui/ui-vue/mods/hwTraffic/`): on/off and the pool, performance settings, debug.

Not tested in the game yet: the stock model names in `config.POOL`, the body style key names, reading paint
colour, the trailer hitch function names and hitch spacing (`semiOverlap_m`), and the Vue cards.

## 0.6.0 / PR 10 (macro model calibrated on PeMS, warm traffic from the start, 2026-12-01)

The macro model was checked against real detector data (PeMS District 8, 170 stations, 62 days); details and
numbers in docs/CALIBRATION.md.

- **Rush hours that look like real ones.** At ordinary volumes the old model almost never jammed (0.9% of the time
  slow vs 3.4% real), and the busiest roads jammed from the morning peak to midnight. Now: AM and PM peaks at about the
  right hours, jams clear in the evening; hourly error vs PeMS down from 4.0 to 0.9 points.
  Changes: demand scatter (daily level and 5-minute Poisson blocks), merges at 0.83 of capacity, wave speed 20 km/h,
  entry queue capped at 2 km, capacity raised where a road's own data says it carries more, measured default day
  shapes and volumes, free-flow speed posted x 1.04.
- **Always warm traffic.** The warm start now runs from the last 03:00 (at least 45 min, at most 16 h) instead of a
  fixed 1.5 h, which missed every jam that began earlier. The load message shows how long it warmed and the time
  it took.
- **Jams clear as fast as real ones.** Queues were twice too slow to clear because the closed triangular diagram
  packed them at 44 veh/km/lane and 39 km/h; PeMS queues run at 30 and 56 km/h. A congested cell now follows the
  measured congested branch (two-regime diagram): median jam 55 min (PeMS 55-80, was 145).
- Warm starts begin from the 03:00 free-flow state instead of an empty road.
- **Busy roads and weekends.** Each road gets its own capacity headroom (busy roads were all set exactly at
  capacity and flicked in and out of jams), breakdowns hold until the queue has drained (hysteresis), and the
  built-in day shapes scale by day of week (a Sunday carried as many cars as a Tuesday). Over the district's real
  mix of roads the hourly error is now 0.9 points and the total slow share 3.5% (real 3.4%); weekends 1.29% (1.26%).

- **The corridor streams in 1 km chunks.** A US-data corridor used to reload whole (new model, new warm start,
  every car round you respawned) when you came within 3 km of its end. Now every kilometre you drive, the kilometre
  furthest behind is dropped and one is added ahead; everything on the road that stays keeps its state, and the new
  kilometre arrives warmed (from 03:00 like a fresh load, fed with the flow the model sends down the road, with any
  queue its bottlenecks push back). Offline: ~0.2 ms per move plus 10-25 ms of warming spread at 1 ms per frame.
  A jump of more than 4 km still reloads. Windows snap to 200 m along the chain. Settings: `usChunk_m`,
  `usStreamMax_m`, `usPrewarmLead_m`, `usPrewarmPad_m`, `usPrewarmBudget_ms`.

- **Stop-and-go waves.** The micro model is now the full traffic-lab sim: on top of the IDM + MOBIL it already
  shared, every driver has a 0.7 s reaction delay made up for by looking ahead (Human Driver Model), a hard brake
  goes through at once, and each car drives like one of 138 real NGSIM US-101 drivers (`driverpool.lua`). A queue
  now pulses: waves run upstream at 18-27 km/h (NGSIM 21), slow phases ~11-14 km/h, go phases 45-60 km/h, period
  about 4-11 min. Without the delay the same queue was one steady crawl (no slow phase under 30 km/h).
  The micro window's front cars now follow a slow macro road ahead of the window (before, they drove off at 80 km/h
  into a 2 km/h macro queue). The density cap next to the player is off; slow PCs shrink the micro window and the
  impostor range (down to 40 %) instead. Real (soft-body) cars stay at 10. The macro model is unchanged, so the
  calibrated jam lengths and durations hold.

## 0.5.2 (cars you can see go soft-body first, near-tier probe, 2026-12-01)

- **Cars in view and close by rank first for soft-body slots.** A car in the camera's view gets up to 50% off its
  reach time for ranking (most near the centre of the view and close, nothing past 150 m); any car within 40 m gets
  up to 40% off. They are swapped earlier, while still far enough away for the swap to be hidden, and are kept
  longer. The safety bubble, forced swaps and misses still use the true reach time. Config: `losRange_m`,
  `losBonus`, `closeRange_m`, `closeBonus`.
- **Probe P10 "Near tier: car without physics".** BeamNG documents no way to show a vehicle with its physics paused;
  a switched-off car is hidden as well. P10 tries what is left on one pool car and screenshots each stage: the car
  switched on (reference), the vehicle object's engine methods with physics/freeze/sleep/LOD/hide in their names,
  the car switched off and then unhidden, and the car model's own `.dae` files placed as static meshes. Stand still
  on a road with traffic taken over, run it from Debug window > Probes, then send `settings/hwTraffic/probes/P10_*`.

## 0.5.1 (swap choice follows the motion vector, 2026-12-01)

Which model cars become real (soft-body) cars now follows where the player is **moving**, not where the car is
pointing.

- **Driving against the traffic works.** The player's carriageway is picked by position; direction only counts when
  taking a new carriageway, and then it is the direction of travel in either sense. Before, the body heading had to
  point along the carriageway, so after a U-turn the player was on no carriageway and no car was ever swapped.
- **Reach times and the safety bubble use the signed velocity.** Ahead / behind is the side the player is moving
  towards; closing speeds include the player's speed in either direction (an oncoming car at 30 m/s with the
  player at 30 m/s closes at 60 m/s).
- **Predicted path.** `motion.lua` keeps the motion vector, how fast its direction is turning, and where the
  steering input says it is about to turn (steering counts only while the tyres grip; in a slide the measured
  turn rate is used). Tiers look for the first contact on that predicted path, so a car the player is sliding or
  steering towards is swapped earlier. The steering sign is learned while driving (needs a few seconds of normal
  cornering), so until then only the measured motion is used.
- **No flicker.** In a spin the body pointed backwards for a moment, the player dropped off the carriageway and
  every real car was handed back and taken again. Now the carriageway is kept for 2 s off its width, reach times
  rise at most 3 s per second (they drop at once), and cars stay in the safety bubble 0.75 s after leaving it.
  In the offline test this halves swaps in normal driving (82 to 40 in 3 min) with no extra misses.
- Debug window > Tiers shows the motion line (speed with / against traffic, sideways speed, turn rate now and
  predicted, slip, steering).

## 0.5.0 (combined build, 2026-12-01)

One build with everything from the open 0.4 to 0.4.1 work, plus a master switch:

- **0.4 / 0.4.1** (PR #4): real cars no longer turn toward bridge nodes, impostors stop flashing, swaps pick a gear
  for the speed, swap yaw guard, watchdog re-park loop fixed. Details below.
- **Lookalike car models** (PR #5): puppets and impostors use hand-built lookalikes of the stock traffic cars
  (11 variants, `tools/make_meshes.py`), debug window > Models tab. Config > Switches `puppetLodShapes` (off by
  default) and `impostorShapes`. See [CAR_MODELS.md](CAR_MODELS.md).
- **All-US highway data** (PR #6): `tools/build_us.py --state XX` builds every motorway in a state; the mod loads the
  road under the player and follows it, debug window > Data tab and the quality overlay show source and grade. See
  [US_DATA.md](US_DATA.md).
- **New: turn the mod off completely.** The "Traffic: On/Off" UI app (UI apps menu), the *Turn the traffic mod off*
  button on the Overview tab, or the console `hwTraffic_main.setEnabled(false)`. Off hands every car back to the
  game's traffic, removes the puppets, drops the corridor and stops all per-frame work: no debug window, overlays,
  impostors or auto-loading. The choice is saved in `settings/hwTraffic/config.json`, so it stays off after a
  restart until turned back on (`hwTraffic_main.setEnabled(true)` or the app).

## 0.4.1-v1test

- **Cars swinging round 90 degrees right after a swap** (Aidan's video): the swap told the car to select gear 1 at
  motorway speed. The engine braking locked the driven wheels and rear-drive cars slid round sideways; front-drive
  and automatic cars mostly did not, so it looked like "only some cars". The car now picks a gear for its speed
  (`hwTrafficVE.gearFor`) and its own shifting takes over.
- **Swap yaw guard:** a car that turns more than `swapYawLimit_deg` (25) off the road in its first 2 s is put back on
  its lane centre, heading along the road at the model speed, and primed again; after `swapYawRetries` (2) it goes
  back to a puppet. Counted as "swap slews" in the Tiers tab, logged as `swapYaw` events.
- **Watchdog loop:** parked cars were re-parked every second because the watchdog compared them with the graveyard
  spot they never reached. It now compares with where the car actually sits after parking.
- Retest: drive past traffic at speed for a few minutes; no car should turn across the lanes after it becomes real.
  The Tiers tab "swap slews" count should stay near 0 (each one is a rescue, not a crash).

## 0.4.0 (real cars turning 90 degrees, impostors flashing, 2026-12-01)

**Real cars turning 90 degrees (real.lua).** The AI route was built from the road-graph node nearest to points on our
line, checked only in plan view. Where a street crosses over the highway on a bridge, the bridge's node lies right on
our line, so it was accepted: the AI was told to drive to the bridge and turned across the lanes to get there (only
cars passing under a bridge did it). Route nodes must now be within 4 m of the road height and on an edge that runs
along the road. Reproduced in the tests with a bridge in the fake road graph.
- New: a real car heading more than 35 degrees off the road is logged as a sharp turn (car, place, route nodes,
  nearest road) and its route is re-planned. Tiers tab: sharp turns, lane wander per car (distance from lane centre,
  lane changes per minute), rejected route nodes by reason.
- New switches: Config > Switches > `realDrive` = path (default) / pathNoAvoid / traffic, and `aiAggression`.

**Impostors flashing (impostors.lua).** Far pseudo-cars were placed at (model time x cell speed), so every small
change of a cell's speed moved them all by up to hundreds of metres. They now move by a phase that advances with the
speed each frame. The per-frame time cap also cut drawing off at a different point each frame; it now adjusts a
count cap slowly instead, so the same impostors are drawn every frame.

## 0.3.7 (capture: manual exposure at night, 2026-12-01)

- Wrong: night frames stayed black with the 0.3.5 exposure bias (03:00 mean pixel 4 of 255 either way).
- Now night times (20:30 to 06:00) switch the game's exposure to manual (`autoExposure` off, `manualEV`
  `capture.opts.nightManualEV`, default 2, lower = brighter); day times and the end of the run put the game's own
  settings back. Tune live in the console: `require('hwTraffic/capture').opts.nightManualEV = <value>`.
- Retest: Record times of day with 03:00 ticked; the 03:00 frames should show the road and cars.

## 0.3.6 (right lanes no longer jam near on-ramps, 2026-12-01)

- Wrong: in busy traffic the right two lanes filled up while the left ones ran. Lane-0 cars eased off for any
  ramp car waiting to merge up to 60 m ahead, even one stopped at the end of the acceleration lane, so lane 0 stopped
  behind the ramp queue and the queue never found a gap.
- Now lane 0 only makes room for a ramp car still moving faster than 5 m/s. Offline on the I-405 pack near
  capacity: cars per 400 m in lanes 0/1/2 went from 37/22/13 to 14/13/11; light traffic unchanged.
- Retest: a busy time (07:45, 17:15) at an on-ramp; lanes should load evenly, lane 0 a little busier at the ramp.

## 0.3.5 (capture: your camera view, brighter nights, 2026-12-01)

- New default spot **Current camera view**: the camera's position and angle when you press Record are held for
  the whole run (fly the free camera to the view you want first). The car is parked on the road nearest the view.
- Night times of day (20:30 to 06:00) are filmed with +4 EV exposure bias (`capture.opts.nightEV`); the first
  03:00 frames were black except the lamps. The game's own bias is put back at the end.
- Retest: free camera to a view, Capture > Record times of day with 03:00 ticked; the 03:00 frames show the road.

## 0.3.4 (capture: fresh traffic for each time of day, 2026-12-01)

- Wrong: a jam from one time carried into the next (southbound backed up at 03:00). The warm start continued from
  the old model state.
- Now each time of day (and the return to your own time) starts from an empty road, drops the micro window first,
  then warm-starts 1.5 h of that time's demand.
- Retest: Record times of day; 03:00 should be near empty in both directions.

## 0.3.3 (cars no longer jump in and out of the ground, 2026-12-01)

- Wrong: puppets often jumped up and down, in and out of the road. Each car's small height correction was replaced
  by every new ray (road mesh one time, terrain under it the next) and reset to 0 on a miss, and cars just past
  the end of the road profile swapped between the profile and the corridor line's height (metres apart).
- Now a missed ray keeps the last correction, a hit moves it only part of the way (`ground.CORR_BLEND` 0.35), it
  is capped at +-0.6 m, and past the profile's end a car holds the nearest profile height (within 300 m).
- Retest: watch puppets near you and in a capture GIF; they should stay on the road surface.

## 0.3.2 (capture: frames written, Bellevue spot, 2026-12-01)

- Wrong: no frames were written ("no screenshot file at ..."). BeamNG 0.40 takes screenshots through its
  `screenshot` module (`createScreenshotTracked`); the old global `createScreenshot(path, fmt)` wrote nothing. The
  capture now uses the module (folder made first), the old call only as a fallback.
- New default spot **Downtown Bellevue**, half way between I-90 and SR-520: the only stretch where the I-405 pack
  has both northbound and southbound. Totem Lake stays in the list.
- Retest: Capture tab > Record times of day; frames appear in `settings/hwTraffic/captures/<run>/<time>/`, then
  `python tools/make_gifs.py`.

## 0.3.1 (capture: car no longer falls out of the map, 2026-12-01)

- Wrong: during "Record times of day" the parked player car fell out of the map and the fall unloaded the map. The
  car was moved up to 14 km to the Totem Lake spot, set down unbraked at a guessed height and never held, so it
  rolled off or dropped through while BeamNG.Earth swapped the terrain blocks under it.
- Now the car is frozen for the whole run, set down on the real ground once it has loaded, and put back (and
  frozen again) whenever it moves; it is let go at the end or on Cancel. The log says "player car had moved" each
  time it had to be put back.
- Retest: Capture tab > Record times of day at Totem Lake; the run should finish and the map stay loaded.

## 0.3.0 (top-down GIF capture, 2026-12-01)

- New **Capture** tab in the debug window: "Record times of day" films the traffic from straight above one spot for
  several times of day (default 03:00, 07:45, 12:30, 17:15; 21:00 optional). Spot: the I-405 Totem Lake exit
  (NE 124th St; the camera centres just before the nearest northbound off-ramp) or "Where I am now".
- For each time: model clock and sky set, model warm-started and the micro window refilled, 90 s of traffic settles
  (run 4x faster), then 48 frames every 0.15 s of model time (a 7 s GIF at real speed, 6.7 fps).
- While it runs your car is hidden and left out of the model, real cars are parked so every car is a puppet,
  impostors and overlays are off, and the debug window is hidden. All of it is put back at the end.
  Stop early: console `hwTraffic_main.captureCancel()`.
- `python tools/make_gifs.py` (needs `pip install pillow`) turns the newest run into one labelled GIF per time of
  day (cars in view, mean speed, flow) and `compare.gif` with all times side by side.

## 0.2.0 (fixes from the first in-game test, 2026-12-01)

Reported: puppets in the sky; unused game AI cars coming back with their own logic; cars weaving instead of keeping
their lane; real cars crashing into each other; the player crashing into puppets.

**Which cars are real (tiers.lua)**
- Safety bubble round the player: any model car in your lane or the next one, within 35 m ahead / 20 m behind
  (plus 2.5 s of closing speed), must be real. These go first, skip the "wait until hidden" rule, can take the slot
  of any real car outside the bubble at once, and up to 3 can swap in one frame.
- Earlier promotion: 7 s ahead when slots are free (was 5), 4 s when busy (was 3); forced swap at 2 s (was 1).
- Demotion only outside the bubble, at reach time over 9 s (was 6), and only when the car is out of view or more
  than 30 m away. A car right next to you no longer turns into a puppet.

**No crashes at the swap (real.lua, micro.lua)**
- A swap-in needs clear space: 2 m ahead and behind and 0.6 m beside, against you and every real car. If the spot
  is taken the swap waits.
- The swapped-in car lands on its lane centre heading along the road (a car caught mid lane change landed
  diagonally between lanes).
- A model car can no longer sit inside a real car or you: it is pushed out along its lane.

**Puppets in the sky (new ground.lua)**
- Road height comes from a profile built outward from your own wheels, every 10 m, with short rays that start only
  2.5 m above the expected road. v1 cast rays from high up and landed puppets on overpasses and sign gantries.
- Swapped-in real cars use the same height. The elevation calibration now uses the road under your car only.
- Standby real cars wait 2 km to the side and 600 m up (were 400 m straight above you, visible in the sky).

**Unused game AI cars (real.lua)**
- Taken out of the game's vehicle pool as well as its traffic list, and their AI is switched off.
- A watchdog checks every second: a parked car that the game switched on or moved is parked again, and traffic
  cars the game spawns later are taken over too.

**Weaving (micro.lua, real.lua)**
- Model cars: no change straight back to the lane just left within 30 s, and a 7 to 13 s pause after each change.
- Lane positions no longer jump half a lane where the OSM lane count changes (blended over 120 m).
- A real car on a lane line no longer flips lanes every frame in the model (hysteresis).
- AI routes: waypoints every 150 m on the carriageway centreline, and only nodes on our carriageway (v1 sometimes
  picked a ramp node and the AI crossed lanes to reach it). Routes are re-planned less often.

**Debug window**: the Tiers tab shows the bubble (cars in it, bubble swaps, waits, blocked swaps), re-parked cars,
late takeovers, rejected route nodes and the road height profile.

**Retest**: see "Retest after 0.2" in docs/TESTING.md.
