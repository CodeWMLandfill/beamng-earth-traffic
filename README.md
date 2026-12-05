# Realistic Highway Traffic for BeamNG.Earth

Highway traffic that behaves like the real road at that hour: rush-hour jams at the merges where they really
happen, stop-and-go waves, quiet roads at 3 AM, and traffic all the way to the horizon. It runs on real traffic
counts wherever they exist, and on a built-in estimate everywhere else.

![Stop-and-go waves behind an on-ramp merge](docs/media/stop-and-go.gif)

**Test build 0.9 · BeamNG.drive 0.40.6 · [BeamNG.Earth](https://github.com/TecnaGamer/BeamNG.Earth/releases) 1.10+**
[Download](https://github.com/DeRamp/beamng-earth-traffic/releases) · [Install](#install) ·
[Privacy](docs/PRIVACY.md) · [Report a bug](https://github.com/DeRamp/beamng-earth-traffic/issues/new?template=bug.yml)

> Expect rough edges. Bug reports are very welcome (see [Feedback](#feedback)).

## What you'll see

- **Traffic for the time of day.** The mod reads the game's clock and the day of the week and fills each highway
  with the number of cars real counts show for that hour, with the right share of trucks and semis.
- **Jams that form on their own.** Every car near you is driven by a car-following and lane-changing model (IDM +
  MOBIL) with reaction delays, calibrated on real freeway recordings. Busy merges break down, queues grow backward,
  and stop-and-go waves roll upstream through the traffic.
- **Traffic to the horizon.** Real physics cars around you, light lookalike models further out, and far traffic
  out to 10 km, so a jam on the skyline looks like one. Cars fade between these levels as you drive.
- **Matched swaps.** When a far car comes close it is replaced by a real car of the same kind and paint: a
  pickup stays a pickup, a semi stays a semi with its trailer.
- **Crashes stick.** A car you hit stays a real, dented car while you're around. It does not vanish or reset.
- **Other roads too.** Off the highways, BeamNG's own traffic keeps running and shares the same car budget
  (ESC > Traffic > *Other roads*).
- **Light on your PC.** Never more than 10 physics cars at once, whatever the traffic. When the frame rate drops,
  the mod draws less far away instead of adding cars near you.
- **A Traffic tab in the ESC menu.** On/off switch, detail preset, frame-rate target, number of real cars, and
  how far moving cars are drawn.

**The same spot on I-405 in Bellevue at five times of day**, captured in game, with the traffic model's car counts,
speeds and flows:

![Time-of-day comparison in game](docs/media/timelapse-compare.gif)

## How it works

![What you see at each distance](docs/media/tiers.svg)

A traffic model runs the whole road around you, 5 km behind to 15 km ahead, and decides how busy every 200 m stretch
is and where it jams. Close to you, every car is driven individually. Only the cars that could reach you soonest
become real BeamNG physics cars.

<details open>
<summary><b>A day on a 20 km stretch</b>: the evening rush breaks down at a merge and the queue grows backward</summary>

![How the sim works](docs/media/how-the-sim-works.gif)
</details>

<details>
<summary><b>From above</b>: close, 1 km and 4 km views of a weekday morning</summary>

![Top-down view of traffic](docs/media/topdown.gif)
</details>

The animations are drawn straight from the mod's own traffic code run offline, not mock-ups.

## Where it has real data

![Coverage by country](docs/media/coverage.svg)

| | Countries | What the data gives |
|---|---|---|
| **Tier 1** | USA, Great Britain, Germany, Finland · *coming soon:* Norway, Switzerland, Austria | Hourly counts with truck share |
| **Tier 2** | Australia (NSW), New Zealand · *coming soon:* Australia (QLD, WA), France, Sweden, Canada (BC, Québec) | Yearly counts, patchier coverage |
| **Tier 3** | Everywhere else | Estimated from road size and nearby population (usually within 20-30 %) |

Tier 3 is built into the mod. Tiers 1 and 2 come in optional [data packs](#data-packs), one per region. With debug
mode on, the debug window's *Data* tab shows where the road you're on gets its numbers and how good they are (A to E).

## Install

You need BeamNG.drive 0.40.6 or newer and [BeamNG.Earth](https://github.com/TecnaGamer/BeamNG.Earth/releases) 1.10
or newer.

1. In BeamNG.Earth, open **Add-ons** > **Add from GitHub**, paste `DeRamp/beamng-earth-traffic` and press
   **Install**.
2. Optional, for real traffic counts: install a [data pack](#data-packs).
3. Start the game from the **BeamNG.Earth app** (not from Steam), load BeamNG.Earth and drive onto a highway. The
   traffic fills in around you.

No **Add from GitHub**? Download `hwTraffic.zip` from [Releases](https://github.com/DeRamp/beamng-earth-traffic/releases)
and put it, **still zipped**, in your mods folder: `%LOCALAPPDATA%\BeamNG\BeamNG.drive\current\mods\`. Use one route
or the other, not both: two copies load over each other.

### Data packs

Without a pack the mod estimates traffic from road size and nearby population. A pack swaps in real counts for its
region (see [Where it has real data](#where-it-has-real-data)).

1. Download the pack for the region you drive in from [Releases](https://github.com/DeRamp/beamng-earth-traffic/releases),
   for example `hwTraffic-data-GB.zip`.
2. Unzip it into `%LOCALAPPDATA%\BeamNG\BeamNG.drive\current\settings\hwTraffic\`, so that you get
   `...\settings\hwTraffic\us\index.json` (the folder is called `us` for every country).
3. **One pack at a time.** To change region, delete the `us` folder first, then unzip the new pack.

Packs live outside the mod, so they stay when the mod updates.

### Bug reports and stats (optional helper)

Press **Ctrl + Alt + B** in game, or **Report a bug** in the ESC menu's **Traffic** tab, to report a bug. The same
tab asks once whether to send anonymous stats (the regions you drive in and errors; no names or positions). See
[privacy](docs/PRIVACY.md) for exactly what is sent.

To send reports and stats straight from the game you need the **Traffic helper**, a small program that runs beside
the game. In the **Traffic** tab press **Install** under *Bug reports and stats*. Or by hand:

1. In BeamNG.Earth, open **Add-ons** > **Add from GitHub**, paste `DeRamp/earth-traffic-helper` and press **Install**.
2. Press **Start**, and tick **Start with BeamNG.Earth**.

Without the helper, **Send** opens a filled-in GitHub bug form in your browser instead, and stats stay on your PC.

## Using it

Press **ESC** and open the **Traffic** tab: the on/off switch (off gives you the game's own traffic back), game
traffic on other roads, the bug report button and stats. **Performance** sets the detail level, frame-rate target
and number of real cars.

## Updating

* Updates come through BeamNG.Earth's **Add-ons** page. Restart the game after an update.
* Installed the zip by hand? Replace `hwTraffic.zip` in `mods` with the new one, or move to the Add-ons page and
  delete the old zip first, or two copies load.
* Data packs and your settings are kept.

## Uninstalling

* **Remove** it on BeamNG.Earth's **Add-ons** page, or delete `hwTraffic.zip` from `mods`.
* To remove the data pack, logs and saved settings too, delete
  `%LOCALAPPDATA%\BeamNG\BeamNG.drive\current\settings\hwTraffic\`.
* The helper: **Remove** it on the **Add-ons** page.

## Feedback

- **Found a bug?** Press **Ctrl + Alt + B** in game, or use the
  [bug form](https://github.com/DeRamp/beamng-earth-traffic/issues/new?template=bug.yml).
- **Have an idea?** [Suggest it here](https://github.com/DeRamp/beamng-earth-traffic/issues/new?template=idea.yml).

## Credits and data licences

The mod ships **no BeamNG game assets**. The lookalike car models are built from scratch by
`tools/make_meshes.py`; real cars near you are the ones already in your game.

**Road data** (in the data packs)
- Road geometry, lanes, speed limits and ramps: © [OpenStreetMap](https://www.openstreetmap.org/copyright)
  contributors, [ODbL 1.0](https://opendatacommons.org/licenses/odbl/1-0/). The data packs are a derived database
  and are offered under the ODbL.

**Traffic counts** (in the data packs)
- **USA**: FHWA Highway Performance Monitoring System (HPMS) for daily volumes, lanes and road class, and FHWA
  Travel Monitoring Analysis System (TMAS) for hourly profiles. US government works, public domain.
- **Great Britain**: Department for Transport road traffic statistics (AADF and vehicle types) and National
  Highways WebTRIS (hourly profiles and vehicle lengths). Contains public sector information licensed under the
  [Open Government Licence v3.0](https://www.nationalarchives.gov.uk/doc/open-government-licence/version/3/).
- **Germany**: © Bundesanstalt für Straßenwesen (BASt), automatic counting stations,
  [dl-de/by-2-0](https://www.govdata.de/dl-de/by-2-0).
- **Finland**: Source: Fintraffic / [digitraffic.fi](https://www.digitraffic.fi/), TMS stations,
  [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/).
- **Australia (NSW)**: Transport for NSW traffic volume counts, [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/).
- **New Zealand**: NZ Transport Agency Waka Kotahi, state highway traffic monitoring sites,
  [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/).

**Flow model** (Tier 3, built into the mod)
- Building counts per 0.25° cell: [Overture Maps Foundation](https://overturemaps.org/) buildings, which include
  OpenStreetMap data, [ODbL 1.0](https://opendatacommons.org/licenses/odbl/1-0/).
- Trained on the HPMS, DfT, NZTA and Transport for NSW counts above. The pack builder's version also uses Meta
  High Resolution Settlement Layer population ([CC BY 4.0](https://creativecommons.org/licenses/by/4.0/)) and
  Overture places ([CDLA Permissive 2.0](https://cdla.dev/permissive-2-0/)).

**Calibration** (used to tune the model, not shipped)
- Caltrans Performance Measurement System (PeMS) District 8 detector data, via the PEMS08 research extract.
- NGSIM US-101 vehicle trajectories (US DOT FHWA), smoothed release by R. El Ballouli.

**Code**
- The Collada layout and object pooling pattern follow [BeamNG.Earth](https://github.com/TecnaGamer/BeamNG.Earth) (MIT).

BeamNG.drive is a trademark of BeamNG GmbH. This is a fan-made mod, not affiliated with BeamNG or BeamNG.Earth.

---

Developers: see [docs/DEVELOPMENT.md](docs/DEVELOPMENT.md) for the code layout and tests, and
[docs/INSTALL.md](docs/INSTALL.md) for test builds and building data packs.
