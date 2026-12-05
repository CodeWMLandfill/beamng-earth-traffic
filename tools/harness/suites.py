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
import hashlib
import os

# Owner 2026-12-03: "the tests take way too long". QUICK (the run.py default; --full for overnight): drives and
# perf phases at half length. 
QUICK = os.environ.get('HWT_QUICK') == '1'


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
-- already on it (a batch: the game stayed open after the last suite): no reload
local cur = getMissionFilename and getMissionFilename() or ''
if cur ~= '' and lvl:find(cur:match('/levels/([^/]+)/') or '#none#', 1, true) and be:getPlayerVehicle(0) then return true end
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


# all-US data runs (us=True): the corridor the game had loaded before the teleport (the start spot's road) must not
# count as the corridor here (audit-i90 2026-12-03 audited Kirkland): it is unloaded after the teleport, and the mod's
# own autoLoad then tries the road under the player every 3 s until Earth has loaded the ground and finds it
# (unloadCorridor clears S.W at once, and run.py's waits take only a heartbeat written after the last command, so the
# 'corridor' wait after this cannot pass on the old corridor: the fixed 5 s sleep that was here is gone)
US_LOAD = [{'do': 'lua', 'code': "if hwTraffic_main then hwTraffic_main.unloadCorridor() end return true", 'timeout': 10}]


EARTH_HERE = """
local lat, lon = %r, %r
local api = rawget(_G, 'beamngEarth_api')
local v = be:getPlayerVehicle(0)
if not (api and v) then return { done = false, why = 'no api or player' } end
local okR, ready = pcall(api.ready)
local okP, p = pcall(api.pose)
local here = okP and type(p) == 'table' and p.lat and math.abs(p.lat - lat) < 0.02 and math.abs(p.lon - lon) < 0.03
local pos = v:getPosition()
local hit = castRayStatic(vec3(pos.x, pos.y, pos.z + 3), vec3(0, 0, -1), 20)
local ground = hit ~= nil and hit < 20
return { done = (okR and ready and here and ground) and true or false, ready = okR and ready, here = here, hit = hit }
"""


