"""Test suites for tools/harness/run.py: plain Python lists of steps.

A step is one of:
  {'do': <harness command>, ...args}      sent through the mailbox; the run stops if the reply is not ok
                                           (add 'may_fail': True to carry on)
  {'wait': 'level' | 'player' | 'ready', 'timeout': s}   wait until the heartbeat says so
  {'sleep': s}                             let the game run (the watchdog keeps checking the heartbeat)
  {'mark': name}                           a marker in the telemetry stream
  {'from_reply': 'teleport', 'of': <step index>}  see FREEWAY below: send the previous lua result as teleport args
Suites marked earth=True need BeamNG.Earth (the Earth app started with the test user folder, docs/HARNESS.md).
"""
import os


LEVEL_WCUSA = '/levels/west_coast_usa/main.level.json'
LEVEL_EARTH = '/levels/beamng_earth/main.level.json'

# BeamNG.Earth's modding API (beamngEarth_api, Earth 1.10): teleport to lat, lon as the map's Go does
EARTH_GO = """
local api = rawget(_G, 'beamngEarth_api')
if not api then return false, 'beamngEarth_api missing (BeamNG.Earth not loaded?)' end
return api.teleport(%r, %r, 'harness')
"""

# Starts freeroam on a level (tries the APIs of recent BeamNG versions in turn).
LOAD_LEVEL = """
local lvl = %r
local ok = pcall(function() freeroam_freeroam.startFreeroam(lvl) end)
if not ok then ok = pcall(function() core_levels.startLevel(lvl) end) end
return ok
"""

# Finds the fastest one-way road segment of the level's road graph (the freeway) and returns a pose on it.
FREEWAY = """
local m = map.getMap()
local best, bestScore
-- (probe M0, West Coast USA: a one-way link runs inNode -> outNode, and the link stored under node a never has
-- inNode == a; the best pick is a 120 km/h, 4-lane ("++++") segment of 472 m)
for _, n in pairs(m.nodes) do
  for _, l in pairs(n.links or {}) do
    local na, nb = m.nodes[l.inNode], m.nodes[l.outNode]
    if na and nb and l.oneWay then
      local d = na.pos:distance(nb.pos)
      local score = (l.speedLimit or 0) * 100 + math.min(d, 500)
      if d > 40 and (not bestScore or score > bestScore) then best, bestScore = { a = na.pos, b = nb.pos, v = l.speedLimit }, score end
    end
  end
end
if not best then return nil end
local mid = (best.a + best.b) * 0.5
local dir = (best.b - best.a):normalized()
return { x = mid.x, y = mid.y, z = mid.z, dx = dir.x, dy = dir.y, speedLimit = best.v }
"""

COMMON_SETUP = [
    # in memory only: auto mode off (the caps must not move during a run), no debug window, fixed traffic seed
    {'do': 'config', 'v': {'autoEnabled': False}, 't': {'showUI': False, 'showOverlays': False}, 'seed': 4242},
    # the game caps an unfocused window at 30 fps (fpsLimitBackground); off, it runs at about 100 (probe M0). This
    # writes the TEST user folder's settings.json only (the game runs with -userpath)
    {'do': 'lua', 'code': "settings.setValue('fpsLimitBackgroundEnabled', false); "
                          "return settings.getValue('fpsLimitBackgroundEnabled')"},
]


def stock_start(level=LEVEL_WCUSA):
    return COMMON_SETUP + [
        {'do': 'lua', 'code': LOAD_LEVEL % level, 'timeout': 60},
        {'wait': 'player', 'timeout': 300},
        {'sleep': 5},
        {'do': 'lua', 'code': FREEWAY, 'save': 'freeway'},
        {'do': 'teleport', 'args_from': 'freeway'},
        {'sleep': 5},
        {'do': 'buildHere', 'ahead': 8000, 'behind': 3000},
        {'sleep': 2},
        {'do': 'teleport', 's': 'here', 'shoulder': True},
        {'do': 'freeze', 'on': True},
        {'wait': 'ready', 'timeout': 120},
    ]


