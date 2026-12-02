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

`lod1_bounce`, `lod1_off_road`, `swap_drop_in`, `swap_spin`, `swap_mismatch`, `weave`, `parked_cars_moving`,
`ours_ms_p95`, plus run validity (fps under 50 = window unfocused, auto mode on, too little ready time). They only
count samples while the heartbeat says ready and outside a rebase (+-3 s, 10 s settle). Thresholds are at the top of
`checkers.py`. **Gate (M2):** a checker is trusted only once it fires on 0.7.1-test (bounce, drop-in) and not on
0.7.2-test; until then treat its numbers as provisional.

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

## The loop

```
edit code -> python tools/run_tests.py -> python tools/harness/run.py --suite smoke --asked
          -> read runs/<run>/report.md (verdict, diff against the last passing run, worst cars with times)
          -> look into tele.jsonl around those times -> fix -> again
```

`python tools/harness/run.py --check runs/<run>` re-checks a finished run (after a checker change, or in the cloud).
Suites: `smoke` (about 5 min), `reload`, `swap-stress` (player drives itself), `probes`, `materials` (one
screenshot), `i405-nightly` (BeamNG.Earth, about 45 min, nightly).
