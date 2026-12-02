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

## The loop

```
edit code -> python tools/run_tests.py -> python tools/harness/run.py --suite smoke --asked
          -> read runs/<run>/report.md (verdict, diff against the last passing run, worst cars with times)
          -> look into tele.jsonl around those times -> fix -> again
```

`python tools/harness/run.py --check runs/<run>` re-checks a finished run (after a checker change, or in the cloud).
Suites: `smoke` (about 5 min), `reload`, `swap-stress` (player drives itself), `probes`, `materials` (one
screenshot), `i405-nightly` (BeamNG.Earth, about 45 min, nightly).
