# Install hwTraffic 0.3 on this Windows PC (instructions for a coding agent)

You are installing a BeamNG.drive mod for the user. Work step by step, show the user each command's result, and
stop and ask if anything below does not match what you find. Do not delete anything except where a step says so.
Do not touch other mods.

## What you have

- `hwTraffic-0.3.zip` (from the user's downloads or this project's files). It contains:
  - `hwTraffic-mod.zip`: the mod itself (folders `lua/`, `scripts/`, `art/`, `hwTraffic/`)
  - `make_gifs.py`: turns in-game captures into GIFs
  - `README.txt`
- Optional: `build_corridor.py`, which builds the I-405 corridor pack if the user does not have one yet.
- The user's clone of the mod repo may be at `C:\Users\Station\Documents\Claude\Earth Traffic\` (it has `tools\` and
  `mod\` folders). Use it if it exists; it is not required.

## 1. Find the BeamNG user folder

Usually `%LOCALAPPDATA%\BeamNG\BeamNG.drive\current\`. Check it:

```powershell
$U = Join-Path $env:LOCALAPPDATA 'BeamNG\BeamNG.drive\current'
Test-Path $U; Get-ChildItem $U | Select-Object Name
```

It should contain `mods` and `settings`. If it does not exist, look for other version folders under
`%LOCALAPPDATA%\BeamNG\BeamNG.drive\` and ask the user which one the game uses (the launcher shows it under
"Manage user folder"). Make sure BeamNG.drive is **not running** while you install.

## 2. Back up the current install, if there is one

```powershell
$M = Join-Path $U 'mods\unpacked\hwTraffic'
if (Test-Path $M) { Compress-Archive -Path "$M\*" -DestinationPath (Join-Path $U ("mods\hwTraffic-backup-" + (Get-Date -Format yyyyMMdd_HHmmss) + ".zip.bak")) }
```

The backup ends in `.zip.bak` so the game does not load it as a mod.

## 3. Unpack the mod

```powershell
$T = Join-Path $env:TEMP 'hwTraffic-0.3'
Expand-Archive -Force -Path '<path to>\hwTraffic-0.3.zip' -DestinationPath $T
New-Item -ItemType Directory -Force -Path $M | Out-Null
Expand-Archive -Force -Path (Join-Path $T 'hwTraffic-mod.zip') -DestinationPath $M
```

Check: `Test-Path "$M\lua\ge\extensions\hwTraffic\capture.lua"` must be True, and
`Select-String -Path "$M\lua\ge\extensions\hwTraffic\config.lua" -Pattern "VERSION"` must show `0.3.0-v1test`.

Overwriting keeps the user's corridor pack. Also make sure there is **no** `hwTraffic.zip` directly in
`$U\mods\` (an older zipped install); if there is one, rename it to `hwTraffic.zip.old` so the game does not load two
copies.

## 4. The I-405 corridor pack

The mod needs `i405.json` in one of these places:

- `$M\hwTraffic\corridors\i405.json`
- `$U\settings\hwTraffic\corridors\i405.json`

If neither exists, build it (needs Python 3.8+ and internet):

```powershell
python '<repo>\tools\build_corridor.py' --out "$U\settings\hwTraffic\corridors\i405.json"
```

(or the standalone `build_corridor.py` from this project's files the same way). It may print retries while
OpenStreetMap servers are busy; that is normal. If it stops with "could not download", wait a few minutes and run it
again. Report any "chain stopped early" warning to the user.

## 5. GIF tool

```powershell
python -m pip install pillow
Copy-Item (Join-Path $T 'make_gifs.py') '<repo>\tools\make_gifs.py'   # if the repo exists; else leave it in $T
```

After the user has recorded in the game (console `hwTraffic_main.captureStart()`; the Capture tab left the debug
window in 0.9.3), run
`python make_gifs.py`. It finds the newest capture in the user folder and writes the GIFs next to the frames in
`$U\settings\hwTraffic\captures\<date_time>\`.

## 6. Tell the user

- Start BeamNG.drive, enable the mod in the Mods screen if it is not enabled, load BeamNG.Earth near I-405.
- The debug window title should read `hwTraffic 0.3.0-v1test`. If the window is closed: press `~`, choose GE Lua and
  run `hwTraffic_main.toggleUI()`.
- The test steps are on the test procedure page the user already has.

## Report back (install)

Give the user: the user folder you used, whether a backup was made (and its name), the version check result,
where the corridor pack is, and whether Pillow installed.


---

# Fixing and debugging the mod (for a coding agent)

Read this before changing any code. The user tests in the game and reports what looks wrong; your job is to find
the cause from the logs and the code, fix it in the repo, prove the fix with a test, and hand the user a build.

## Ground rules

- **Work in the repo, not in the game folder.** Repo: the user's clone of `DeRamp/beamng-earth-traffic`, branch
  `v1-test-build` (PR #2). Create your own branch from it (`git switch -c fix/<short-name> origin/v1-test-build`).
  Then copy `mod\*` into `$M` (step 3's folder) to try it in the game.
- **Never merge, never push to `main`, never tag or release, never upload to the BeamNG repository.** Push your
  branch and open a PR into `v1-test-build`; the user reviews and merges every PR.
- **Do not edit `CLAUDE.md`, `AGENTS.md` or the feedback pipeline files** (`.github/`, `FEEDBACK.md`,
  `hwTraffic/feedback.lua`). If those files exist, read them first: they hold the repo's rules.
- Change one thing at a time; keep every tunable in `config.lua` (the debug window edits them live).
- Every engine call goes through `pcall` (see `world.lua`), so an engine API difference never stops the game.

## Before and after every change

```powershell
pip install lupa pillow
python tools/check.py                 # only the tests the change needs (see docs/HARNESS.md, "Only what changed")
python tools/run_tests.py             # Lua tests on a fake engine (all must pass)
python tools/run_tests.py micro       # only files whose name contains "micro"
python -m unittest discover tests/py  # Python tools
luacheck mod/lua tests/lua            # CI runs this; 0 warnings required (install: luarocks install luacheck)
```

The tests run the real mod code on a fake engine (`tests/lua/engine_stub.lua`). They prove the logic, not the
engine calls. A fix for an in-game bug should add a test that fails without the fix (copy the style of
`tests/lua/test_micro.lua` or `test_engine_smoke.lua`).

## Code map (`mod/lua/ge/extensions/hwTraffic/`)

| File | What it does | Look here for |
|---|---|---|
| `main.lua` | the GE extension `hwTraffic_main`: frame loop, player locating, wiring | order of work per frame, console helpers |
| `config.lua` | every tunable (`config.v`), switch (`config.t`), preset | changing a number, version string |
| `tiers.lua` | which model cars are real / puppet; reach time; the safety bubble | player hits puppets, too many or too few swaps |
| `real.lua` | the game's traffic cars: takeover, park, standby, swap (teleport + velocity), AI routes and speed caps, watchdog | real cars crash, spin out, weave, game AI cars coming back |
| `micro.lua` | IDM car-following and MOBIL lane changes in a window round the player | puppets weave, gaps, merges, queues |
| `macro.lua`, `model.lua` | the CTM traffic flow along the whole corridor, the model clock | traffic volumes, jams, time of day |
| `puppets.lua` | puppet meshes (TSStatic), lights | puppets look wrong, face backwards, flicker |
| `ground.lua` | road height profile along the road | puppets in the sky or under the road |
| `impostors.lua` | far traffic drawn with the debug drawer | far traffic, frame cost |
| `corridor.lua`, `corridorLoad.lua`, `geo.lua` | the road geometry, pack loading, rebase, lane offsets | cars off the road sideways, wrong lanes, after a BeamNG.Earth rebase |
| `stream.lua` | moves a US-data corridor on in 1 km chunks with the traffic carried over, warms the new chunk | traffic jumps, vanishes or appears every kilometre, hitches while driving |
| `capture.lua` | the top-down GIF capture | Capture tab problems |
| `world.lua` | every engine call that is not tier-specific (camera, ground ray, files, drawing) | an "Engine API checks" entry is red |
| `debugui.lua`, `overlays.lua` | the debug window and in-world overlays | showing a new number while debugging |
| `probes.lua`, `scenarios.lua`, `recorder.lua`, `diag.lua` | engine probes P1 to P9, test situations, 10-minute recorder, logging and timing | |
| `mod/lua/vehicle/extensions/hwTrafficVE.lua` | runs inside each real car: swap priming (brake, gear, wheel spin) | spin-outs right after a swap |

Other: `tools/build_corridor.py` (corridor pack from OpenStreetMap), `tools/make_gifs.py`, `tools/make_zip.py`
(builds `dist/hwTraffic.zip`), `docs/INSTALL.md`, `docs/TESTING.md`, `docs/CHANGES.md`.

## Where to find out what happened

In the user folder (`$U`):

- `settings\hwTraffic\logs\log.jsonl`: every log line (level E/W/I/T, module, message). Start with the E and W lines.
- `settings\hwTraffic\logs\events.jsonl`: one JSON line per swap, tier change, route, scenario, rebase, spike.
- `settings\hwTraffic\probes\P*.json`: probe verdicts (P1 swap spin-out, P2 rotation order, P4 does the AI see
  puppets, P6 driveUsingPath, P8 rebase, P9 mesh facing).
- `settings\hwTraffic\recordings\*.json`: the last 10 minutes of the model when the user pressed Save recording.
- The game's own log: `$U\beamng.log`. Search it for `hwTraffic` and Lua errors.

Ask the user for these plus what they saw and roughly when. In the debug window:
**Overview** (module errors, frame time, Engine API checks), **Tiers** (safety bubble, blocked swaps, re-parked
cars, rejected route nodes, road profile), **Swaps** (settle time, heading error, SPUN), **Macro**, **Micro**,
and the overlays (`tiers` colours: green real, blue puppet, grey model only).

## Known weak spots (start here)

- Engine calls never run in the game before: the swap fast path and rotation order (`real.teleVel`), the prime
  calls in `hwTrafficVE.lua`, `ai.driveUsingPath` with `wpTargetList`, TSStatic instance colour, ImGui signatures,
  and the capture's `createScreenshot`, free camera and `setHidden`. Check the probe results and Engine API checks
  first.
- `real.lua` takeover: whether `gameplay_traffic.removeTraffic` and removing the car from the vehicle pool really
  keep parked cars parked (the watchdog's "re-parked" counter shows how often the game interferes).
- Lane positions come from OSM lane counts; wrong lanes or cars beside the road usually mean the pack's lanes or
  line are off (`corridor.lua`, `build_corridor.py`), not the traffic logic.

## Trying a fix in the game

Prefer the automated harness (docs/HARNESS.md): `python tools/harness/run.py --suite smoke --asked` installs the
code into a separate test user folder, runs the game with nobody at the PC and writes a report from raw telemetry.
Only run it when the user asked, or nightly 03:00-07:00 Pacific. By hand:

1. Copy `mod\*` into `$M` (overwrite).
2. In the game press `Ctrl+L` to reload all Lua, or reload the level.
3. Reproduce with the debug window (Scenarios tab helps), then send the user the logs you need.

## Handing it back

- Bump `M.VERSION` in `config.lua`, add a short entry at the top of `docs/CHANGES.md` (what was wrong, what changed,
  what to retest), run all checks above.
- `python tools/make_zip.py` writes `dist/hwTraffic.zip` for the user.
- Commit, push your branch, open a PR into `v1-test-build`, and tell the user the PR link and what to retest.
