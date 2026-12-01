All-US highway data goes here: `python tools/build_us.py --state WA` (or `--all`) writes `index.json`,
`profiles.json` and one folder per state. The mod also reads `<BeamNG user folder>/settings/hwTraffic/us/`, which wins
when both have a state. Nothing is shipped in the repo: build it on your PC (see docs/US_DATA.md).

The chain files are derived from OpenStreetMap: (c) OpenStreetMap contributors, ODbL 1.0. Traffic volumes and
profiles: FHWA HPMS and TMAS (public domain).
