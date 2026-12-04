# Automated in-game test harness

Lets an agent run the mod in BeamNG and find bugs from raw data, with nobody at the PC: no clicking, screenshots
only on request. Plan and reasoning: "hwTraffic automated test environment: plan" (Claude Doc, 2026-12-02).

```
tools/harness/run.py  --(install mod/ + mod_dev/ into the TEST user folder, launch BeamNG)-->  game
        |   inbox/<n>.json  ->  hwTrafficDev_harness (mod_dev/)  ->  outbox/<n>.json
        |   heartbeat.json (1 Hz: run, sha, fps, readiness)   runs/<run>/tele.jsonl (engine read-backs)
        v
runs/<run>/  tele.jsonl  log.jsonl  events.jsonl  beamng.log  runner.log  report.json  report.md
        checkers.py (offline, also in the cloud)  ->  verdict + diff against the last passing run
```

## Rules (agreed with Aidan, 2026-12-02)

- Game runs on Station68 **only when Aidan asks** (`--asked`) **or nightly 03:00-07:00 Pacific** (after 15 min
  without input). `run.py` refuses otherwise, and always refuses while BeamNG is already running.
- Always a **separate test user folder** (`-userpath`, `user_root` in local.json). The runner refuses a folder inside
  `%LOCALAPPDATA%\BeamNG`. Aidan's own mods and settings are never touched; road data is copied from them read-only.
- The dev harness can run any Lua chunk. It only listens while `key.txt` (written by the runner, one per run) exists,
  and every command carries that key. The dev build lives only in the test user folder; the player zip
  (`tools/make_zip.py`, `mod/` only) never contains it.
- Commands change the mod's config **in memory only** (never `config.json`). Auto mode is forced off during runs.

## Files

| Path | What |
| --- | --- |
| `mod_dev/lua/ge/extensions/hwTrafficDev/harness.lua` | extension `hwTrafficDev_harness`: mailbox, key, heartbeat, commands |
| `mod_dev/lua/ge/extensions/hwTrafficDev/tele.lua` | telemetry read back from the engine (TSStatic and vehicle objects) |
| `mod_dev/scripts/hwTrafficDev/modScript.lua` | loads the harness |
| `tools/harness/run.py` | the runner: guards, install, launch, steps, watchdog, collect, report |
| `tools/harness/suites.py` | suites as Python lists of steps |
| `tools/harness/checkers.py` | offline checkers + baseline diff |
| `tools/harness/report.py` | report.json / report.md, baseline lookup |
| `tools/harness/mailbox.py` | the host side of the mailbox |

## Commands (`{"key": run, "cmd": ..., args}`)

`ping`, `status`, `lua {code}`, `reload`, `config {v, t, seed, preset}`, `enable {on}`, `buildHere {ahead, behind}`,
`loadUS`, `scenario {id}`, `probe {id | id+result | cancel}`, `teleport {x,y,z,dx,dy | s ('here' or m), lane,
shoulder, ahead, cw}`, `freeze {on}`, `drive {mode, speed_kmh}`, `setTime {hour, play}`, `record {on, near_m,
nearHz, farHz}`, `mark {name}`, `screenshot {name}`, `quit`.

`reload` drops every cached `hwTraffic/*` module before reloading `hwTraffic_main` (else old code keeps running),
then the runner must `buildHere` / `loadUS` again. The heartbeat's `sha` is read from `/hwTraffic_build.txt`, which
the runner writes into the installed mod; a run whose sha differs from the code is refused.

## Telemetry lines (`tele.jsonl`)