def earth_start(lat=47.6075, lon=-122.1880, s='here', cw=None, hour=None, us=False):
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
        {'sleep': 3},
        {'do': 'lua', 'code': EARTH_GO % (lat, lon), 'timeout': 30},
        # the place loads and the player is set down: was a fixed 60 s, now polled (the car near the spot, ground
        # under it, then 5 s to settle)
        {'sleep': 8},
        {'poll': EARTH_HERE % (lat, lon), 'every': 1, 'max_s': 120, 'save': 'earth_here'},
        {'sleep': 5},
        # the all-US data if installed, else the mod loads the I-405 pack by itself (autoLoad). The Bellevue
        # point is beside the freeway, not on it (probe 2026-12-02: corridor loaded, onCorridor false), so
        # snap onto the corridor's shoulder before waiting for ready
    ] + (US_LOAD if us else [{'do': 'loadUS', 'may_fail': True}]) + [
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
_LOD1_CHECK = open(os.path.join(os.path.dirname(os.path.abspath(__file__)), 'lod1_check.lua'), encoding='utf-8').read()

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


# Performance (2026-12-02, 0.8.1-test frame-time report): every-frame frame times (perf.jsonl, mod_dev perf.lua) in
# phases that switch one thing at a time, on top of what Aidan plays with: preset Medium, debug window and overlays on
# (his config.json). Each phase gets PERF_SETTLE_S before its mark so the switch's own hitch is not counted.
PERF_PHASE_S = 45 if QUICK else 90
PERF_SETTLE_S = 8


def _q(s):
    """A phase length a suite sets itself, halved in QUICK like the default ones (not under 45 s: at about 100 fps
    that is still 4500 frames a phase; the A / B repeats of each suite show the drift)."""
    return max(45, s // 2) if QUICK else s
_AIDAN = {'preset': 'Medium', 't': {'debugMode': True, 'showUI': True, 'showOverlays': True, 'nearTier': True}}
PERF_PHASES = [
    ('aidan', _AIDAN),
    ('no_ui', {'t': {'showUI': False, 'showOverlays': False}}),
    ('no_ui_no_lod0', {'t': {'nearTier': False}}),
    ('no_ui_b', {'t': {'nearTier': True}}),
    ('aidan_b', {'t': {'debugMode': True, 'showUI': True, 'showOverlays': True}}),
]


def perf_phases(phases=PERF_PHASES, phase_s=PERF_PHASE_S, mod_off=True):
    steps = [{'do': 'perf', 'on': True}]
    # the switch itself (and its hitch) goes into a 'settle' phase the report leaves out
    for name, cfg in phases:
        steps += [{'mark': 'settle'}, {'do': 'config', **cfg}, {'sleep': PERF_SETTLE_S}, {'mark': name},
                  {'sleep': phase_s}]
    if mod_off:
        # the engine alone (mod off: our pool, puppets and LOD 0 objects deleted)
        steps += [{'mark': 'settle'}, {'do': 'enable', 'on': False}, {'sleep': PERF_SETTLE_S + 5}, {'mark': 'mod_off'},
                  {'sleep': phase_s},
                  {'do': 'enable', 'on': True}]
    return steps + [{'mark': 'end'}, {'do': 'perf', 'on': False}]


# the pool spawned and every LOD 0 model built (nearbuild idle), so the first phase is not still warming up
WAIT_WARM = {'do': 'lua', 'timeout': 10, 'code':
             "local nb = package.loaded['hwTraffic/nearbuild']; local f = package.loaded['hwTraffic/fleet']; "
             "return { build = nb and nb.busy() or false, pool = f and f.state, stats = nb and nb.stats }"}
# was 40 + 20 s fixed: now polled until the pool is full and the LOD 0 builder idle (at least 15 s, at most 120 s)
_WARM_DONE = WAIT_WARM['code'].replace('return {', 'return { done = (f and f.state == "ready" or false) and not (nb and nb.busy()), ', 1)
_WARM = [{'sleep': 15}, {'poll': _WARM_DONE, 'every': 1, 'max_s': 120, 'save': 'warm'}]

# 0.9 LOD 1 made from LOD 0, and fades between LODs (tools/harness/lod1_check.lua, criteria in its header). Contrarian
# pass 2026-12-03 folded in: the cache is deleted first (else old files are judged and the builder never runs), the
# builds are waited for by polling (not a fixed sleep), lod1BuildMs goes back to 3 and the builder must be idle before
# the perf phases, farShown is sampled several times, the fade and pop checks are screenshot pairs at one camera, and
# the perf phases use the perf-parked preset (_AIDAN) in the order on / off / on_b so drift shows.
# the LOD 1 cache is cleared only when the builder code changed (it cost 3.5 min of rebuild every run): a stamp of
# the builder files' hash is kept beside the cache
def _builder_hash():
    root = os.path.join(os.path.dirname(os.path.abspath(__file__)), '..', '..', 'mod', 'lua', 'ge', 'extensions', 'hwTraffic')
    h = hashlib.sha1()
    for n in ('nearbuild.lua', 'meshlod.lua', 'daetrim.lua', 'nearmodels.lua'):
        p = os.path.join(root, n)
        if os.path.isfile(p):
            with open(p, 'rb') as f:
                h.update(f.read())
    # HWT_FRESH_LOD1=1 (run.py --fresh-lod1): a stamp that never matches, so the cache goes
    return h.hexdigest()[:12] + ('-fresh' if os.environ.get('HWT_FRESH_LOD1') == '1' else '')


_LOD1_STAMP = '/settings/hwTraffic/near/l1code.txt'
_LOD1_CLEAR = (
    "local want = '" + _builder_hash() + "'; local have = readFile('" + _LOD1_STAMP + "'); "
    "if have == want then return { removed = 0, kept = want } end; "
    "local n = 0; "
    "for _, pat in ipairs({ {'/settings/hwTraffic/near/', '*_l1v*.dae'}, {'/settings/hwTraffic/lod1/', '*.json'}, "
    "{'/settings/hwTraffic/near/', '*.json'} }) do "
    "for _, f in ipairs(FS:findFiles(pat[1], pat[2], 0, false, false) or {}) do FS:removeFile(f); n = n + 1 end end; "
    "writeFile('" + _LOD1_STAMP + "', want); "      # after the old files are gone (an aborted clear clears again)
    "return { removed = n }")
_LOD1_BUILT = (
    "local nb = package.loaded['hwTraffic/nearbuild']; local lod0, lod1 = 0, 0; "
    "for _, d in pairs(nb.done) do if d then lod0 = lod0 + 1 end end; "
    "for _ in pairs(nb.lod1) do lod1 = lod1 + 1 end; "
    "return { done = lod0 > 0 and not nb.busy() and lod1 >= lod0, lod0 = lod0, lod1 = lod1, busy = nb.busy(), "
    "stats = nb.lod1Stats }")
_LOD1_IDLE = (
    "local nb = package.loaded['hwTraffic/nearbuild']; return { done = not nb.busy(), stats = nb.lod1Stats }")
_FADE_HOLD = "package.loaded['hwTraffic/fade'].hold = {a}; return 'hold {a}'"


def _lod1_start():
    # the cache goes before the level loads, so nothing has read it yet (the player stays frozen on the shoulder
    # from stock_start, so the camera is the same for each screenshot pair below)
    st = stock_start()
    n = len(COMMON_SETUP)
    return st[:n] + [{'do': 'lua', 'code': _LOD1_CLEAR, 'save': 'lod1_clear'}] + st[n:]


SUITES['lod1'] = {
    'steps': _lod1_start() + [
        {'do': 'config', **_AIDAN},
        {'do': 'config', 'v': {'lod1BuildMs': 12}, 't': {'lod1FromNear': True, 'fadeMode': 'auto'}},
        {'sleep': 40},
        {'do': 'lua', 'code': _LOD1_CHECK, 'save': 'lod1_check_0', 'timeout': 30},
        # LOD 1 jobs start after every LOD 0 job: about 4 s of Lua per config, 15-20 configs
        {'poll': _LOD1_BUILT, 'every': 2, 'max_s': 600, 'save': 'lod1_built'},
        {'do': 'config', 'v': {'lod1BuildMs': 3}},
        {'do': 'record', 'on': True, 'near_m': 400, 'nearHz': 10, 'farHz': 1},
        {'mark': 'rec_start'},
        {'sleep': 20},
    ] + [
        # farShown at one instant can be 0 on an empty stretch: five samples, judge the max
        s for k in range(5) for s in (
            {'do': 'lua', 'code': _LOD1_CHECK, 'save': f'lod1_check_1_{k}', 'timeout': 30},
            {'sleep': 2},
        )
    ] + [
        {'do': 'screenshot', 'name': 'lod1_a'},
        {'sleep': 4},
        {'do': 'screenshot', 'name': 'lod1_b'},
        # fades: one camera, every LOD 0 / LOD 1 car at alpha 1 then 0.1; cars nearly gone in fade_low = the engine
        # takes the fade fields. The check runs while held so its field probe sees a faded object.
        {'do': 'config', 't': {'fadeStatic': 'instance'}},
        {'do': 'lua', 'code': _FADE_HOLD.format(a=1)},
        {'sleep': 1},
        {'do': 'screenshot', 'name': 'fade_full'},
        {'do': 'lua', 'code': _FADE_HOLD.format(a=0.1)},
        {'sleep': 1},
        {'do': 'screenshot', 'name': 'fade_low'},
        {'do': 'lua', 'code': _LOD1_CHECK, 'save': 'lod1_check_held', 'timeout': 30},
        {'do': 'lua', 'code': "package.loaded['hwTraffic/fade'].hold = nil; return 'released'"},
        {'do': 'config', 't': {'fadeStatic': 'off'}},
        {'sleep': 2},
        # pop: the same camera, near LOD 0 cars sent to LOD 1 (nearCap 0), before and after
        {'do': 'screenshot', 'name': 'pop_before'},
        {'do': 'config', 'v': {'nearCap': 0}},
        {'sleep': 1},
        {'do': 'screenshot', 'name': 'pop_after'},
        {'do': 'config', **_AIDAN},
        {'sleep': 20},
        {'do': 'lua', 'code': _LOD1_CHECK, 'save': 'lod1_check_2', 'timeout': 30},
        {'do': 'record', 'on': False},
        # perf: the builder must be idle, else its slices are in the numbers
        {'poll': _LOD1_IDLE, 'every': 2, 'max_s': 300, 'save': 'lod1_idle'},
    ] + perf_phases([
        ('lod1_on', {'t': {'lod1FromNear': True, 'fadeMode': 'auto'}}),
        ('lod1_off', {'t': {'lod1FromNear': False}}),
        ('lod1_on_b', {'t': {'lod1FromNear': True}}),
        ('fades_off', {'t': {'fadeMode': 'off'}}),
        ('fades_on_b', {'t': {'fadeMode': 'auto'}}),
    ], phase_s=PERF_PHASE_S, mod_off=False),
}

SUITES['perf-parked'] = {
    # West Coast USA, player parked on the shoulder: the steady cost of each tier with traffic flowing past
    'steps': stock_start() + [{'do': 'config', **_AIDAN}] + _WARM + perf_phases(),
}
SUITES['perf-drive'] = {
    # West Coast USA, the player drives itself at 100 km/h: swaps, LOD 0 builds of new looks, the corridor moving
    'steps': stock_start() + [
        {'do': 'config', **_AIDAN},
    ] + _WARM + [
        {'do': 'freeze', 'on': False},
        {'do': 'teleport', 's': 'here', 'lane': 1, 'ahead': 50},
        {'do': 'drive', 'mode': 'traffic', 'speed_kmh': 100},
        {'sleep': 10},
    ] + perf_phases(mod_off=False) + [{'do': 'drive', 'mode': 'stop'}],
}
# with the all-US data (Aidan's WA pack) the corridor is built from the road under the player and has its own
# carriageway ids and s (not the I-405 pack's 'SB' / 21800): park at the player's own spot
I405_BUSY_US = {'lat': 47.6499, 'lon': -122.1872, 's': 'here', 'cw': None, 'hour': 17.0, 'us': True}

SUITES['perf-i405'] = {
    'earth': True,
    # BeamNG.Earth, the busy I-405 spot at the PM peak with the all-US data (WA pack) when installed: Aidan's setup
    'steps': earth_start(**I405_BUSY_US) + [{'do': 'config', **_AIDAN}] + _WARM + perf_phases(),
}
SUITES['perf-i405-drive'] = {
    'earth': True,
    # BeamNG.Earth, the player drives itself along I-405 (Earth tile streaming, corridor chunk moves, swaps at speed)
    'steps': earth_start(**I405_BUSY_US) + [{'do': 'config', **_AIDAN}] + _WARM + [
        {'do': 'freeze', 'on': False},
        {'do': 'teleport', 's': 'here', 'lane': 1, 'ahead': 50},
        {'do': 'drive', 'mode': 'traffic', 'speed_kmh': 100},
        {'sleep': 10},
    ] + perf_phases(phase_s=_q(60), mod_off=False) + [{'do': 'drive', 'mode': 'stop'}],
}


# Pool size (Aidan, 2026-12-03: "how many are really needed?"): the same parked spot with 24, 12, 17 and 24 pool cars.
# Each phase reads the swap match counters (real.stats) before and after, so the cost in exact stand-ins shows too.
def _pool(n):
    return {'do': 'lua', 'timeout': 10, 'code':
            "local c = require('hwTraffic/config'); c.v.poolSize = %d; require('hwTraffic/fleet').resize(); "
            "return c.v.poolSize" % n}


POOL_STATS = ("local r = package.loaded['hwTraffic/real']; local f = package.loaded['hwTraffic/fleet']; "
              "local nm = package.loaded['hwTraffic/nearmodels']; "
              "local m = rawget(_G, 'hwTraffic_main'); local T = m and m.S and m.S.T; "
              "return { stats = r and r.stats, pool = r and #r.pool, fleet = f and f.state, "
              "relooks = nm and nm.stats.relooks, tiers = T and T.stats }")


def pool_phases(sizes=(24, 12, 17, 24), phase_s=_q(180)):
    steps = [{'do': 'config', **_AIDAN, 't': {'showUI': False, 'showOverlays': False, 'nearTier': True}},
             {'do': 'perf', 'on': True}]
    for i, n in enumerate(sizes):
        name = f'pool{n}' + ('_b' if n in sizes[:i] else '')
        # resize deletes only parked cars: a second call after 15 s catches the ones that were bound
        steps += [{'mark': 'settle'}, _pool(n), {'sleep': 15}, _pool(n), {'sleep': 15},
                  {'do': 'lua', 'code': POOL_STATS, 'save': name + '_start'},
                  {'mark': name}, {'sleep': phase_s},
                  {'do': 'lua', 'code': POOL_STATS, 'save': name + '_end'}]
    return steps + [{'mark': 'end'}, {'do': 'perf', 'on': False}]


SUITES['perf-pool'] = {
    'steps': stock_start() + [{'do': 'config', **_AIDAN}] + _WARM + pool_phases(),
}


# Which tier costs the engine time: perf-parked showed the mod at ~10.6 ms a frame against 4.9 ms off, but only ~1.2 ms
# of that in our Lua. One tier at a time switched off (West Coast USA, parked, debug window off).
PARTS_PHASES = [
    ('all', {**_AIDAN, 't': {'showUI': False, 'showOverlays': False, 'nearTier': True}}),
    ('no_lod2', {'v': {'impostorCap': 0}}),
    ('no_lod2_lod1', {'v': {'puppetCap': 0}, 't': {'nearTier': False}}),
    ('all_b', {'v': {'impostorCap': 2000, 'puppetCap': 100}, 't': {'nearTier': True}}),
    ('soft5', {'v': {'realSlots': 5}}),
    ('soft1', {'v': {'realSlots': 1}}),
    ('soft1_nostandby', {'v': {'standby': 0}}),
    ('all_c', {'v': {'realSlots': 10, 'standby': 2}}),
]
SUITES['perf-parts'] = {
    'steps': stock_start() + [{'do': 'config', **_AIDAN}] + _WARM + perf_phases(PARTS_PHASES, phase_s=_q(60)),
}


# The rest of the mod's engine cost (perf-parts: tiers and debug window ~1 ms, 10 -> 5 soft-body cars ~0.5 ms, yet
# mod on 11.2 ms vs off 6.5 ms): no soft-body cars at all (no promotions; the real ones are demoted as they pass),
# and the GE Lua allocation rate (perf.lua kb) for garbage collection time that no module timer sees.
PROBE_PHASES = [
    ('all', {**_AIDAN, 't': {'showUI': False, 'showOverlays': False, 'nearTier': True}}),
    ('soft0', {'t': {'noPromotions': True}, 'v': {'standby': 0}}),
    ('all_b', {'t': {'noPromotions': False}, 'v': {'standby': 2}}),
]
SUITES['perf-probe'] = {
    'steps': stock_start() + [{'do': 'config', **_AIDAN}] + _WARM + perf_phases(PROBE_PHASES, phase_s=_q(90)),
}


# Road audit (Aidan's overnight list, 2026-12-03): floating cars, cars off their lanes / off the road on I-90 by the
# Columbia, no traffic on the other carriageway. At each spot: audit_check.lua (our lines against the game's road
# graph, our road heights and drawn car heights against the surface, cars per carriageway) and a screenshot; then the
# player is moved 1.5 km on along the corridor (a chunk move, new Earth tiles) and the next spot is audited.
_AUDIT = open(os.path.join(os.path.dirname(os.path.abspath(__file__)), 'audit_check.lua'), encoding='utf-8').read()
_PLAYER = {'preset': 'Medium', 't': {'debugMode': False, 'nearTier': True}}   # debug off, as a player has it
# where Aidan drove I-90 (his teleport 46.94, -120.08; the eastbound carriageway in the WA data is 80 m from it)
I90_VANTAGE = {'lat': 46.940717, 'lon': -120.079877, 's': 'here', 'cw': None, 'hour': 13.0, 'us': True}


def audit_spots(n=6, step_m=1500, tag='a'):
    steps = []
    for k in range(n):
        steps += [{'sleep': 45}, {'do': 'lua', 'code': _AUDIT, 'timeout': 30, 'save': f'audit_{tag}{k}'},
                  {'do': 'screenshot', 'name': f'audit_{tag}{k}'},
                  {'do': 'teleport', 's': 'here', 'ahead': step_m, 'shoulder': True}]
    return steps


SUITES['audit-i90'] = {
    'earth': True,
    'steps': earth_start(**I90_VANTAGE) + [{'do': 'config', **_PLAYER}] + _WARM + audit_spots(8),
}
SUITES['audit-i405'] = {
    'earth': True,
    'steps': earth_start(**I405_BUSY_US) + [{'do': 'config', **_PLAYER}] + _WARM + audit_spots(5),
}
# Owner 2026-12-03: "Cars often still aren't in their correct lanes. I-40 West of Albuquerque": the US data there
# switches between 2 and 3 lanes every few hundred metres (auxiliary lanes, corridor.anchorLanes). Eastbound at Unser
# Blvd, then 1.5 km on at each spot.
I40_ABQ = {'lat': 35.06665, 'lon': -106.78411, 's': 'here', 'cw': None, 'hour': 13.0, 'us': True}
SUITES['audit-i40-abq'] = {
    'earth': True,
    'steps': earth_start(**I40_ABQ) + [{'do': 'config', **_PLAYER}] + _WARM + audit_spots(4),
}


# Driving (Aidan, 2026-12-03: "find bugs while the player is moving"): the player drives itself along the corridor at
# 105 km/h (mod_dev autopilot.lua: ai.driveUsingPath on game-road nodes on our carriageway, drive.jsonl every second:
# corridor, lane, speed, cars per carriageway, drawn counts, moves / reloads, soft-body damage), frame times all the
# way (perf.jsonl), a road audit every 2 minutes, and the LOD 0 wheels / semi hitch probe once before setting off.
_MACRO = open(os.path.join(os.path.dirname(os.path.abspath(__file__)), 'macro_probe.lua'), encoding='utf-8').read()
_WHEELS = open(os.path.join(os.path.dirname(os.path.abspath(__file__)), 'wheel_probe.lua'), encoding='utf-8').read()


def drive_steps(minutes=8, audit_every_s=120, speed_kmh=105, shoulder=None, after_load=()):
    if QUICK:
        minutes, audit_every_s = min(minutes, 3), 60
    # Owner, watching drive 4 (2026-12-03): the parked test car held traffic up before it drove, then met little of
    # it, and pulled out into a car. So the traffic is loaded afresh right before (no queue left behind the car), and
    # the car starts in a lane at the drive speed, in the biggest gap of the flow (autopilot launch).
    steps = [{'do': 'lua', 'code': _WHEELS, 'timeout': 30, 'save': 'wheels'}] + US_LOAD + [
             {'wait': 'corridor', 'timeout': 120}, {'sleep': 3}] + list(after_load) + [
             {'do': 'freeze', 'on': False},
             {'do': 'perf', 'on': True}, {'mark': 'drive'},
             {'do': 'autopilot', 'on': True, 'speed_kmh': speed_kmh, 'launch': not shoulder, 'shoulder': shoulder}]
    for k in range(max(1, int(minutes * 60 // audit_every_s))):
        steps += [{'sleep': audit_every_s}, {'do': 'lua', 'code': _AUDIT, 'timeout': 30, 'save': f'audit_d{k}'},
                  {'do': 'lua', 'code': _MACRO, 'timeout': 30, 'save': f'macro_d{k}'},
                  {'do': 'screenshot', 'name': f'drive_{k}'}]
    return steps + [{'do': 'autopilot', 'on': False}, {'mark': 'end'}, {'do': 'perf', 'on': False}]


SUITES['drive-i90'] = {
    'earth': True,
    'steps': earth_start(**I90_VANTAGE) + [{'do': 'config', **_PLAYER}] + _WARM + drive_steps(),
}
SUITES['drive-i405'] = {
    'earth': True,
    'steps': earth_start(**I405_BUSY_US) + [{'do': 'config', **_PLAYER}] + _WARM + drive_steps(),
}

_GAPS = open(os.path.join(os.path.dirname(os.path.abspath(__file__)), 'gap_probe.lua'), encoding='utf-8').read()
# road-graph gaps and far heights round the I-90 start (drive-i90 2026-12-03 findings)
SUITES['gap-i90'] = {
    'earth': True,
    'steps': earth_start(**I90_VANTAGE) + [{'do': 'config', **_PLAYER}] + _WARM + [
        {'do': 'lua', 'code': _GAPS, 'timeout': 60, 'save': 'gaps'},
        {'do': 'screenshot', 'name': 'gaps'}],
}
# the same busy I-405 stretch at night: lights on soft bodies, LOD 0 beams, LOD 2 lights, crashes in dense traffic
SUITES['drive-i405-night'] = {
    'earth': True,
    'steps': earth_start(**dict(I405_BUSY_US, hour=21.5)) + [{'do': 'config', **_PLAYER}] + _WARM + drive_steps(minutes=6),
}


# Owner 2026-12-03: "I went up an on ramp and it slowed the game way down for a few seconds while it loaded in the
# traffic data". Frame times while the road is loaded afresh with the data files not cached (as on a new motorway),
# twice, then the I-405 drive with the swap watch.
_RELOAD_COLD = ("local cl = package.loaded['hwTraffic/corridorLoad']; if cl then cl.usReload() end "
                "if hwTraffic_main then hwTraffic_main.unloadCorridor() end return true")


def load_steps():
    steps = [{'do': 'freeze', 'on': False}, {'do': 'perf', 'on': True}, {'mark': 'idle'}, {'sleep': 15}]
    for k in (1, 2):
        steps += [{'mark': f'reload{k}'}, {'do': 'lua', 'code': _RELOAD_COLD, 'timeout': 10}, {'sleep': 2},
                  {'wait': 'corridor', 'timeout': 120}, {'sleep': 15}]
    return steps + [{'mark': 'loaded'}, {'sleep': 5}, {'do': 'perf', 'on': False}]


SUITES['load-i405'] = {
    'earth': True,
    'steps': earth_start(**I405_BUSY_US) + [{'do': 'config', **_PLAYER}] + _WARM + load_steps() + drive_steps(minutes=6),
}

# Owner 2026-12-03: "do driving tests of a variety of different traffic situations". With the existing drive-i405
# (17:00 jam), drive-i405-night and drive-i90 (rural, 13:00): midday free flow, the empty early morning, and I-5
# through downtown Seattle at the morning peak (lane drops, left exits, ramps every few hundred metres).
I5_DOWNTOWN_US = {'lat': 47.620563, 'lon': -122.328659, 's': 'here', 'cw': None, 'hour': 8.0, 'us': True}
SUITES['drive-i405-noon'] = {
    'earth': True,
    'steps': earth_start(**dict(I405_BUSY_US, hour=12.5)) + [{'do': 'config', **_PLAYER}] + _WARM + drive_steps(minutes=6),
}
SUITES['drive-i405-early'] = {
    'earth': True,
    'steps': earth_start(**dict(I405_BUSY_US, hour=4.5)) + [{'do': 'config', **_PLAYER}] + _WARM + drive_steps(minutes=5),
}
SUITES['drive-i5-am'] = {
    'earth': True,
    'steps': earth_start(**I5_DOWNTOWN_US) + [{'do': 'config', **_PLAYER}] + _WARM + drive_steps(minutes=6),
}

# Owner's driving style (2026-12-03): "I often drive faster than traffic in the shoulder. Either oncoming or opposing",
# and "When I'm driving fast beside stop and go traffic, the game often stutters ... coming from the real cars". The
# I-405 17:00 jam, the test car at 90 km/h on the right shoulder, then on the median shoulder (beside the oncoming
# carriageway). Watch: frame times (perf.jsonl), soft bodies spawned and dropped, swaps.
SUITES['drive-shoulder-jam'] = {
    'earth': True,
    'steps': earth_start(**I405_BUSY_US) + [{'do': 'config', **_PLAYER}] + _WARM + drive_steps(minutes=4, speed_kmh=90,
                                                                                               shoulder='right'),
}
SUITES['drive-median-jam'] = {
    'earth': True,
    'steps': earth_start(**I405_BUSY_US) + [{'do': 'config', **_PLAYER}] + _WARM + drive_steps(minutes=4, speed_kmh=90,
                                                                                               shoulder='left'),
}


# ------------------------------------------------------------------ bug hunt (2026-12-03, G1-G8)
# The ranked in-game tests from the bug-class review ("hwTraffic: bug classes, predicted bugs and ranked tests").
# G1 shoulder is drive-shoulder-jam + drive-median-jam + drive-i405 (control, in lane, same spot and hour).
_HOP = open(os.path.join(os.path.dirname(os.path.abspath(__file__)), 'hop_probe.lua'), encoding='utf-8').read()
_CRASH = open(os.path.join(os.path.dirname(os.path.abspath(__file__)), 'crash_probe.lua'), encoding='utf-8').read()


def hop_samples(tag, n=15, every=3):
    return [s for k in range(n) for s in ({'sleep': every}, {'do': 'lua', 'code': _HOP, 'timeout': 30,
                                                                'save': f'hop_{tag}_{k:02d}'})]


def hop(lat, lon, tag, n=15, every=3):
    """Teleport with BeamNG.Earth's own API (the ground streams in there) and watch what is drawn for n x every s."""
    return [{'do': 'lua', 'code': _HOP, 'timeout': 30, 'save': f'hop_{tag}_before'},
            {'mark': f'hop_{tag}'},
            {'do': 'lua', 'code': EARTH_GO % (lat, lon), 'timeout': 30}] + hop_samples(tag, n, every)


def earth_go_corridor(lat, lon, hour=None):
    """Like earth_start on a level already loaded: go there, load the corridor afresh, park on its shoulder."""
    clock = [{'do': 'setTime', 'hour': hour, 'play': False}] if hour is not None else []
    return clock + [
        {'do': 'lua', 'code': EARTH_GO % (lat, lon), 'timeout': 30},
        {'sleep': 8},
        {'poll': EARTH_HERE % (lat, lon), 'every': 3, 'max_s': 120, 'save': 'earth_here'},
        {'sleep': 5}] + US_LOAD + [
        {'wait': 'corridor', 'timeout': 300},
        {'do': 'teleport', 's': 'here', 'shoulder': True},
        {'do': 'freeze', 'on': True},
        {'wait': 'ready', 'timeout': 180}]


# the US data sets each carriageway's truck share (usdata, micro ms.truckShare): config truckShare is only the fallback
_SEMI_SHARE = ("local S = hwTraffic_main and hwTraffic_main.S; local n = 0; if S and S.W then "
               "for _, id in ipairs(S.W.cor.order) do S.W.mic[id].truckShare = 0.5; n = n + 1 end end; return n")
# G2: semis. Half the trucks semis (truckShare 0.5), midday I-405 drive: every semi bind against the game's own
# coupler hook (events 'coupled' / 'decoupled', main.onCouplerAttached).
SUITES['semi-hitch'] = {
    'earth': True,
    'steps': earth_start(**dict(I405_BUSY_US, hour=12.5)) + [{'do': 'config', **_PLAYER}]
    + _WARM + [{'do': 'lua', 'code': _HOP, 'timeout': 30, 'save': 'semis_before'}]
    + drive_steps(minutes=4, after_load=[{'do': 'lua', 'code': _SEMI_SHARE, 'timeout': 10, 'save': 'semi_share'}])
    + [{'do': 'lua', 'code': _HOP, 'timeout': 30, 'save': 'semis'}],
}
# G3: swaps on a grade. I-40 eastbound down Nine Mile Hill (about 5 %), west of Albuquerque, 13:00. Also the owner's
# "wrong lanes, I-40 west of Albuquerque" on the screenshots.
I40_HILL = {'lat': 35.05226, 'lon': -106.85323, 's': 'here', 'cw': None, 'hour': 13.0, 'us': True}
SUITES['grade-swaps'] = {
    'earth': True,
    'steps': earth_start(**I40_HILL) + [{'do': 'config', **_PLAYER}] + _WARM + drive_steps(minutes=4),
}
# G4: teleports. From the I-405 start: 2 km on along it, 20 km on (Renton), then 2,000 km to I-40 at Albuquerque.
SUITES['teleport-sweep'] = {
    'earth': True,
    'steps': earth_start(**I405_BUSY_US) + [{'do': 'config', **_PLAYER}] + _WARM + [{'do': 'freeze', 'on': False}]
    + hop(47.632023, -122.188205, '2km') + hop(47.479633, -122.20174, '20km')
    + hop(35.06665, -106.78411, 'abq', n=20),
}
# G5: beside the motorway (owner: "near a highway but not on it, I can't see any traffic"): 150 m west of I-405, then
# 400 m west, then back onto it.
SUITES['beside-road'] = {
    'earth': True,
    'steps': earth_start(**I405_BUSY_US) + [{'do': 'config', **_PLAYER}] + _WARM + [{'do': 'freeze', 'on': False}]
    + hop(47.632023, -122.190205, 'w150', n=12) + hop(47.632023, -122.193505, 'w400', n=12)
    + hop(47.632023, -122.188205, 'back', n=10),
}
# G6: a crashed soft body. Drive in lane, throw the nearest soft body sideways, stop; it must stay a soft body while
# the player is within 300 m, and go once he has left (600 m on).
SUITES['crash-hold'] = {
    'earth': True,
    # 17:00 (the jam): soft bodies round the player at a stop; noon free flow had none 20-200 m away (run 12:09).
    # The kick is polled until there is one.
    'steps': earth_start(**I405_BUSY_US) + [{'do': 'config', **_PLAYER}] + _WARM
    + drive_steps(minutes=1)[:-3] + [
        {'do': 'autopilot', 'on': False}, {'do': 'freeze', 'on': True}, {'sleep': 2},
        {'poll': "CRASH_MODE = 'kick'\n" + _CRASH, 'every': 3, 'max_s': 60, 'save': 'crash_kick'},
        {'sleep': 0.5}, {'do': 'lua', 'code': "CRASH_MODE = 'look'\n" + _CRASH, 'timeout': 30, 'save': 'crash_look_0s5'}]
    + [s for k in range(10) for s in ({'sleep': 5}, {'do': 'lua', 'code': "CRASH_MODE = 'look'\n" + _CRASH,
                                                     'timeout': 30, 'save': f'crash_look{k:02d}'})]
    + [{'do': 'teleport', 's': 'here', 'ahead': 600, 'shoulder': True}]
    + [s for k in range(6) for s in ({'sleep': 5}, {'do': 'lua', 'code': "CRASH_MODE = 'look'\n" + _CRASH,
                                                    'timeout': 30, 'save': f'crash_gone{k:02d}'})]
    + [{'mark': 'end'}, {'do': 'perf', 'on': False}],
}
# G7: the I-40 audit by Earth teleports (audit-i40-abq teleported along the line onto unloaded ground, z 0).
SUITES['audit-i40-hops'] = {
    'earth': True,
    'steps': earth_start(**I40_ABQ) + [{'do': 'config', **_PLAYER}] + _WARM + [
        s for k, (la, lo) in enumerate([(35.03086, -106.95073), (35.05226, -106.85323), (35.09346, -106.73086)])
        for s in earth_go_corridor(la, lo) + [{'sleep': 30}, {'do': 'lua', 'code': _AUDIT, 'timeout': 30,
                                                                'save': f'audit_h{k}'},
                                              {'do': 'screenshot', 'name': f'audit_h{k}'}]],
}


# Owner 2026-12-03: "I've noticed huge lag spikes when first loading in a highway, these should load in gentler and
# without stuttering". Every other suite turns perf on after the pool is spawned and the LOD 0 models are loaded, so
# none saw this. Frame times from the moment the player exists: the map start, the first corridor, the pool spawn and
# the first LOD 0 / LOD 1 models (phase 'first'), then a jump to another motorway (the I-40 data is not cached:
# 'second'), sitting still both times, then 60 s of driving.
def first_load_steps(old=False):
    # old: the loading as it was before (pool spawned while driving, LOD objects all in one frame), for the comparison
    was = [{'do': 'config', 'v': {'newObjectsPerFrame': 100000}, 't': {'poolCover': False}}] if old else []
    return COMMON_SETUP + was + [
        {'do': 'lua', 'code': LOAD_LEVEL % LEVEL_EARTH, 'timeout': 60},
        {'wait': 'player', 'timeout': 600},
        {'do': 'perf', 'on': True}, {'mark': 'start'},
        {'do': 'config', **_PLAYER},
        {'do': 'setTime', 'hour': 17.0, 'play': False},
        {'mark': 'first'},
        {'do': 'lua', 'code': EARTH_GO % (I405_BUSY_US['lat'], I405_BUSY_US['lon']), 'timeout': 30},
        {'sleep': 8},
        {'poll': EARTH_HERE % (I405_BUSY_US['lat'], I405_BUSY_US['lon']), 'every': 3, 'max_s': 120, 'save': 'earth_here'},
        {'wait': 'corridor', 'timeout': 300},
        {'poll': _WARM_DONE, 'every': 3, 'max_s': 120, 'save': 'warm'},
        {'sleep': 10},
        {'mark': 'second'},
        {'do': 'lua', 'code': EARTH_GO % (I40_ABQ['lat'], I40_ABQ['lon']), 'timeout': 30},
        {'sleep': 8},
        {'poll': EARTH_HERE % (I40_ABQ['lat'], I40_ABQ['lon']), 'every': 3, 'max_s': 120, 'save': 'earth_here2'},
        {'wait': 'corridor', 'timeout': 300},
        {'sleep': 20},
        {'do': 'teleport', 's': 'here', 'shoulder': True},
        {'mark': 'drive'},
        {'do': 'autopilot', 'on': True, 'speed_kmh': 105, 'launch': True},
        {'sleep': 60},
        {'do': 'autopilot', 'on': False}, {'mark': 'end'}, {'do': 'perf', 'on': False},
    ]


SUITES['first-load'] = {'earth': True, 'steps': first_load_steps()}
SUITES['first-load-old'] = {'earth': True, 'steps': first_load_steps(old=True)}


# Owner 2026-12-03 approved bug classes for the afternoon hunt: the player and the game doing awkward things in the
# middle of a drive. After each event, hop samples (hop_probe.lua: drawn counts, pool states, Lua errors per module,
# heap). A bug shows as errors > 0, a pool state stuck ('lost', fewer bound than before for good), soft 0 / lod0 0
# for the rest of the drive, a heap that keeps growing, or stale cars (> 5 km).
_CHAOS = {
    'reset': "local v = be:getPlayerVehicle(0); v:queueLuaCommand('obj:requestReset(RESET_PHYSICS)'); return true",
    'pause_on': "simTimeAuthority.pause(true); return true",
    'pause_off': "simTimeAuthority.pause(false); return true",
    'slow_on': "simTimeAuthority.set(0.25); return true",
    'slow_off': "simTimeAuthority.set(1); return true",
    # a 1.5 s stall in GE Lua (a hitch as from a big load)
    'hitch': "local t = os.clock(); while os.clock() - t < 1.5 do end; return true",
    # the game's own traffic spawned while ours runs (the mod's takeover adopts them into our pool: expected). The
    # step records the counts; the cars are deleted by id afterwards, which also exercises real.vehicleDestroyed
    'game_traffic': "rawset(_G, '__hwtObjs0', be:getObjectCount()); if gameplay_traffic and gameplay_traffic.setupTraffic "
                    "then gameplay_traffic.setupTraffic(4) return { objs = be:getObjectCount() } end return false",
    'game_traffic_off': "local real = package.loaded['hwTraffic/real']; local n, gt = 0, {}; "
                        "if gameplay_traffic and gameplay_traffic.getTrafficList then "
                        "for _, id in ipairs(gameplay_traffic.getTrafficList() or {}) do gt[id] = true end end "
                        "local fleet = package.loaded['hwTraffic/fleet']; local ours = {}; "
                        "for _, it in ipairs(fleet and fleet.items or {}) do if it.vid then ours[it.vid] = true end "
                        "if it.trailerVid then ours[it.trailerVid] = true end end "
                        "for _, e in ipairs(real and real.pool or {}) do if not ours[e.vid] then gt[e.vid] = true end end "
                        "local me = be:getPlayerVehicleID(0); for id in pairs(gt) do local o = be:getObjectByID(id); "
                        "if o and id ~= me then o:delete(); n = n + 1 end end "
                        "return { deleted = n, objs0 = rawget(_G, '__hwtObjs0'), objs = be:getObjectCount() }",
    # switch to another car beside the road and back (the old one held by its brakes meanwhile)
    'switch': "local p = be:getPlayerVehicle(0); local pos, d = p:getPosition(), p:getDirectionVector(); "
              "rawset(_G, '__hwtOld', p:getId()); local side = vec3(d.y, -d.x, 0):normalized() * 6; "
              "local v = core_vehicles.spawnNewVehicle('pickup', { pos = pos + side + vec3(0, 0, 0.5), "
              "rot = quatFromDir(vec3(d.x, d.y, 0)), autoEnterVehicle = true }); "
              "rawset(_G, '__hwtNew', v and v:getId()); return rawget(_G, '__hwtNew') or false",
    'switch_back': "local o = be:getObjectByID(rawget(_G, '__hwtOld') or -1); if o then be:enterVehicle(0, o) end; "
                   "local n = be:getObjectByID(rawget(_G, '__hwtNew') or -1); if n then n:delete() end; return o ~= nil",
    # free camera 2 km up the road, then back to the camera it was
    'freecam': "rawset(_G, '__hwtCam', core_camera.getActiveCamName(0)); core_camera.setByName(0, 'free'); "
               "local p = be:getPlayerVehicle(0):getPosition(); "
               "core_camera.setPosition(0, p + vec3(1400, 1400, 60)); return rawget(_G, '__hwtCam') or true",
    'freecam_off': "core_camera.setByName(0, rawget(_G, '__hwtCam') or 'orbit'); return true",
    # autopilot.stop only lets go of the inputs: hold the car where it is (and let go again before driving on)
    'park': "be:getPlayerVehicle(0):queueLuaCommand(\"input.event('brake', 1, 2) input.event('parkingbrake', 1, 2)\"); "
            "return true",
    'unpark': "be:getPlayerVehicle(0):queueLuaCommand(\"input.event('brake', 0, 2) input.event('parkingbrake', 0, 2)\"); "
              "return true",
}


def chaos(event, tag, n=5, every=3, code=None):
    # a sample at once (a hitch or a reset shows in the first second), then n every `every` s
    return [{'mark': tag}, {'do': 'lua', 'code': code or _CHAOS[event], 'timeout': 30, 'save': f'ev_{tag}'},
            {'do': 'lua', 'code': _HOP, 'timeout': 30, 'save': f'hop_{tag}_now'}] + hop_samples(tag, n, every)


def chaos_steps():
    steps = [{'do': 'lua', 'code': _HOP, 'timeout': 30, 'save': 'hop_base'},
             {'do': 'freeze', 'on': False}, {'do': 'perf', 'on': True}, {'mark': 'drive'},
             {'do': 'autopilot', 'on': True, 'speed_kmh': 105, 'launch': True},
             {'sleep': 20}]
    steps += hop_samples('drive', 3, 5)
    steps += chaos('reset', 'reset')
    steps += chaos('pause_on', 'pause', n=3) + chaos('pause_off', 'unpause')
    steps += chaos('slow_on', 'slow', n=4, every=6) + chaos('slow_off', 'fast')
    steps += chaos('hitch', 'hitch', n=3)
    steps += chaos('game_traffic', 'gametraffic', n=6, every=5) + chaos('game_traffic_off', 'gametraffic_off', n=3)
    # the shoulder: the autopilot follows the car ahead in a lane and would never reach 230
    steps += [{'do': 'autopilot', 'on': True, 'speed_kmh': 230, 'launch': False, 'shoulder': 'right'}]
    steps += hop_samples('fast230', 8, 5)
    steps += [{'do': 'autopilot', 'on': True, 'speed_kmh': 105, 'launch': False}] + hop_samples('back105', 4, 5)
    steps += [{'do': 'autopilot', 'on': False}] + chaos('park', 'parked_in_lane', n=6, every=5)
    steps += chaos('switch', 'switch', n=5, every=4) + chaos('switch_back', 'switch_back', n=5, every=4)
    steps += chaos('freecam', 'freecam', n=5) + chaos('freecam_off', 'freecam_off', n=4)
    steps += [{'do': 'lua', 'code': _CHAOS['unpark'], 'timeout': 30},
              {'do': 'autopilot', 'on': True, 'speed_kmh': 105, 'launch': False}] + hop_samples('end', 6, 5)
    return steps + [{'do': 'autopilot', 'on': False}, {'mark': 'end'}, {'do': 'perf', 'on': False}]


# last in a batch: a step that fails half way can leave the game paused, slowed or in the free camera
SUITES['chaos-i405'] = {
    'earth': True,
    'steps': earth_start(**I405_BUSY_US) + [{'do': 'config', **_PLAYER}] + _WARM + chaos_steps(),
}


# Long session (approved bug class, 2026-12-03): memory, object and vehicle counts over 20 minutes of driving at
# midday (corridor moves every km). The Lua heap is read without a collection while driving (a full collection would
# be a hitch of its own); one at the start and one at the end give the size kept. A leak shows as a kept size that
# grows, objects (LOD 0 + LOD 1 statics) or vehicles that keep growing, or a pool that shrinks.
_GC = "collectgarbage('collect'); return { kb = math.floor(collectgarbage('count')), objs = be:getObjectCount() }"


def long_steps(minutes=20, every=30):
    steps = [{'do': 'lua', 'code': _GC, 'timeout': 30, 'save': 'gc_start'},
             {'do': 'freeze', 'on': False}, {'do': 'perf', 'on': True}, {'mark': 'drive'},
             {'do': 'autopilot', 'on': True, 'speed_kmh': 105, 'launch': True}]
    steps += hop_samples('long', int(minutes * 60 // every), every)
    return steps + [{'do': 'autopilot', 'on': False}, {'mark': 'end'}, {'do': 'perf', 'on': False},
                    {'sleep': 5}, {'do': 'lua', 'code': _GC, 'timeout': 30, 'save': 'gc_end'}]


SUITES['long-i405'] = {
    'earth': True,
    'steps': earth_start(**dict(I405_BUSY_US, hour=12.5)) + [{'do': 'config', **_PLAYER}] + _WARM + long_steps(),
}


# Game traffic off the highways (PR #26, owner 2026-12-03: "test beamng traffic on surface streets too. I'm worried it
# might also randomly spawn on the highways our mod is controlling"). I-405 at the 17:00 peak: drive in lane, then
# stop on the shoulder, then Bellevue downtown streets (NE 8th St, 600 m off I-405), then beside the NE 8th St
# interchange (on-ramps), then back on I-405. world_probe.lua every 5 s: game cars on our carriageways, our soft
# bodies + the game's active cars against the 10-car cap, the game's traffic state.
_WORLD = open(os.path.join(os.path.dirname(os.path.abspath(__file__)), 'world_probe.lua'), encoding='utf-8').read()


def world_samples(tag, n, every=5):
    return [s for k in range(n) for s in ({'sleep': every}, {'do': 'lua', 'code': _WORLD, 'timeout': 30,
                                                                'save': f'world_{tag}_{k:02d}'})]


def world_steps():
    steps = [{'do': 'lua', 'code': _WORLD, 'timeout': 30, 'save': 'world_start'},
             {'do': 'freeze', 'on': False}, {'do': 'perf', 'on': True}, {'mark': 'drive'},
             {'do': 'autopilot', 'on': True, 'speed_kmh': 100, 'launch': True}]
    steps += world_samples('drive', 24)
    steps += [{'do': 'autopilot', 'on': False}, {'mark': 'stop'}] + world_samples('stop', 12)
    for tag, (lat, lon) in (('downtown', (47.617240, -122.200830)), ('ramps', (47.617300, -122.190600)),
                            ('back', (47.632023, -122.188205))):
        steps += [{'mark': tag}, {'do': 'lua', 'code': EARTH_GO % (lat, lon), 'timeout': 30}] + world_samples(tag, 24)
    return steps + [{'mark': 'end'}, {'do': 'perf', 'on': False}]


SUITES['world-traffic'] = {
    'earth': True,
    'steps': earth_start(**I405_BUSY_US) + [{'do': 'config', **_PLAYER}] + _WARM + world_steps(),
}


# Stall at midday (long-i405 2026-12-03: the queue round the player stood for 18 minutes at 12:30, not a pause). The
# same start, drive 2 min, then the stall probe every 15 s for 4 min (cars ahead per lane, blocks, macro cells).
_STALL = open(os.path.join(os.path.dirname(os.path.abspath(__file__)), 'stall_probe.lua'), encoding='utf-8').read()
SUITES['stall-i405'] = {
    'earth': True,
    'steps': earth_start(**dict(I405_BUSY_US, hour=12.5)) + [{'do': 'config', **_PLAYER}] + _WARM + [
        {'do': 'lua', 'code': _STALL, 'timeout': 30, 'save': 'stall_start'},
        {'do': 'freeze', 'on': False}, {'do': 'perf', 'on': True}, {'mark': 'drive'},
        {'do': 'autopilot', 'on': True, 'speed_kmh': 105, 'launch': True}]
    + [s for k in range(24) for s in ({'sleep': 15}, {'do': 'lua', 'code': _STALL, 'timeout': 30, 'save': f'stall_{k:02d}'},
                                       {'do': 'lua', 'code': _HOP, 'timeout': 30, 'save': f'hop_stall_{k:02d}'})]
    + [{'do': 'autopilot', 'on': False}, {'mark': 'end'}, {'do': 'perf', 'on': False}],
}


# LOD cycle (Aidan, 2026-12-03: "run cars through all their different LOD states including soft body to find out the
# weaknesses in the LOD shifting system"). tools/harness/lod_trace.lua watches every car within 450 m each frame:
# which look draws it (soft body, LOD 0, LOD 1 from LOD 0, LOD 1, LOD 2), and the jump, height step and heading step
# of the look against the model car at each change, blinks (drawn by nothing inside LOD 1 range), doubles (a solid
# ghost beside the new look) and flaps (A -> B -> A within 1 s). The drive goes through every speed the tiers see:
# cruise, a crawl, parked in the lane (traffic passes through all LODs), 230 km/h on the shoulder, and the free
# camera 2 km away (everything drops to LOD 2) and back (everything comes up at once).
_LODT = open(os.path.join(os.path.dirname(os.path.abspath(__file__)), 'lod_trace.lua'), encoding='utf-8').read()
_LODS = "return __hwtLodSummary and __hwtLodSummary() or 'no trace'"


def lod_cycle_steps(tag=''):
    lt = lambda name: {'do': 'lua', 'code': _LODS, 'timeout': 30, 'save': f'lod{tag}_{name}'}
    return [{'do': 'lua', 'code': _LODT, 'timeout': 30, 'save': f'lod{tag}_install'},
            {'do': 'freeze', 'on': False}, {'do': 'perf', 'on': True}, {'mark': f'lodcycle{tag}'},
            {'do': 'autopilot', 'on': True, 'speed_kmh': 105, 'launch': True}, {'sleep': 60}, lt('cruise'),
            {'do': 'autopilot', 'on': True, 'speed_kmh': 40, 'launch': False}, {'sleep': 40}, lt('crawl'),
            {'do': 'autopilot', 'on': False}, {'do': 'lua', 'code': _CHAOS['park'], 'timeout': 30},
            {'sleep': 45}, lt('parked'),
            {'do': 'lua', 'code': _CHAOS['unpark'], 'timeout': 30},
            {'do': 'autopilot', 'on': True, 'speed_kmh': 230, 'launch': False, 'shoulder': 'right'}, {'sleep': 35},
            lt('fast'),
            {'do': 'autopilot', 'on': True, 'speed_kmh': 105, 'launch': False}, {'sleep': 15},
            {'do': 'lua', 'code': _CHAOS['freecam'], 'timeout': 30}, {'sleep': 12},
            {'do': 'lua', 'code': _CHAOS['freecam_off'], 'timeout': 30}, {'sleep': 20}, lt('freecam'),
            {'do': 'autopilot', 'on': False}, {'mark': 'end'}, {'do': 'perf', 'on': False}]


SUITES['lod-cycle'] = {
    'earth': True,
    'steps': earth_start(**dict(I405_BUSY_US, hour=12.5)) + [{'do': 'config', **_PLAYER}] + _WARM + lod_cycle_steps(),
}


# Phase test (Aidan, 2026-12-03: "if I fly into oncoming at high speed i phase through cars", "the swap to softbody
# HAS to happen if a player is directly in bound"). I-405 midday: the car is put on the other carriageway against its
# traffic at 30 / 40 m/s, lanes 0-2, and rolls into it. phase_probe.lua counts model cars (no soft body) the player
# drives through.
_PHASE = open(os.path.join(os.path.dirname(os.path.abspath(__file__)), 'phase_probe.lua'), encoding='utf-8').read()


def phase_steps():
    steps = [{'do': 'lua', 'code': _PHASE % ('install', 0, 0, -0.2), 'timeout': 30, 'save': 'phase_install'},
             {'do': 'freeze', 'on': False}, {'mark': 'phase'},
             {'do': 'autopilot', 'on': True, 'speed_kmh': 105, 'launch': True}, {'sleep': 20}]
    for k, (lane, v) in enumerate([(0, 30), (1, 40), (2, 30), (1, 30), (0, 40), (2, 40)]):
        steps += [{'do': 'autopilot', 'on': False},
                  {'do': 'lua', 'code': _PHASE % ('launch', lane, v, 0), 'timeout': 30, 'save': f'phase_launch_{k}'},
                  {'sleep': 6}, {'do': 'lua', 'code': _PHASE % ('summary', 0, 0, 0), 'timeout': 30, 'save': f'phase_{k}'},
                  {'do': 'lua', 'code': _CHAOS['unpark'], 'timeout': 30},
                  {'do': 'autopilot', 'on': True, 'speed_kmh': 105, 'launch': True}, {'sleep': 12}]
    return steps + [{'do': 'autopilot', 'on': False}, {'mark': 'end'}]


SUITES['phase'] = {
    'earth': True,
    'steps': earth_start(**dict(I405_BUSY_US, hour=12.5)) + [{'do': 'config', **_PLAYER}] + _WARM + phase_steps(),
}


# Tunnels and bridges (Aidan, 2026-12-03: "please test all those points"). I-90 on the Lacey V. Murrow floating
# bridge (2 km over Lake Washington, then the Mount Baker tunnel west or the Mercer Island lids east, whichever
# carriageway the car is put on), then I-5 on the Ship Canal Bridge (the express lanes run on a lower deck under the
# main lanes: stacked carriageways). LOD trace + hop samples (far cars, ground) while driving; the recorder's sky /
# no-ground / bounce checks cover the near cars.
# Run 20261203_151748: started ON the bridge, Earth set the car down on the ground under its deck and the traffic
# followed it there. Now from Mercer Island (land), so the car drives onto the deck as a player would.
I90_BRIDGE = {'lat': 47.5880, 'lon': -122.2330, 's': 'here', 'cw': None, 'hour': 13.0, 'us': True}
I5_SHIPCANAL = (47.6480, -122.3215)


def structure_drive(tag, minutes=3):
    steps = [{'do': 'lua', 'code': _LODT, 'timeout': 30, 'save': f'lod_{tag}_install'},
             {'do': 'freeze', 'on': False}, {'do': 'perf', 'on': True}, {'mark': tag},
             {'do': 'autopilot', 'on': True, 'speed_kmh': 95, 'launch': True}]
    for k in range(int(minutes * 60 // 20)):
        steps += [{'sleep': 20}, {'do': 'lua', 'code': _HOP, 'timeout': 30, 'save': f'hop_{tag}_{k:02d}'},
                  {'do': 'screenshot', 'name': f'{tag}_{k:02d}'}]
    return steps + [{'do': 'lua', 'code': _LODS, 'timeout': 30, 'save': f'lod_{tag}'},
                    {'do': 'autopilot', 'on': False}, {'mark': f'{tag}_end'}, {'do': 'perf', 'on': False}]


SUITES['structures'] = {
    'earth': True,
    'steps': earth_start(**I90_BRIDGE) + [{'do': 'config', **_PLAYER}] + _WARM + structure_drive('i90bridge', 4)
    + earth_go_corridor(*I5_SHIPCANAL, hour=13.0) + [{'sleep': 10}] + structure_drive('i5stacked', 3),
}
# Bridge ramps (Aidan, 2026-12-03): I-405 through the I-90 interchange (flyover ramps and decks over I-405), from
# south of it northbound or north of it southbound; the recorder's bounce check covers model cars on the ramps.
# run 20261203_153152: no corridor loaded from inside the interchange (300 s). Now on I-405 south of it.
I405_I90 = {'lat': 47.5640, 'lon': -122.1870, 's': 'here', 'cw': None, 'hour': 13.0, 'us': True}
SUITES['bridge-ramps'] = {
    'earth': True,
    'steps': earth_start(**I405_I90) + [{'do': 'config', **_PLAYER}] + _WARM + structure_drive('ramps', 4),
}


# 2026-12-04 drive findings (Utah, owner's drive notes hwTraffic-drive-notes-2026-12-04.md): I-80 eastbound into Salt
# Lake City (the corridor loaded one carriageway: only oncoming traffic), and I-215 on the east bench (road heights
# 4-10 m off, swap-ins on the wrong level). Churn: tools/harness/churn_report.py runs/<run>
I80_SLC = {'lat': 40.76442, 'lon': -111.97132, 's': 'here', 'cw': None, 'hour': 8.0, 'us': True}
I215_EAST = {'lat': 40.65778, 'lon': -111.80698, 's': 'here', 'cw': None, 'hour': 8.0, 'us': True}
_LANES = open(os.path.join(os.path.dirname(os.path.abspath(__file__)), 'lane_probe.lua'), encoding='utf-8').read()
SUITES['drive-ut-i80'] = {
    'earth': True,
    'steps': earth_start(**I80_SLC) + [{'do': 'config', **_PLAYER}] + _WARM
    + [{'do': 'lua', 'code': _LANES, 'timeout': 30, 'save': 'lanes'}] + drive_steps(minutes=5),
}
SUITES['drive-i5-lanes'] = {
    'earth': True,
    'steps': earth_start(**I5_DOWNTOWN_US) + [{'do': 'config', **_PLAYER}] + _WARM + [{'sleep': 20}]
    + [{'do': 'lua', 'code': _LANES, 'timeout': 30, 'save': 'lanes'}] + drive_steps(minutes=6),
}
SUITES['drive-ut-i215'] = {
    'earth': True,
    'steps': earth_start(**I215_EAST) + [{'do': 'config', **_PLAYER}] + _WARM + drive_steps(minutes=5),
}

# Overnight 2026-12-04: long-i405 (12:30) stood still 20 minutes behind a queue that never moved. The same start,
# with tools/harness/stall_probe.lua (each soft body's lane, speed asked, IDM acceleration, leader) every 30 s.
_STALL = open(os.path.join(os.path.dirname(os.path.abspath(__file__)), 'stall_probe.lua'), encoding='utf-8').read()
SUITES['stall-i405'] = {
    'earth': True,
    'steps': earth_start(**dict(I405_BUSY_US, hour=12.5)) + [{'do': 'config', **_PLAYER}] + _WARM + [
        {'do': 'freeze', 'on': False}, {'mark': 'drive'},
        {'do': 'autopilot', 'on': True, 'speed_kmh': 105, 'launch': True}] +
        [s for k in range(8) for s in ({'sleep': 30}, {'do': 'lua', 'code': _STALL, 'timeout': 30, 'save': f'stall_{k:02d}'})] +
        [{'do': 'autopilot', 'on': False}, {'mark': 'end'}],
}


# Hard rule (Aidan, 2026-12-04): the player must NEVER touch a model car (anything that is not a soft body). Pass /
# fail: phase_probe with no padding (pad 0: any overlap of the player's box with a model car's box is a failure).
# The test car drives fast without following anyone (autopilot ram: it holds its lane at the set speed whatever is
# ahead), in lanes and on both shoulders, with the physics cap at 5 (Aidan: "even 10/5 is too many").
_RESET_PLAYER = ("local v = be:getPlayerVehicle(0); v:queueLuaCommand('obj:requestReset(RESET_PHYSICS)'); "
                 "return true")


def contact_steps(phase_s=35):
    if QUICK:
        phase_s = 30
    steps = [{'do': 'config', 'v': {'realSlots': 5}},
             {'do': 'lua', 'code': _PHASE % ('install', 0, 0, 0.0), 'timeout': 30, 'save': 'contact_install'},
             {'do': 'freeze', 'on': False}, {'mark': 'contact'}]
    plan = [('lane', 160), ('right', 150), ('lane', 200), ('left', 140), ('lane', 130)]
    for k, (how, kmh) in enumerate(plan):
        steps += [{'do': 'autopilot', 'on': False},
                  {'do': 'lua', 'code': _RESET_PLAYER, 'timeout': 30}, {'sleep': 1}]
        if how == 'lane':
            steps += [{'do': 'autopilot', 'on': True, 'speed_kmh': kmh, 'launch': True, 'ram': True}]
        else:
            steps += [{'do': 'teleport', 's': 'here', 'shoulder': True}, {'sleep': 1},
                      {'do': 'lua', 'code': _CHAOS['unpark'], 'timeout': 30},
                      {'do': 'autopilot', 'on': True, 'speed_kmh': kmh, 'shoulder': how}]
        steps += [{'sleep': phase_s},
                  {'do': 'lua', 'code': _PHASE % ('summary', 0, 0, 0), 'timeout': 30, 'save': f'contact_{k}'}]
    return steps + [{'do': 'autopilot', 'on': False}, {'mark': 'end'}]


SUITES['contact-i405'] = {
    'earth': True,
    'steps': earth_start(**I405_BUSY_US) + [{'do': 'config', **_PLAYER}] + _WARM + contact_steps(),
}
SUITES['contact-noon'] = {
    'earth': True,
    'steps': earth_start(**dict(I405_BUSY_US, hour=12.5)) + [{'do': 'config', **_PLAYER}] + _WARM + contact_steps(),
}


# LOD models jitter frame to frame (Aidan, 2026-12-04). jitter_probe.lua measures, every frame, how unevenly each
# LOD 0 / LOD 1 object within 80 m moves (world and relative to the player), while the test car drives with the flow.
# Phases: the shipped settings, then without the pixel skip (puppetPixelSkip 0), to tell the two causes apart.
_JITTER = open(os.path.join(os.path.dirname(os.path.abspath(__file__)), 'jitter_probe.lua'), encoding='utf-8').read()


def jitter_steps(phase_s=40):
    steps = [{'do': 'lua', 'code': _JITTER % 'install', 'timeout': 30, 'save': 'jitter_install'},
             {'do': 'freeze', 'on': False}, {'mark': 'jitter'},
             {'do': 'autopilot', 'on': True, 'speed_kmh': 105, 'launch': True}, {'sleep': 10}]
    for k, cfg in enumerate([{}, {'puppetPixelSkip': 0}]):
        if cfg:
            steps += [{'do': 'config', 'v': cfg}]
        steps += [{'do': 'lua', 'code': _JITTER % 'reset', 'timeout': 30}, {'sleep': phase_s},
                  {'do': 'lua', 'code': _JITTER % 'summary', 'timeout': 30, 'save': f'jitter_{k}'}]
    steps += [{'do': 'config', 'v': {'puppetPixelSkip': 0}},
              {'do': 'lua', 'code': _JITTER % 'trace', 'timeout': 30}, {'sleep': 10},
              {'do': 'lua', 'code': _JITTER % 'tracedump', 'timeout': 30, 'save': 'jitter_trace'}]
    return steps + [{'do': 'autopilot', 'on': False}, {'mark': 'end'}]


SUITES['jitter-i405'] = {
    'earth': True,
    'steps': earth_start(**dict(I405_BUSY_US, hour=12.5)) + [{'do': 'config', **_PLAYER}] + _WARM + jitter_steps(),
}


# Cars on the game's lanes (Aidan, 2026-12-04: "cars still don't line up with lanes"). lanecheck_probe.lua compares
# every drawn model car within 250 m with the nearest lane centre of the game's road graph (the AI's lanes), every 2 s
# while the test car drives with the flow. Pass: p95 under 0.5 m.
_LANECHECK = open(os.path.join(os.path.dirname(os.path.abspath(__file__)), 'lanecheck_probe.lua'),
                  encoding='utf-8').read()


def lanecheck_steps(n=25, every=2):
    steps = [{'do': 'lua', 'code': "rawset(_G, '__hwtLanes', nil) return true", 'timeout': 30},
             {'do': 'freeze', 'on': False}, {'mark': 'lanes'},
             {'do': 'autopilot', 'on': True, 'speed_kmh': 100, 'launch': True}, {'sleep': 8}]
    for _ in range(n):
        steps += [{'do': 'lua', 'code': _LANECHECK % 'sample', 'timeout': 30}, {'sleep': every}]
    return steps + [{'do': 'lua', 'code': _LANECHECK % 'summary', 'timeout': 30, 'save': 'lanecheck'},
                    {'do': 'autopilot', 'on': False}, {'mark': 'end'}]


SUITES['lanes-i405'] = {
    'earth': True,
    'steps': earth_start(**dict(I405_BUSY_US, hour=12.5)) + [{'do': 'config', **_PLAYER}] + _WARM + lanecheck_steps(),
}
SUITES['lanes-ut-i80'] = {
    'earth': True,
    'steps': earth_start(**I80_SLC) + [{'do': 'config', **_PLAYER}] + _WARM + lanecheck_steps(),
}
SUITES['lanes-i5'] = {
    'earth': True,
    'steps': earth_start(**I5_DOWNTOWN_US) + [{'do': 'config', **_PLAYER}] + _WARM + lanecheck_steps(),
}


# Diagnostic (2026-12-04): the game's road graph round I-80 SLC where our lanes do not line up
_EDGES = open(os.path.join(os.path.dirname(os.path.abspath(__file__)), 'edges_probe.lua'), encoding='utf-8').read()
SUITES['diag-ut-edges'] = {
    'earth': True,
    'steps': earth_start(**dict(I80_SLC, s=4300, cw='B')) + [{'sleep': 60},
        {'do': 'lua', 'code': _EDGES % ('B', 3950, 4650, 50), 'timeout': 60, 'save': 'edges_b'},
        {'do': 'freeze', 'on': False}, {'do': 'autopilot', 'on': True, 'speed_kmh': 60, 'launch': True}, {'sleep': 15},
        {'do': 'lua', 'code': _EDGES % ('B', 3950, 4650, 50), 'timeout': 60, 'save': 'edges_b_drive'},
        {'do': 'autopilot', 'on': False},
        {'do': 'teleport', 's': 5450, 'cw': 'A', 'shoulder': True}, {'sleep': 20},
        {'do': 'lua', 'code': _EDGES % ('A', 5250, 5700, 25), 'timeout': 60, 'save': 'edges_a'},
        {'do': 'lua', 'code': _EDGES % ('B', 5250, 5400, 25), 'timeout': 60, 'save': 'edges_b2'}],
}

SUITES['diag-i405-edges'] = {
    'earth': True,
    'steps': earth_start(**dict(I405_BUSY_US, hour=12.5, s=15230, cw='B')) + [{'sleep': 5},
        {'do': 'freeze', 'on': False}, {'do': 'autopilot', 'on': True, 'speed_kmh': 50, 'launch': True}, {'sleep': 20},
        {'do': 'lua', 'code': _EDGES % ('B', 15100, 15400, 10), 'timeout': 60, 'save': 'edges_b'},
        {'do': 'autopilot', 'on': False},
        {'do': 'teleport', 's': 5150, 'cw': 'A', 'shoulder': True},
        {'do': 'freeze', 'on': False}, {'do': 'autopilot', 'on': True, 'speed_kmh': 50, 'launch': True}, {'sleep': 15},
        {'do': 'lua', 'code': _EDGES % ('A', 5150, 5400, 10), 'timeout': 60, 'save': 'edges_a'},
        {'do': 'autopilot', 'on': False}],
}


# Contact stress v2 (Aidan, 2026-12-04: "more intensive tests that see if the player ever hits an LOD car ... do
# anything you can to break this"; "try other highways ... rural, urban, as many locations as you can").
# contact_probe.lua tests what is drawn (puppets, LOD 0/1 near models, ghosts, impostor boxes) against the player's
# OOBB every frame, swept over one frame of lag. Each location: lane ram 200 km/h, both shoulders 160, weaving shoulder
# to shoulder, swerves from the shoulder into the lanes (with 1.5 s hitches), two wrong-way launches, a teleport into a
# lane 700 m ahead. Physics cap 5. One game, many places (earth_go_corridor).
_CONTACT = open(os.path.join(os.path.dirname(os.path.abspath(__file__)), 'contact_probe.lua'), encoding='utf-8').read()
I90_VANTAGE_R = dict(I90_VANTAGE, hour=16.5)
I40_ABQ_R = dict(I40_ABQ, hour=17.0)


def contact2_steps(tag, phase_s=25):
    if QUICK:
        phase_s = 20

    def reset():
        return [{'do': 'autopilot', 'on': False}, {'do': 'lua', 'code': _RESET_PLAYER, 'timeout': 30}, {'sleep': 1}]

    def shoulder_park():
        return [{'do': 'teleport', 's': 'here', 'shoulder': True}, {'sleep': 1},
                {'do': 'lua', 'code': _CHAOS['unpark'], 'timeout': 30}]
    def ph(name):     # a summary so far (saved) and the next phase's name on its failures
        return [{'do': 'lua', 'code': _CONTACT % ('phase:' + name), 'timeout': 30, 'save': f'c2_{tag}_before_{name}'}]
    s = [{'do': 'config', 'v': {'realSlots': 5}},
         {'do': 'lua', 'code': _CONTACT % 'install', 'timeout': 30, 'save': f'c2_{tag}_install'},
         {'do': 'freeze', 'on': False}, {'mark': f'contact2_{tag}'}, {'sleep': 1}]
    s += ph('ram200') + reset() + [{'do': 'autopilot', 'on': True, 'speed_kmh': 200, 'launch': True, 'ram': True}, {'sleep': phase_s}]
    s += ph('shoulderR160') + reset() + shoulder_park() + [{'do': 'autopilot', 'on': True, 'speed_kmh': 160, 'shoulder': 'right'}, {'sleep': phase_s}]
    s += ph('shoulderL160') + reset() + shoulder_park() + [{'do': 'autopilot', 'on': True, 'speed_kmh': 160, 'shoulder': 'left'}, {'sleep': phase_s}]
    s += ph('weave130') + reset() + [{'do': 'autopilot', 'on': True, 'speed_kmh': 130, 'launch': True, 'chaos': 'weave'}, {'sleep': phase_s}]
    s += ph('swerve140hitch') + reset() + shoulder_park() + [{'do': 'autopilot', 'on': True, 'speed_kmh': 140, 'chaos': 'swerve'},
                                      {'sleep': 8}, {'do': 'lua', 'code': _CHAOS['hitch'], 'timeout': 30},
                                      {'sleep': 8}, {'do': 'lua', 'code': _CHAOS['hitch'], 'timeout': 30}, {'sleep': 8}]
    for lane, kmh in ((1, 120.0), (0, 160.0)):
        s += ph(f'wrongway{lane}') + reset() + [{'do': 'lua', 'code': _PHASE % ('launch', lane, kmh / 3.6, 0.0), 'timeout': 30,
                         'save': f'c2_{tag}_wrongway_{lane}'}, {'sleep': 8}]
    s += ph('teleport700') + reset() + [{'do': 'teleport', 's': 'here', 'ahead': 700, 'lane': 1, 'save': f'c2_{tag}_tp'}, {'sleep': 0.5},
                    {'do': 'autopilot', 'on': True, 'speed_kmh': 140, 'launch': False, 'chaos': 'swerve'}, {'sleep': 15}]
    return s + [{'do': 'autopilot', 'on': False},
                {'do': 'lua', 'code': _CONTACT % 'reset', 'timeout': 30, 'save': f'c2_{tag}'}, {'mark': f'end_{tag}'}]


_C2_PLACES = [('i405', I405_BUSY_US), ('i90rural', I90_VANTAGE_R), ('i80slc', I80_SLC), ('i5dt', I5_DOWNTOWN_US),
              ('i40abq', I40_ABQ_R), ('i40hill', I40_HILL)]


def contact_tour(places):
    first_tag, first = places[0]
    steps = earth_start(**first) + [{'do': 'config', **_PLAYER}] + _WARM + contact2_steps(first_tag)
    for tag, p in places[1:]:
        steps += [{'do': 'freeze', 'on': True}] + earth_go_corridor(p['lat'], p['lon'], p.get('hour')) + _WARM \
            + contact2_steps(tag)
    return steps


SUITES['contact2-i405'] = {'earth': True, 'steps': contact_tour(_C2_PLACES[:1])}
SUITES['contact2-tour'] = {'earth': True, 'steps': contact_tour(_C2_PLACES)}
SUITES['contact2-tour-a'] = {'earth': True, 'steps': contact_tour(_C2_PLACES[:3])}
SUITES['contact2-tour-b'] = {'earth': True, 'steps': contact_tour(_C2_PLACES[3:])}


# Diagnostic (2026-12-04, ramp lanes): Earth's road graph at our ramp zones (tools/harness/ramp_probe.lua), on I-405
# and I-80 SLC, sampled while driving past several ramps
_RAMPS = open(os.path.join(os.path.dirname(os.path.abspath(__file__)), 'ramp_probe.lua'), encoding='utf-8').read()


def _ramp_drive(tag, n=6, every=20):
    steps = [{'do': 'freeze', 'on': False}, {'do': 'autopilot', 'on': True, 'speed_kmh': 90, 'launch': True},
             {'sleep': 5}]
    for k in range(n):
        steps += [{'do': 'lua', 'code': _RAMPS, 'timeout': 90, 'save': f'ramps_{tag}_{k}'}, {'sleep': every}]
    return steps + [{'do': 'autopilot', 'on': False}]


SUITES['diag-ramps-i405'] = {
    'earth': True,
    'steps': earth_start(**dict(I405_BUSY_US, hour=12.5)) + [{'do': 'config', **_PLAYER}] + _WARM + _ramp_drive('i405'),
}
SUITES['diag-ramps-ut-i80'] = {
    'earth': True,
    'steps': earth_start(**I80_SLC) + [{'do': 'config', **_PLAYER}] + _WARM + _ramp_drive('i80'),
}