def earth_start(lat=47.6075, lon=-122.1880, s='here', cw=None, hour=None):
    """BeamNG.Earth: go to lat, lon, let the mod load the corridor, park the player on its shoulder at s.

    hour: the game clock is set before the corridor loads, because the traffic model takes its clock (and the
    demand of that hour) once, when the corridor starts (main.startModel, world.todHour)."""
    clock = [{'do': 'setTime', 'hour': hour, 'play': False}] if hour is not None else []
    park = {'do': 'teleport', 's': s, 'shoulder': True}
    if cw:
        park['cw'] = cw
    return COMMON_SETUP + [
        {'do': 'lua', 'code': LOAD_LEVEL % LEVEL_EARTH, 'timeout': 60},
        {'wait': 'player', 'timeout': 600},
    ] + clock + [
        {'sleep': 10},
        {'do': 'lua', 'code': EARTH_GO % (lat, lon), 'timeout': 30},
        {'sleep': 60},                      # the place loads and the player is set down
        # the all-US data if installed, else the mod loads the I-405 pack by itself (autoLoad). The Bellevue
        # point is beside the freeway, not on it (probe 2026-12-02: corridor loaded, onCorridor false), so
        # snap onto the corridor's shoulder before waiting for ready
        {'do': 'loadUS', 'may_fail': True},
        {'wait': 'corridor', 'timeout': 300},
    ] + clock + [
        park,
        {'do': 'freeze', 'on': True},
        {'wait': 'ready', 'timeout': 180},
    ]


EARTH_START = earth_start()

# A busy I-405 spot for swap counts: southbound s 21800 m (47.6499, -122.1872, by NE 40th St), 4 lanes, 1.6 km
# from the nearest ramps either side, HPMS AADT 106k (the NB pack is 6 km of 2 lanes at 27k), weekday 17:00 peak
I405_BUSY = {'lat': 47.6499, 'lon': -122.1872, 's': 21800, 'cw': 'SB', 'hour': 17.0}

_LOD0_CHECK = open(os.path.join(os.path.dirname(os.path.abspath(__file__)), 'lod0_check.lua'), encoding='utf-8').read()

