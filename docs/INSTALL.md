# Installing the v1 test build

This is a **test build**: it runs the whole traffic system on one corridor so each part can be checked with the
in-game debug tools. Expect rough edges; the debug window shows what every part is doing.

## What you need

- BeamNG.drive (written against the 0.40 game Lua; other versions may differ, the debug window's *Engine API checks*
  shows anything missing).
- BeamNG.Earth (1.8 or newer) for the I-405 corridor. Without it you can still test on any stock map with
  **Build corridor here** (see below).
- Python 3.8 or newer, only to build the I-405 corridor pack and to run the offline tests.

Your **user folder** is shown in the BeamNG launcher (Manage user folder). It is usually
`%LOCALAPPDATA%\BeamNG\BeamNG.drive\current\` on Windows. Paths below are relative to it.

## 1. Install the mod (unpacked, easiest while testing)

1. Download the branch as a zip from GitHub (Code > Download ZIP) or `git clone` it.
2. Copy the **contents** of the repo's `mod/` folder into `mods/unpacked/hwTraffic/` in your user folder, so that
   you end up with `mods/unpacked/hwTraffic/lua/ge/extensions/hwTraffic/main.lua`,
   `mods/unpacked/hwTraffic/scripts/hwTraffic/modScript.lua` and so on.
3. Make sure the mod is enabled in the game's Mods screen.

Alternative: `python tools/make_zip.py` writes `dist/hwTraffic.zip`; put it in `mods/`. With the zip, put the
corridor pack in `settings/hwTraffic/corridors/` instead (step 2).

## 2. Build the I-405 corridor pack (once)

From the repo folder:

```
python tools/build_corridor.py
```

It downloads the I-405 geometry from OpenStreetMap (Overpass), tries FHWA HPMS for traffic volumes and writes
`mod/hwTraffic/corridors/i405.json`. Copy that file to `mods/unpacked/hwTraffic/hwTraffic/corridors/` (or to
`settings/hwTraffic/corridors/` in your user folder). Useful options:

- `--elev` adds USGS elevations (a few minutes; without it the mod calibrates the height against the ground).
- `--aadt 90000` sets the northbound daily volume yourself if HPMS fails (the script says which data tier it used).
- `--counts counts.csv` uses your own hourly counts (columns `daytype,hour,veh_per_h`), e.g. from WSDOT loops.
- `--osm-file dist/osm_cache.json` rebuilds from the saved download without the network.

The script prints the length, ramps found and the data tier per direction. A "chain stopped early" warning means an
OSM gap or an express-lane split cut the corridor short; send me the output.

## 2b. Any US motorway (optional)

`python tools/build_us.py --state WA` builds the data for every motorway in a state (OpenStreetMap roads, FHWA HPMS
volumes, TMAS profiles, detector feeds), and the mod then loads the road under you wherever you drive. The debug
window's **Data** tab shows the source and quality grade of the road you are on. See [US_DATA.md](US_DATA.md).

## 2c. The Traffic tab in the ESC menu, and turning the mod off

Press **ESC**: the pause menu has a **Traffic** tab (0.6, BeamNG 0.40.6 or newer). Its three pages are
**Traffic** (the on/off switch, status, and the pool of real cars by kind with a *Respawn pool* button),
**Performance** (detail preset, automatic trimming to a frame-rate target, number of real cars, pool size, how far
moving distant cars are drawn) and **Debug** (debug mode with the debug window, the traffic map and world overlays,
car matching switches and swap statistics; with debug mode off none of the debug tools run at all). Every change is saved at once.

Turning the mod on spawns the mod's own pool of real cars (17 by default, 11 to 40 on the Performance page: every kind the mod draws, a semi with its
trailer included) once you are on a highway; turning it off deletes them and gives the game's own traffic back.

You can also add the **Traffic: On/Off** app from the UI apps menu. Clicking it turns the mod off completely (the game's own
traffic comes back as normal, nothing of the mod runs) and on again; the choice is remembered across restarts. The
same switch is the *Turn the traffic mod off* button on the debug window's Overview tab, or the console
`hwTraffic_main.setEnabled(false)` / `hwTraffic_main.setEnabled(true)`. To remove the mod entirely, disable or
delete it in the game's Mods screen.

## 3. First start

1. Start the game and load the **BeamNG.Earth** level, teleport to I-405 in Bellevue (near I-90).
2. Optional since 0.6: the mod spawns its own pool of real cars. If you also spawn the game's own traffic, the mod
   takes those cars over too and adds them to its pool.
3. The **hwTraffic** debug window opens by itself. The status line says when the corridor pack is loaded.
4. Drive onto I-405 northbound. Once you are on the corridor the mod takes over the traffic and the model fills
   the road around you.

The window can be closed and reopened with the console (`~`, GE Lua): `hwTraffic_main.toggleUI()`. You can bind a
key to **hwTraffic: show / hide the debug window** in Options > Controls, and one to **hwTraffic: show / hide the
traffic map** (`hwTraffic_main.toggleMap()`: a top-down map of everything simulated round you).

## Testing on a stock map (no BeamNG.Earth)

(On BeamNG.Earth itself use the pack: its road graph only reaches about 1 km round the player, so a corridor built
there would be short.)

Load West Coast USA (or any map with a highway), spawn traffic, drive onto the highway and press
**Build corridor here (road graph)** in the Overview tab. The mod traces the road 8 km ahead and 3 km back (and
the other direction), with default demand. Everything except the I-405 data and the rebase probe works the same.

## Turning it off

**Release traffic to the game** gives every car back to the game's traffic; **Unload corridor** stops the model.
Disabling the mod in the Mods screen does both.
