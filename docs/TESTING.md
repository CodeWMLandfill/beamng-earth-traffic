# Testing the v1 build

The goal of v1 is to check every core system in the game. Work through the steps in order; each says what to look
at and what to send back. Everything the mod measures is also written to your user folder:

- `settings/hwTraffic/logs/log.jsonl` and `events.jsonl` (every swap, tier change, route, scenario, spike)
- `settings/hwTraffic/probes/P*.json` (probe results)
- `settings/hwTraffic/recordings/*.json` (saved recordings, see step 6)

Sending these files with a short note is the most useful report.

## 0. Offline tests (optional, on the PC)

```
pip install lupa
python tools/run_tests.py
python -m unittest discover tests/py
```

They check the Lua model against the dashboard's model (a 12-hour golden trace), car conservation, ramps, blocks,
the density cap, tier rules, a corridor pack, and run the whole mod on a fake engine for 150 s of frames. They say
nothing about how the real engine behaves: that is what steps 1 to 6 are for.

## 1. Smoke test (stock map, 10 minutes)

West Coast USA, spawn 12 traffic cars, drive onto the highway, **Build corridor here**.

Look at the **Overview** tab:
- Status green, "player on A", "pool 12".
- Cars: real up to 10 when cars are close, puppets 20 to 150, impostors drawn.
- Frame time and *ours* (our Lua per frame; the budget is 1 ms at High). Any module with errors is shown in the
  table; *Log* shows the message.
- *Engine API checks*: anything red is a game API that did not answer as expected.

Turn on the **Overlays** you need: `tiers` (green real, blue puppet, grey model only, orange yielding, yellow
promoting), `reach`, `macro`, `micro`, `routes`.

## 2. Probe pack (straight empty road, traffic spawned)

Run in the **Probes** tab, one at a time, on a long straight stretch with no traffic near you (the probes borrow
cars from the pool and put them next to you). Each writes a verdict and a JSON file.

| probe | what it answers | how |
|---|---|---|
| P1 swap spin-out A/B | does a moving teleport + wheel spin-up stop spin-outs, and which spin sign is right | stand still or drive slowly; 12 swaps at 90 km/h one lane to your left |
| P2 quaternion order | which rotation order lands the car on the target heading | it sets the right one for you |
| P3 puppet cost | frame time with 50/100/150 puppets in view | look ahead along the road |
| P4 AI sees TSStatic | does a real AI car brake for a puppet | two lanes left of you, 160 m ahead |
| P5 AI headway | the time gap the AI keeps behind you | drive at 60+ km/h on a straight road, then start |
| P6 driveUsingPath | a real car follows our route along the corridor | on a corridor |
| P7 impostor cost | debug-drawer cost of 500 to 3000 impostors | suggests the impostor cap |
| P8 rebase watch | how far real cars jump at a BeamNG.Earth rebase | drive 2 minutes on I-405 |
| P9 simplified mesh | which meshes load as puppets; their facing | 15 s of meshes with yellow arrows: the cars must face the arrows |

After P1 and P2 the mod uses the better setting. If P9 shows our puppet cars facing against the arrows, tick
`puppetFlip` in Config > Switches.

## 3. I-405 on BeamNG.Earth

With the pack built (docs/INSTALL.md), drive I-405 northbound from I-90.
- **Macro** tab: the data tier per direction, entry flow, the cells around you (density, speed, flow).
  The `balance` column should stay near 0 (cars are conserved).
- Real cars around you should keep their lane and speed, and swaps should not be visible closer than ~30 m.
  The **Swaps** tab lists every swap: settle time, heading error, and SPUN if a car spun out.
- **Tiers** tab: *Misses* counts cars that came within contact distance without being real. A few in heavy
  traffic are expected; many means the slot rules need tuning.

## 4. Scenarios

**Scenarios** tab, while driving on the corridor: block your lane, close two lanes, a slow car, a jam 2 to 4 km
ahead, rush hour, night, a ramp surge, an empty road, clear. Watch queues form and dissolve (macro overlay) and
the zipper merge at a block (micro overlay).

## 5. Presets, auto mode and the laptop

**Config** tab: presets Low / Medium / High set the puppet and impostor counts. Auto mode trims both when the
frame time is over the target (16.7 ms) and restores them when there is room; it reverses at most once per 10 s.
On the weaker laptop start with **Low**, then try Medium. Note the frame time and *ours* in each.

## 6. When something looks wrong

1. **Recorder** tab > *Save recording* (the last 10 minutes of the model).
2. Note what you saw and roughly when.
3. Send the recording plus `logs/log.jsonl` and `logs/events.jsonl`.