SUITES = {
    # only the setup (level, freeway, corridor, shoulder, freeze): use with --keep-game to look around by hand
    'setup': {'steps': stock_start()},
    # the same on BeamNG.Earth (I-405, Bellevue): use with --keep-game to look around
    'i405-setup': {'earth': True, 'steps': EARTH_START},

    # every change: the mod loads, traffic flows past the parked player, swaps happen, no regressions (about 5 min)
    'smoke': {
        'steps': stock_start() + [
            {'sleep': 20},                      # the pool spawns (one car per 0.5 s) and the model warms up
            {'do': 'record', 'on': True, 'near_m': 300, 'nearHz': 10, 'farHz': 1},
            {'mark': 'hold'},
            {'sleep': 180},
            {'do': 'record', 'on': False},
        ],
    },
    # code reload in the running game: the pool and puppets are rebuilt with nothing left behind
    'reload': {
        'steps': stock_start() + [
            {'sleep': 20},
            {'do': 'record', 'on': True},
            {'sleep': 30},
            {'do': 'reload', 'save': 'reload1', 'timeout': 60},
            {'do': 'config', 'v': {'autoEnabled': False}, 't': {'showUI': False}, 'seed': 4242},
            {'do': 'buildHere', 'ahead': 8000, 'behind': 3000},
            {'sleep': 30},
            {'do': 'reload', 'save': 'reload2', 'timeout': 60},
            {'do': 'buildHere', 'ahead': 8000, 'behind': 3000},
            {'sleep': 30},
            {'do': 'record', 'on': False},
        ],
    },
    # swaps at speed: the player car drives itself along the freeway (many promotions and demotions)
    'swap-stress': {
        'steps': stock_start() + [
            {'do': 'freeze', 'on': False},
            {'do': 'teleport', 's': 'here', 'lane': 1, 'ahead': 50},
            {'do': 'drive', 'mode': 'traffic', 'speed_kmh': 100},
            {'sleep': 20},
            {'do': 'record', 'on': True, 'near_m': 300, 'nearHz': 10, 'farHz': 1},
            {'mark': 'drive'},
            {'sleep': 360},
            {'do': 'record', 'on': False},
            {'do': 'drive', 'mode': 'stop'},
        ],
    },
    # engine probes P1-P10 one after another, unattended; verdicts land in the run's outbox log
    'probes': {
        'steps': stock_start() + [{'sleep': 20}] + [
            s for pid in ('P2', 'P1', 'P3', 'P4', 'P7', 'P9', 'P10') for s in (
                {'do': 'probe', 'id': pid, 'may_fail': True},
                {'wait': 'probe_done', 'timeout': 300},
                {'do': 'probe', 'id': pid, 'result': True, 'save': 'probe_' + pid},
            )
        ],
    },
    # the puppet materials: one picture of the lineup for Claude to look at (the only suite that takes one)
    'materials': {
        'steps': stock_start() + [
            {'do': 'lua', 'code': "return require('hwTraffic/lineup').spawn and require('hwTraffic/lineup').spawn() or 'no lineup.spawn'",
             'may_fail': True},
            {'sleep': 5},
            {'do': 'lua', 'code': "local p = require('hwTraffic/puppets'); return p.matInfo"},
            {'do': 'screenshot', 'name': 'lineup'},
        ],
    },
    # 0.8 LOD 0: the game's simplified traffic models on rails. The pool spawns simple_traffic configs, LOD 0 model files
    # are built into settings/hwTraffic/near/, cars pass the parked player; tools/harness/lod0_check.lua reads it all
    # back (twice), two pictures for the look, then the same 60 s with LOD 0 off for the frame-time comparison.
    'lod0': {
        'steps': stock_start() + [
            {'sleep': 40},                      # pool spawn (17 x 0.5 s) + model builds (one file read per frame)
            {'do': 'record', 'on': True, 'near_m': 300, 'nearHz': 10, 'farHz': 1},
            {'mark': 'lod0_on'},
            {'sleep': 60},
            {'do': 'lua', 'code': _LOD0_CHECK, 'save': 'lod0_check_1'},
            {'do': 'screenshot', 'name': 'lod0_a'},
            {'sleep': 4},
            {'do': 'screenshot', 'name': 'lod0_b'},
            {'sleep': 60},
            {'do': 'lua', 'code': _LOD0_CHECK, 'save': 'lod0_check_2'},
            {'do': 'config', 't': {'nearTier': False}},
            {'mark': 'lod0_off'},
            {'sleep': 60},
            {'do': 'lua', 'code': _LOD0_CHECK, 'save': 'lod0_check_off'},
            {'do': 'record', 'on': False},
        ],
    },
    # BeamNG.Earth, one spot on I-405 (downtown Bellevue, capture.lua's default), 3 min: the first Earth check
    'i405-quick': {
        'earth': True,
        'steps': EARTH_START + [
            {'sleep': 30},
            {'do': 'record', 'on': True, 'near_m': 300, 'nearHz': 10, 'farHz': 1},
            {'mark': 'bellevue'},
            {'sleep': 180},
            {'do': 'record', 'on': False},
        ],
    },
    # BeamNG.Earth at a busy spot (I405_BUSY, PM peak): enough swaps (30+) to read swap_drop_in / swap_spin
    'i405-busy': {
        'earth': True,
        'steps': earth_start(**I405_BUSY) + [
            {'sleep': 30},
            {'do': 'record', 'on': True, 'near_m': 300, 'nearHz': 10, 'farHz': 1},
            {'mark': 'i405_sb_21800_17h'},
            {'sleep': 240},
            {'do': 'record', 'on': False},
        ],
    },
    # 'reload' on BeamNG.Earth (I-405, Bellevue): after a code reload the mod loads the corridor again by itself
    # (tryAutoLoad: the all-US data if installed, else the I-405 pack), so wait for it instead of buildHere
    'i405-reload': {
        'earth': True,
        'steps': EARTH_START + [
            {'sleep': 20},
            {'do': 'record', 'on': True},
            {'sleep': 30},
        ] + [
            s for n in (1, 2) for s in (
                {'do': 'reload', 'save': f'reload{n}', 'timeout': 60},
                {'do': 'config', 'v': {'autoEnabled': False}, 't': {'showUI': False}, 'seed': 4242},
                {'do': 'loadUS', 'may_fail': True},
                {'wait': 'corridor', 'timeout': 180},
                {'wait': 'ready', 'timeout': 180},
                {'sleep': 30},
            )
        ] + [{'do': 'record', 'on': False}],
    },
    # nightly on BeamNG.Earth: I-405 at three spots and three times of day (about 45 min)
    'i405-nightly': {
        'earth': True,
        'steps': COMMON_SETUP + [
            {'wait': 'player', 'timeout': 600},
            {'do': 'loadUS', 'may_fail': True},
            {'wait': 'ready', 'timeout': 300},
            {'do': 'record', 'on': True, 'near_m': 300, 'nearHz': 10, 'farHz': 1},
        ] + [
            s for hour in (8, 14, 17) for at in (2000, 12000, 22000) for s in (
                {'do': 'setTime', 'hour': hour, 'play': False},
                {'do': 'teleport', 's': at, 'shoulder': True},
                {'do': 'freeze', 'on': True},
                {'wait': 'ready', 'timeout': 180},
                {'mark': f'spot_{at}_{hour}h'},
                {'sleep': 240},
            )
        ] + [{'do': 'record', 'on': False}],
    },
}