`pl` player (engine pose; `road` = ref node minus ride height = road truth), `p` LOD 1 puppet (TSStatic engine
position and yaw, model target `tz`, `ray` from 0.5 m above the puppet), `r` soft-body car (engine pose, velocity,
up, yaw rate, model, body of the vehicle vs body of the model car), `pk` parked pool car, `e` mod events (swap, tier,
route, rebase, spike), `f` frame (ours per module, `teleMs` = the recorder's own cost), `m` marks, `hb` heartbeat.

## Checkers

`lod1_bounce`, `lod1_off_road`, `lod1_no_ground`, `swap_drop_in`, `swap_spin`, `swap_mismatch`, `weave`, `parked_cars_moving`,
`ours_ms_p95`, plus run validity (fps under 50 = window unfocused, auto mode on, too little ready time). They only
count samples while the heartbeat says ready and outside a rebase (+-3 s, 10 s settle). Thresholds are at the top of
`checkers.py`. **Gate (M2):** a checker is trusted only once it fires on 0.7.1-test (bounce, drop-in) and not on
0.7.2-test; until then treat its numbers as provisional.

### Gate result (2026-12-02, West Coast USA smoke, 2 runs per build)

`run.py --suite smoke --asked --baseline none --mod-from <ref> --overlay mod/lua/ge/extensions/hwTraffic/corridorLoad.lua`
(the overlay gives both builds the fixed 11 km corridor; the harness and checkers are this branch's, 52657a2).

| metric | 0.7.1 run 1 | 0.7.1 run 2 | 0.7.2 run 1 | 0.7.2 run 2 | verdict |
| --- | --- | --- | --- | --- | --- |
| swap_drop_in (% of swaps) | 75.4 (n 61) | 78.4 (n 37) | 6.1 (n 33) | 2.3 (n 86) | **trusted**: 12-30x apart |
| lod1_bounce (per car-km) | 7.25 | 6.29 | 5.99 | 4.26 | provisional: right way, only 1.4x |
| lod1_off_road (per car-km) | 1.91 | 1.63 | 1.48 | 1.08 | provisional: right way, 1.4x |
| swap_spin (% of swaps) | 9.8 | 29.7 | 18.2 | 53.5 | not trusted: noise, no gate signal |
| swap_mismatch (% of swaps) | 0 | 2.7 | 3.0 | 5.8 | no gate signal (not expected) |
| weave (per car-km) | 0.34 | 0.12 | 0.09 | 0.25 | no gate signal (not expected) |
| parked_cars_moving (cars) | 14 | 15 | 13 | 15 | not trusted: counts every pool car once |
| ours_ms_p95 (ms) | 1.85 | 2.12 | 1.96 | 2.05 | cost, no gate |

Runs: `20261202_140232_smoke`, `_141047_`, `_140640_`, `_141455_` (fps p50 about 97). car-km per run 37-62.

Why bounce barely separates: 0.7.2 rate-limits the drawn height (ground.limit) and fixes the profile edge; on West
Coast USA the remaining "bounces" are puppets on bridge ramps whose height follows the model in 5 Hz steps (pairs of
equal samples at 10 Hz). A fit-based residual (height minus a +-0.6 s line, no ray) gave 10.5 vs 7.9 per car-km, no
better. Next: run the gate on BeamNG.Earth terrain (where the 0.7.1 bounce was seen), and sample puppets at the model
step rate. Thresholds left unchanged; two checker fixes went in instead: full-precision telemetry (diag.json's '%.4g'
wrote heights in 0.1 m steps) and skipping road rays that hit an overpass (> 1.5 m from the car).

## Setting up the PC (probe M0, needs Aidan's go)

1. `copy tools\harness\local.example.json tools\harness\local.json`; set `beamng_exe` and `user_root` (e.g.
   `C:\BeamNGTest`, outside `%LOCALAPPDATA%\BeamNG`).
2. Probe the unknowns, writing the answers into local.json and this file:
   - does `BeamNG.drive.exe -userpath C:\BeamNGTest` start with that folder (and does it nest a version folder:
     `mods_dir`)? How long to the main menu and to West Coast USA?
   - does the harness load from `mods/unpacked/hwTrafficDev` (`hello.json` appears)?
   - mailbox round trip time; `reload` leaves no extra vehicles or puppet objects (heartbeat `objects`);
   - fps when the window is unfocused or minimised (the checkers mark runs under 50 fps invalid);
   - the freeway pick (`suites.FREEWAY`) lands on the West Coast USA freeway; `freeze` and `shoulder` hold the car;
   - how to start BeamNG.Earth with the test folder from a script (`earth_cmd`, `{user_root}` is substituted).
3. `python tools\harness\run.py --suite smoke --asked`, then read `runs\<run>\report.md`.

### Probe M0 results on Station68 (2026-12-02)

- **Paths.** Game: `C:\Program Files (x86)\Steam\steamapps\common\BeamNG.drive\BeamNG.drive.exe` (it starts
  `Bin64\BeamNG.drive.x64.exe` plus 5 helper processes of the same name). Test folder: `C:\BeamNGTest`.
  local.json: `user_root` `C:\BeamNGTest`, `mods_dir` `C:\BeamNGTest\current\mods`, `earth_cmd` / `earth_env` below.
- **3a -userpath.** Works. `BeamNG.drive.exe -userpath C:\BeamNGTest` makes and uses a version folder:
  `C:\BeamNGTest\current\` (beamng.log: `user path: C:\BeamNGTest\current\ (Command line argument (-userpath))`).
  Mods: `C:\BeamNGTest\current\mods`. The game still rewrites `%LOCALAPPDATA%\BeamNG\BeamNG.drive.ini` (same
  content, new timestamp); nothing else in the normal folder is written. Main menu at about 11 s (beamng.log
  `show main menu`). A fresh folder opens on the "online features" consent screen (`legal.onlineFeatures`); mods and
  the harness load anyway and the suites load the level through the mailbox, so it needs no click. Level loaded and
  player ready 28 s after the load command. beamng.log is buffered: killing the game loses its tail.
- **Game sandbox (fixed in the harness).** `io.open` on the real path works only through the virtual path fallback,
  and `os.rename` is refused (`engine::lua_rename_sandboxed`) **but returns success**, so temp-file-plus-rename never
  produced `hello.json`. The harness now writes each file once (`writeAtomic`, `openAny`); the host retries a read that
  is not whole JSON. Same cause, not fixed (mod code): `settings/hwTraffic/logs/` stays empty in the normal user folder
  too, so the mod's own log.jsonl / events.jsonl are never written.
- **3b smoke** (`run.py --suite smoke --asked --keep-game`, run `20261202_131254_smoke`): mailbox round trip 0.1-0.3 s.
  The freeway pick needed a fix (a one-way link runs `inNode` -> `outNode`; the link under node `a` never has
  `inNode == a`): it now lands on a 120 km/h, 4-lane segment of West Coast USA. `buildHere`, the shoulder teleport
  (about 11 m to the side) and `freeze` work; ready after 0 s, ready 176 of 180 s. But `buildHere` built only
  **0.5 km** (asked 8 km ahead, 3 km behind): to look into. Whole suite about 4 min from launch.
- **3c report.** Verdict INVALID (fps 30, see 3e). Provisional values (gate M2 not passed): lod1_bounce 1.84/car-km,
  lod1_off_road 0, swap_drop_in 28.6 % (n 14), swap_spin 14.3 %, swap_mismatch 0, weave 0.28/car-km,
  parked_cars_moving 13, ours_ms_p95 1.08 ms. Some events are checker artefacts of pool cars being placed (vz -18240,
  speed 102200, above_m 697): the checkers need to skip a car's first samples after a teleport. tele.jsonl 21 MB:
  p 122100, r 10786, pk 1745, pl 1512, f 1512, hb 176, e 85, m 2. No log.jsonl / events.jsonl (see above).
- **3d reload** (`run.py --suite reload --asked`, run `20261202_132141_reload`): PASS. reload 1: puppet objects
  50 -> 0, vehicles 19 -> 1 (the player); reload 2: 37 -> 0, 19 -> 1. Nothing leaks. The game closed itself after.
- **3e fps.** The game caps an unfocused window at 30 fps (`fpsLimitBackgroundEnabled` true, `fpsLimitBackground` 30).
  Minimised is also 30. With the cap off: unfocused about 100 fps, minimised 260-300 (it stops drawing: not a
  representative load, so leave the window unfocused, not minimised). `SetForegroundWindow` is refused while Aidan
  uses the PC, so focus cannot be forced. `COMMON_SETUP` now turns the cap off (written to the TEST folder's
  settings.json only); the reload run measured fps p50 102, p5 86.
- **3f BeamNG.Earth from a script** (read from the 1.10.1-beta launcher source, `launcher.py`, `gameinstall.py`;
  not run). The app's options: `--no-beammp`, `--no-update-check`, `--user-dir` (the version folder, e.g.
  `C:\BeamNGTest\current`; the game gets its parent as `-userpath`), `--launch steam|direct|auto`, `--gfx`.
  - The default for a Steam copy is a start **through Steam** (`steam://rungameid`), which passes **no -userpath**: the
    game would open Aidan's own folder while the mod went into the test folder. A test run needs `--launch direct`
    (`Bin64\BeamNG.drive.x64.exe -nosteam -userpath <parent>`).
  - `--launch` (and `--cache-dir`, `--game-dir`) are **kept** in the app's `app.json` under
    `%LOCALAPPDATA%\beamng-earth`, so passing `--launch direct` would change Aidan's own starts too. The runner
    therefore starts the app with `LOCALAPPDATA` pointed into the test folder (`earth_env`), which keeps app.json, its
    logs, and the game's own `BeamNG.drive.ini` write there.
  - Proposed (untested) local.json:
    `"earth_cmd": ["C:\\Users\\Station\\Documents\\Claude\\BeamNG.Earth-app-official\\BeamNG.Earth-1.10.1-beta.exe",
    "--no-beammp", "--no-update-check", "--launch", "direct", "--user-dir", "{user_root}\\current"]`,
    `"earth_env": {"LOCALAPPDATA": "{user_root}\\appdata"}`.
  - Map download cache: shared with Aidan's own `~\.cache\beamng-earth` (his choice, 2026-12-02). The app finds it
    from the home folder, not LOCALAPPDATA, so no `--cache-dir` is needed.
- The runner kills the launched process tree (`taskkill /T`) on close, so the Earth app's world server goes too.
- **First Earth run** (`run.py --suite i405-quick --asked`, run `20261202_142329_i405quick`, local.json `earth_cmd` /
  `earth_env` as above): works unattended. Harness up 10 s after launch, player in the Earth level 24 s after the load
  command, `beamngEarth_api.teleport(47.6075, -122.1880)` lands beside I-405, the mod loads the I-405 pack by itself
  (no all-US data in the test folder; `loadUS` says so), `teleport s=here shoulder` puts the player on the corridor,
  ready 179 of 180 s, fps p50 123. Verdict PASS, but the numbers show a real problem: **puppets drawn at z = 0**
  (`tz` 0, no ground ray: under the terrain, the player road is at z 47) and **swap_drop_in 100 % of 47 swaps**
  (min vz about -11.8 m/s: real cars fall in). The I-405 pack has no road heights and the drawn height does not pick
  up the terrain here. bounce 2.34/car-km, spin 2.1 %, weave 0, ours_ms_p95 1.89 ms.
- **Cause and fix of the z = 0 puppets** (found with `i405-setup --keep-game` and Lua sent through the mailbox):
  the player is set down while BeamNG.Earth streams the ground in, and until then every ray hits a flat placeholder
  at z 0. The road height profile (ground.lua) was built on it, and measured samples were never measured again, so
  after the player was put on the road at 47 m the profile stayed at 0 a few metres on. Fix (f165ef1): a seed more
  than 4 m off the profile starts it over, and measured samples are re-measured every 5 s. Offline tests
  `test_ground.profile_measured_before_terrain_loaded_is_replaced` (48 m off before the fix) and
  `measured_samples_are_measured_again`.
- **lod1_off_road could not see it:** it needs a ray hit under the car, and a car 47 m under the road has none. New
  metric `lod1_no_ground`, the share of near puppet samples with nothing under them: 97.6 % on the first Earth run,
  0 % after the fix, about 3.2 % on West Coast USA smoke runs (0.7.1 and 0.7.2 the same, so not part of the gate).
- **I-405 after the fix** (run `20261202_144200_i405quick`): near puppets |z - ray| median 0.01 m, p95 0.04 m (before:
  9.2 m on the 2 % that had a hit at all), lod1_no_ground 0 %, swap_drop_in 0 % (only 4 swaps), lod1_bounce
  0.21/car-km (was 2.34), fps p50 119. Second run `20261202_145323_i405quick`: PASS, no_ground 0 %, drop-in 0 % (3
  swaps), bounce 0.33/car-km. Few swaps here: the player is parked at the start of the NB carriageway.
- **West Coast USA unchanged by the fix:** smoke before (`--mod-from 0c97d97`, run `20261202_145851_smoke`) vs after
  (`20261202_150314_smoke`): bounce 4.79 / 4.70, off_road 1.22 / 1.33, no_ground 2.7 / 3.4 %, drop-in 2.0 / 1.6 %.
  An earlier run with the fix (`20261202_144859_smoke`) read off_road 1.75 and failed against 1.08: run-to-run
  noise, the reason off_road is only provisional. parked_cars_moving swings 12-17 between runs (not trusted).
- **Busy I-405 spot (`i405-busy`, 2026-12-02)**: southbound s 21800 m (47.6499, -122.1872, by NE 40th St), 4 lanes,
  1.6 km from the nearest ramps, HPMS AADT 106k, game clock 17:00 set before the corridor loads (the model takes its
  clock once, at corridor start; log: `model clock 17:00`), weekday. 240 s of recording.
  - First try never got ready: the readiness rays started at the player's height, and 30 m west of the shoulder the
    ground is a bank 5.4 m above the road (ray found nothing). Readiness rays now start 30 m above the player
    (`harness.GROUND_RAY_UP`); Lua test in `test_harness.lua`.
  - Run 2 first read swap_spin 5.9 % and drop-in 2.9 %: every event was the swap frame itself (the engine still
    reports the parked pool spot: z 619, yaw 0, vz -8651 m/s; next frame a yaw rate of 3900-6900 deg/s; the car
    drives on at the same heading). The swap checkers now drop such samples (`checkers._physical`: |vz| <= 80 m/s,
    |yaw rate| <= 720 deg/s); test `test_teleport_frame_is_not_a_spin_or_a_drop_in`. The West Coast USA gate is
    unchanged by it (drop-in 75.4 / 78.4 vs 3.0 / 2.3 %).
  - Result, height fix confirmed with enough swaps:

    | run | swaps | swap_drop_in | swap_spin | swap_mismatch | lod1_bounce | lod1_off_road | lod1_no_ground | fps p50 |
    | --- | --- | --- | --- | --- | --- | --- | --- | --- |
    | `20261202_153050_i405busy` | 164 | 3.7 % (6, all 0.14-0.16 m, vz -1.2 to -1.6) | 0 % | 0 % | 0 | 0 | 0 % | 72 |
    | `20261202_153717_i405busy` | 170 | 0 % | 0 % | 0 % | 0 | 0 | 0 % | 77 |

    Seen, not fixed: two real cars (vids 21295, 21604) are swapped in and out every 1-10 s for the whole run, and some
    pairs flip within 0.1 s (cars 58 / 106 at 184-185 s): swap thrash near a slow queue, worth a look in tiers.lua.
- **Spin and mismatch checkers (2026-12-02), contrarian pass first.** A fresh reviewer read the checkers and the
  five West Coast USA smoke runs. Findings: swap_spin's rule (heading change > 15 deg since the first sample) flagged
  cars swapped in behind the parked player that steer 15-25 deg to pass it (body and velocity together: 40 of 46 flags
  in `_141455_`); a pool-spot sample 2 km off with calm vz / yaw rate passed `_physical` (2 false spins, 1 false 697 m
  drop-in); tele.lua kept the yaw of the previous binding; same-build runs spread 10-54 %, more than between builds.
  swap_mismatch read `car.body` (the model car's spawn body), and every flagged swap was a pair the mod treats as near
  on purpose (match.lua NEAR: suv -> van_mini, suv_cross -> sedan_wagon).
  Changes: spin = body against velocity heading > 30 deg for 2 samples at 3 m/s or more (a slide), or the direction of
  travel turning > 45 deg in 3 s (off the road); samples within 0.2 s of the swap or > 20 m from the next sample are
  dropped (spin and drop-in); the mod's own `swapYaw` guard count is in the metric's note; tele.lua resets the yaw rate
  when a pool car binds to another model car; mismatch compares the swap event's `from` / `to` looks, near pairs allowed.
  Re-checked: spin 0 / 2.7 / 0 / 1.2 / 0 % on the smoke runs (the 2 flags are the two cars that really left the road,
  96 and 66 deg), mismatch 0 everywhere, drop-in gate unchanged (75.4 / 78.4 vs 3.0 / 1.2 %).
  swap-stress (player drives itself, 360 s; old builds with the corridorLoad.lua overlay):

  | run | build | swaps | drop-in | spin | mismatch | bounce | off_road | no_ground | fps p50 |
  | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
  | `20261202_155109_swapstress` | head d6a7b47 | 129 | 0 % | 0 % | 0 % | 6.51 | 1.01 | 1.63 % | 66 |
  | `20261202_155902_swapstress` | 0.7.1 1088b28 | 131 | 78.6 % | 0 % | 0 % | 2.56 | 1.21 | 0.04 % | 74 |
  | `20261202_160623_swapstress` | 0.7.2 84a8bf8 | 51 | 0 % | 0 % | 0 % | 6.66 | 2.72 | 1.38 % | 81 |
  | `20261202_163359_swapstress` | head 2598283 | 9 | 0 % | 0 % | 0 % | 4.83 | 1.15 | 2.69 % | 71 |

  Swap counts swing 9-131 between swap-stress runs of the same suite (the AI-driven player meets very different
  traffic): too few swaps in a run make its swap metrics meaningless; look at n before reading them.
  Smoke after all of today's changes (`20261202_164122_smoke`): PASS, drop-in 2.7 % (n 37), spin 0, mismatch 0,
  bounce 5.70, off_road 1.68, no_ground 3.59 %, fps p50 88.

  Bounce and off_road do not separate 0.7.1 from later builds on the driving suite either (provisional stays).
  So the 27 % spin rate was checker noise; real post-swap spins are rare (0-3 %). Not done: 3-4 trials per build.
- **lod1_no_ground on West Coast USA (about 3 %): a real placement bug, fixed.** Every miss was on carriageway B at
  s 7360-7500. Probed in game (`20261202_165224_setup`): B runs on a viaduct 6.4 m above the player's carriageway A.
  `stepGround` seeded every carriageway with the player's road height, so B's seed ray started under B's deck and took
  the ground below (about 108 m); the profile stayed ~7 m low and, past the last ray hit, ran downhill at the 8 % cap
  to 91 m where the road is 105 m: puppets under the terrain. Rays from 20 m and 100 m up hit the road at line height
  (no tunnel, bridge or hole). Fix: `ground.seedZ` shifts the seed by the difference of the two carriageways' line
  heights (capped at 30 m; packs without heights give 0, so I-405 is unchanged); test
  `test_ground.other_carriageway_on_a_viaduct_is_seeded_at_its_own_height`. Smoke after (`20261202_170709_smoke`):
  no_ground 0 % (was 2.7-3.6 % on every smoke), off_road 0 (was 1.68), bounce 1.67 (was 5.70), drop-in 1.7 % (n 59),
  spin 0; FAIL only on parked_cars_moving 17 vs 14 (its known 12-17 swing).
- **swap-stress `20261202_165931_swapstress`** (with the fix): 21 swaps (too few to read), no_ground 0 %, off_road 0.
- **`i405-reload`** (new suite: Earth, reload twice, the mod loads the pack again by itself), run
  `20261202_171136_i405reload`: **fails**. After the first reload the pack loads again, but the model throws
  `corridor.lua:200` ('n' nil, laneOffset) once and `micro.lua:128` ('vf' nil) 20 times, `hwTrafficVE.lua:122/99`
  errors, cars slew off the road after swaps; readiness stays onCorridor false / groundHit false. Open.
- **`probes`**: the `probe_done` wait passed on a stale heartbeat (results read while "running", next probe refused);
  `run.py` now only accepts a heartbeat whose seq is at or past the last command. `20261202_172409_probes`: all 7
  probes (P2, P1, P3, P4, P7, P9, P10) completed; P4 "NO: the AI drove into the puppet" (closest gap 93 m).
- **Contrarian pass** before every test from 3:40 PM on (owner's rule): notes per item above.

## Only what changed (2026-12-04)

Owner: "when changes are made, only run tests related to said change. When we do a full version release we can
re-run all tests before launch."

- `python tools/check.py`: luacheck, then the Python and Lua tests whose inputs changed, then the in-game suites the
  change needs (listed, with `--why` reasons). `--release`: everything.
- Offline (`run_tests.py --changed`, `run_pytests.py --changed`, tools/testsel.py): each test file that passes in full
  records every repo file it read (Lua: require candidates, dofile, loadfile, io.open, io.lines; Python: open audit
  events, imports, folder listings) with content hashes in `.testcache/`. It runs again when one of them changes, is
  removed or appears, when it failed or had skipped tests last time, when it starts a process (always), or when the
  runner or runtime changes (everything). Files saved during a run are not recorded (it runs again).
- In game (`run.py --changed [SINCE] --asked`, tools/harness/pick.py): every suite loads the whole mod, so this is a
  hand-made map, files -> areas -> suites, built to pick too much: an unmapped file picks every suite; any mod change
  picks `smoke`; any change in an area that moves, swaps or draws cars picks the never-touch checks (`contact-i405`,
  `phase`); a suite whose built steps differ from the base (suites.py, probe files) runs; config.lua changes count
  the areas of the modules that read each changed tunable (at the base and now). `run.py --release` runs every
  suite but the look-round `setup` ones.
- CI: pull requests run the changed offline tests (records from the Actions cache) and list the in-game suites in
  the job summary; main, `release/**`, `v*` tags and a manual run run everything.
- Contrarian pass (2026-12-04) folded in: hashes could be taken after an edit made mid-run (now: not recorded);
  capture.lua and scenarios.lua run every frame (no longer "ui"); Python tests rebuild golden files the Lua tests
  read (Python runs first); no mod file reached the perf suites (main, micro, tiers, real, puppets, nearmodels,
  impostors now do); git-ignored US data is invisible to the diff (tools/build_*.py, tools/usdata/ map to data);
  skipped Python tests (missing package) are not recorded; several tunables on one config line all count.
  Known limits: environment variables, the clock and randomness inside a test, and packages outside the repo beyond
  their versions are not tracked. Release runs cover them.

## The loop

```
edit code -> python tools/run_tests.py -> python tools/harness/run.py --suite smoke --asked
          -> read runs/<run>/report.md (verdict, diff against the last passing run, worst cars with times)
          -> look into tele.jsonl around those times -> fix -> again
```

`python tools/harness/run.py --check runs/<run>` re-checks a finished run (after a checker change, or in the cloud).
Suites: `smoke` (about 5 min), `swap-stress` (about 8 min), `i405-busy` (BeamNG.Earth, about 7 min), `reload`, `swap-stress` (player drives itself), `probes`, `materials` (one
screenshot), `i405-nightly` (BeamNG.Earth, about 45 min, nightly), `lod0`, `lod1` (0.9: LOD 1 made from LOD 0 and the
fades; about 9 min; criteria in tools/harness/lod1_check.lua).

### Dead time (2026-12-03, on top of the batch launch and ready polls)

- Every `wait` step takes only a heartbeat written after the last command (heartbeat `seq`), so a wait right after
  a state change cannot pass on the state from before it. That made the fixed 5 s after `US_LOAD` unnecessary.
- Waits check 4x a second, polls (`earth_here`, warm-up) every 1 s and the LOD 1 build polls every 2 s (were 1 s, 3 s
  and 5 s); the game reads its inbox every 0.1 s (was 0.25 s).
- Quick mode also halves the phase lengths that suites set themselves (not under 45 s): `lod1` perf phases 90 -> 45 s,
  `perf-parts` 60 -> 45, `perf-probe` 90 -> 45, `perf-i405-drive` 60 -> 45, `perf-pool` 180 -> 90. `--full` keeps them.
- A batch mixing West Coast USA and BeamNG.Earth suites runs the suites of each game together (one launch per game);
  `--keep-order` runs them as given.

## Performance runs (2026-12-03, 0.8.1-test report)

`mod_dev/.../perf.lua` writes every frame to `runs/<run>/perf.jsonl` (frame ms, our Lua ms per module, GE Lua heap
for the allocation rate, per-module allocation, drawn counts, active pool cars). Suites switch one thing per phase
(`perf-parked`, `perf-drive`, `perf-parts`, `perf-pool`, `perf-probe`; `perf-i405`, `perf-i405-drive` on Earth);
`python tools/harness/perf_report.py runs/<run>` prints the table. Switch hitches land in an ignored `settle` phase.

- The test folder must use Aidan's graphics (his settings.json `Graphic*` keys, 1920x1009 window): the first runs
  were at Normal / 1296x759 and understated the GPU side. Copied 2026-12-03; backup `settings.json.bak-normal-gfx`.
- West Coast USA, parked, Ultra: mod on 11.2 ms, off 6.5 ms. Soft-body physics ~0.2 ms per active car (12 -> 5
  active: 10.4 -> 8.9 ms); LOD 0 on/off, LOD 1 + LOD 2 off, debug window: ~1 ms together; pool 24 / 12 / 17 / 24:
  11.4 / 11.2 / 11.4 / 11.5 ms (parked pool cars cost nothing). No frame over 33 ms in any run.
- Found: a swap whose spot is blocked retried every frame (85 a second for minutes), re-teleporting its stand-in and
  logging a warning each time; LOD 2 drawing made 5 MB/s of GE Lua garbage (a vec3 / Point2F / ColorF per box).
  Both fixed on perf/0.8.2. Open: with the player parked, 5 soft-body cars stay bound for minutes (noPromotions did
  not release them); on the I-405 US-data spot no car came close enough for LOD 0 or a swap.