A saved recording can be replayed in the game as ghost boxes over the live traffic (Recorder > List recordings).

## Retest after 0.2

What changed is in docs/CHANGES.md. On I-405 (or the stock-map smoke test), 10 minutes each:

1. **Hitting puppets**: drive close behind cars, change lanes next to them, brake and accelerate. Tiers tab:
   *Safety bubble* "cars in it now" should match what you see next to you, and *waits* should stay near 0. Any
   car you can touch should show green with the `tiers` overlay.
2. **Real cars crashing**: watch the real cars round you for a few minutes. *Swaps blocked* counts swaps that waited
   for clear space; a crash anyway: Recorder > Save recording and note the time.
3. **Puppets in the sky**: drive under overpasses and sign gantries and over hills. Tiers tab: *Road height profile*
   with few "estimated" samples. Any puppet off the road: note where.
4. **Game AI cars coming back**: spawn more traffic cars than slots (e.g. 16), drive for a few minutes. *Parked
   cars re-parked* shows how often the game tried; nobody should drive around with their own logic.
5. **Weaving**: watch puppets and real cars for lane changes back and forth. *Route nodes rejected* shows how often
   a bad route point was skipped.

## Top-down GIFs (Capture tab)

1. Load the I-405 pack on BeamNG.Earth (you can be anywhere on the corridor). Capture tab: spot
   *Downtown Bellevue* (the only stretch with both directions; or *Totem Lake exit*), tick the times of day, check the line "Camera over ... at ... km".
2. Press **Record times of day** and leave the game alone for a few minutes (about 1.5 min per time of day).
3. When the debug window comes back, the Capture tab shows where the frames went
   (`settings/hwTraffic/captures/<date_time>/`).
4. On the PC: `pip install pillow`, then `python tools/make_gifs.py`. The GIFs are written next to the frames.

If the camera is in the wrong place, change `along_m` (metres along the road) or `height_m`. Screenshot and free
camera calls are new: if the run ends with no frames, the Overview's *Engine API checks* show which call failed.

## Car models (Models tab)

The puppets are low-poly lookalikes of the stock traffic cars, 11 variants (see docs/CAR_MODELS.md). To check them:

1. Park on a straight, empty road in daylight. Debug window > **Models** > **Lineup beside me**. Two rows of cars
   appear on your right: the front row is what puppets use (`<name>.dae`), the back row the two-level files
   (`<name>_lod.dae`). Each has a label and a yellow arrow pointing the way puppets drive.
2. Look at them from close up and walk around: paint on the body only, dark glass, wheels on the ground,
   lamps at the right end (red at the back, white at the front). If every car points against its arrow, tick
   `puppetFlip`. **Repaint** cycles the paint colours.
3. **Across the road at 30 / 80 / 150 / 300 m**: the same rows ahead of you. At 150 m and more the back row should
   switch to its plain far level (no wheels arches, no lamps) without popping badly; the front row never changes.
   If the back row looks broken (missing, all levels at once, an error in the console), keep `puppetLodShapes` off
   and send a screenshot.
4. Drive with traffic on the corridor: puppets now come in several shapes per type, sized to their car. Far traffic
   in daylight is drawn in each car's paint colour, with a cabin box nearer than 700 m (`impostorShapes`,
   `impostorCabin_m`). The table at the bottom of the Models tab counts puppets per variant.

## What is not verified yet

These are written from the game's Lua sources and earlier research but have never run in the game:
- the swap fast path (`setClusterPosRelRot` + `applyClusterVelocityScaleAdd`) and its rotation order (P2),
- the parking-brake and gear calls and the wheel spin-up sign used to stop spin-outs (P1),
- whether the AI sees puppets (P4); the mod caps real cars' speed from its own model either way,
- `ai.driveUsingPath` with `wpTargetList` on BeamNG.Earth's road graph (P6),
- the puppet material's instance colour and the mesh facing (P9), the debug drawer's shape calls,
- the ImGui calls of the debug window (if a tab shows "tab error", send the message).

## Known limits of v1

- Puppets are low-poly lookalikes, not the game's own meshes, so a swap still changes how a car looks a little;
  swaps are kept out of view or past 30 m. A puppet's variant does not follow the real car it swaps with.
- Puppet lights and all impostors are drawn with the debug drawer (cheap, but they look like debug shapes).
- Cars on ramps appear at the start of the acceleration lane and leave at the gore; there is no ramp roadway.
- Real cars choose their own lane (the game AI); the model follows them.
- Express toll lanes on I-405 are left out of the model.
- Crashes: the model does not react to a crashed real car yet (deferred to v2, as agreed).
