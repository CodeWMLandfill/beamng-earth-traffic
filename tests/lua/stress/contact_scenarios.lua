-- Scenarios for contact_sim.lua: each tries a different way to drive into a model car. st = { s, lat, v, head,
-- reverse, world, teleported, resetNow } is the player's state on carriageway A (s along it, lat metres right of
-- travel); G.cw the carriageway, G.micro, G.rand.
local corridor = require('hwTraffic/corridor')
local Sc = {}

local function nLanes(G, s) return math.max(1, math.floor(corridor.lanesAt(G.cw, s) + 0.5)) end
local function laneLat(G, lane, s) return G.micro.laneLat(G.cw, lane, s) end
-- the outer edge of the lanes on one side (+1 right, -1 left) plus off metres
local function edgeLat(G, s, side, off)
  local n = nLanes(G, s)
  local a, b = laneLat(G, 0, s), laneLat(G, n - 1, s)
  local e = side > 0 and math.max(a, b) or math.min(a, b)
  return e + side * (1.75 + (off or 1.6))
end
local function approach(cur, want, rate, dt)
  if cur < want then return math.min(want, cur + rate * dt) end
  return math.max(want, cur - rate * dt)
end

local function lane(v, ln)
  return function(st, t, dt, G) st.v = v; st.head = 1; st.s = st.s + v * dt; st.lat = laneLat(G, ln or 1, st.s) end
end
local function shoulder(v, side, dir)
  return function(st, t, dt, G)
    st.v = v; st.head = dir or 1
    st.s = st.s + (dir or 1) * v * dt
    st.lat = approach(st.lat, edgeLat(G, st.s, side, 1.4), 3, dt)
  end
end

Sc.lane_160 = { player = lane(44.4) }
Sc.lane_250 = { player = lane(70) }
Sc.lane_330 = { player = lane(92) }
Sc.lane_0_200 = { player = lane(55, 0) }
Sc.shoulder_right_150 = { player = shoulder(42, 1) }
Sc.shoulder_left_150 = { player = shoulder(42, -1) }
Sc.shoulder_right_250 = { player = shoulder(70, 1) }
-- inside edge: half on the shoulder, half in the edge lane (the worst place: models in the edge lane pass a metre away)
Sc.shoulder_half_right = { player = function(st, t, dt, G)
  st.v = 45; st.head = 1; st.s = st.s + 45 * dt; st.lat = approach(st.lat, edgeLat(G, st.s, 1, 0.2), 3, dt) end }
Sc.wrongway_lane = { player = function(st, t, dt, G)
  st.v = 33; st.head = -1; st.s = st.s - 33 * dt; st.lat = laneLat(G, 1, st.s) end }
Sc.wrongway_lane_fast = { player = function(st, t, dt, G)
  st.v = 60; st.head = -1; st.s = st.s - 60 * dt; st.lat = laneLat(G, 0, st.s) end }
Sc.wrongway_shoulder = { player = shoulder(40, 1, -1) }
Sc.wrongway_weave = { player = function(st, t, dt, G)
  st.v = 35; st.head = -1; st.s = st.s - 35 * dt
  local n = nLanes(G, st.s)
  st.lat = approach(st.lat, laneLat(G, 0, st.s) + (laneLat(G, n - 1, st.s) - laneLat(G, 0, st.s)) * (0.5 + 0.5 * math.sin(t * 1.3)), 8, dt) end }
-- weaving across every lane and both shoulders, faster than traffic
Sc.weave = { player = function(st, t, dt, G)
  st.v = 40; st.head = 1; st.s = st.s + 40 * dt
  local l, r = edgeLat(G, st.s, -1, 1.0), edgeLat(G, st.s, 1, 1.0)
  -- (rate-limited: where the lane count changes the edges jump, and a jump is a teleport, not a weave)
  st.lat = approach(st.lat, (l + r) / 2 + (r - l) / 2 * math.sin(t * 2 * math.pi / 4), 9, dt) end }
-- (unrealistic: about 5 g sideways; kept as an upper bound)
Sc.weave_fast = { player = function(st, t, dt, G)
  st.v = 55; st.head = 1; st.s = st.s + 55 * dt
  local l, r = edgeLat(G, st.s, -1, 0.5), edgeLat(G, st.s, 1, 0.5)
  st.lat = approach(st.lat, (l + r) / 2 + (r - l) / 2 * math.sin(t * 2 * math.pi / 2.5), 14, dt) end }
-- on the shoulder, fast, with sudden swerves into the lanes (lateral 5-9 m/s, 0.4-1.5 s in, then back)
local function swerver(v, side)
  return function(st, t, dt, G)
    st.v = v; st.head = 1; st.s = st.s + v * dt
    st.sw = st.sw or { next = 1, until_ = -1 }
    local sw = st.sw
    if t >= sw.next and t > sw.until_ then
      sw.rate = 5 + 4 * G.rand(); sw.until_ = t + 0.4 + 1.1 * G.rand(); sw.next = sw.until_ + 1 + 2.5 * G.rand()
      sw.target = laneLat(G, math.floor(G.rand() * nLanes(G, st.s)), st.s)
    end
    local want = t < sw.until_ and sw.target or edgeLat(G, st.s, side, 1.4)
    st.lat = approach(st.lat, want, sw.rate or 5, dt)
  end
end
Sc.swerve_right = { player = swerver(42, 1) }
Sc.swerve_left = { player = swerver(42, -1) }
Sc.swerve_slow_traffic = { player = swerver(30, 1), tod = 0.22 }
-- stopped in a lane: traffic comes up from behind at speed (models must not drive into him)
Sc.parked_lane = { player = function(st, t, dt, G) st.v = 0; st.head = 1; st.lat = laneLat(G, 1, st.s) end }
Sc.parked_lane0 = { player = function(st, t, dt, G) st.v = 0; st.head = 1; st.lat = laneLat(G, 0, st.s) end }
-- hard stop from 30 m/s in lane, wait, go, stop...
Sc.brake_check = { player = function(st, t, dt, G)
  local phase = t % 8
  local want = phase < 4 and 30 or 0
  st.v = approach(st.v, want, phase < 4 and 3 or 9, dt); st.head = 1; st.s = st.s + st.v * dt
  st.lat = laneLat(G, 1, st.s) end }
-- reversing in a lane at 10 m/s (traffic behind closes at 40 m/s)
Sc.reverse_lane = { player = function(st, t, dt, G)
  st.v = 10; st.head = 1; st.reverse = true; st.s = st.s - 10 * dt; st.lat = laneLat(G, 1, st.s) end }
Sc.reverse_weave = { player = function(st, t, dt, G)
  st.v = 8; st.head = 1; st.reverse = true; st.s = st.s - 8 * dt
  st.lat = laneLat(G, 1, st.s) + 3.5 * math.sin(t * 0.9) end }
-- cutting across the median and both carriageways sideways
Sc.cross_median = { player = function(st, t, dt, G)
  st.v = 25; st.head = 1
  local k = (t % 10) / 10
  st.s = st.s + 15 * dt
  local a, b = edgeLat(G, st.s, 1, 1), -32
  local u = k < 0.5 and k * 2 or (1 - k) * 2
  st.lat = a + (b - a) * u end }
-- teleports into traffic (and a reset: the car stops where it is)
local function teleporter(step, every)
  return function(st, t, dt, G)
    st.v = 30; st.head = 1
    st.tp = st.tp or every
    if t >= st.tp then
      st.tp = t + every
      -- alternate direction so the jumps stay inside the corridor (no clamping to one end)
      st.k = (st.k or 0) + 1
      local js = step * (G.rand() < 0.5 and 1 or 1.5) * ((st.k % 2 == 0) and -1 or 1)
      st.s = math.max(300, math.min(G.cw.line.length - 300, st.s + js))
      st.lat = laneLat(G, math.floor(G.rand() * nLanes(G, st.s)), st.s)
      st.teleported = true; st.resetNow = true; st.stopUntil = t + 1.5
    end
    if st.stopUntil and t < st.stopUntil then st.v = 0 end
    st.s = st.s + st.v * dt
  end
end
Sc.teleport_ahead = { player = teleporter(1200, 7), seconds = 60 }
Sc.teleport_back = { player = teleporter(-900, 7), seconds = 60 }
Sc.teleport_near = { player = teleporter(150, 4), seconds = 60 }
-- hitches and low frame rates
Sc.hitch_lane = { player = lane(50), hitch = { p = 0.04, min = 0.1, max = 0.5 } }
Sc.hitch_swerve = { player = swerver(42, 1), hitch = { p = 0.04, min = 0.1, max = 0.5 } }
Sc.fps20_swerve = { player = swerver(42, 1), fps = 20 }
Sc.fps15_weave = { player = Sc.weave.player, fps = 15, dtJitter = 0.6 }
-- slow binds (the game's reset taking 10-40 frames)
Sc.slowbind_swerve = { player = swerver(42, 1), resetDelay = 30 }
Sc.slowbind_weave = { player = Sc.weave.player, resetDelay = 15 }
Sc.slowbind_wrongway = { player = Sc.wrongway_lane.player, resetDelay = 25 }
-- every slot busy: a physics cap of 1-3 in rush-hour traffic
Sc.slots1_weave = { player = Sc.weave.player, slots = 1, tod = 0.22 }
Sc.slots2_swerve = { player = swerver(35, 1), slots = 2, tod = 0.22 }
Sc.slots3_wrongway = { player = Sc.wrongway_weave.player, slots = 3, tod = 0.22 }
Sc.slots2_parked = { player = Sc.parked_lane.player, slots = 2, tod = 0.22 }
Sc.slots1_reverse = { player = Sc.reverse_weave.player, slots = 1, tod = 0.22 }
-- lane counts change along the road (Earth: 4 -> 2 -> 5 lanes)
local function laneDrops(nodes)
  for i = -50, 150 do
    local n = nodes['nb' .. i]
    local y = i * 100
    n.radius = (y < 1500 and 7.3) or (y < 2600 and 3.7) or (y < 3500 and 5.5) or 9.1
  end
end
Sc.lanedrop_weave = { player = Sc.weave.player, graph = laneDrops, seconds = 60 }
Sc.lanedrop_shoulder = { player = shoulder(45, 1), graph = laneDrops, seconds = 60 }
Sc.lanedrop_swerve = { player = swerver(40, 1), graph = laneDrops, seconds = 60 }
-- the on-ramp: teleported (with a reset) to the ramp's start, down it at 30 m/s, then straight across all lanes
Sc.ramp_merge = { player = function(st, t, dt, G)
  st.v = 30; st.head = 1
  if not st.rp then st.rp = { x = 30, y = 1700, k = 0 }; st.teleported = true; st.resetNow = true end
  local rp = st.rp
  if rp.k == 0 then
    local tx, ty = 12, 1850
    if rp.y > 1845 then tx, ty = 0, 2000 end
    local dx, dy = tx - rp.x, ty - rp.y; local l = math.sqrt(dx * dx + dy * dy)
    rp.x, rp.y = rp.x + dx / l * 30 * dt, rp.y + dy / l * 30 * dt
    st.world = { x = rp.x, y = rp.y }
    if rp.y > 1990 then rp.k = 1 end
    local s, lat = G.geo.project(G.cw.line, rp.x, rp.y)
    st.s, st.lat = s, lat
  else
    -- across every lane to the far side at 4 m/s sideways, then hold
    st.world = nil; st.s = st.s + 30 * dt
    st.lat = approach(st.lat, edgeLat(G, st.s, -1, -0.4), 4, dt)
  end
end }
-- off-ramp diverge: from the left lane across everything onto the off-ramp at 35 m/s
Sc.offramp_dive = { player = function(st, t, dt, G)
  st.v = 35; st.head = 1
  if not st.op then st.op = true; st.s = 3500; st.lat = laneLat(G, 2, 3500); st.teleported = true; st.resetNow = true end
  st.s = st.s + 35 * dt
  if st.s > 3850 then st.lat = approach(st.lat, edgeLat(G, st.s, 1, 2.5), 4, dt) end
  if st.s > 4600 then st.s = 3500; st.lat = laneLat(G, 2, 3500); st.teleported = true; st.resetNow = true end
end }
-- under the bridge at y = 5050 (z-separated street): parked under it, nothing on the bridge may count
Sc.parked_under_bridge = { player = function(st, t, dt, G)
  if not st.ub then st.ub = true; st.s = 5050; st.lat = laneLat(G, 1, 5050); st.teleported = true; st.resetNow = true end
  st.v = 0; st.head = 1 end }
-- a teleport straight onto a drawn model car (finds the nearest model ahead and lands on it), with and without reset
local function ontoModel(reset)
  return function(st, t, dt, G)
    st.v = 25; st.head = 1
    st.tp = st.tp or 3
    if t >= st.tp then
      st.tp = t + 5
      local best
      for _, c in ipairs((G.main.S.W and G.main.S.W.mic.A and G.main.S.W.mic.A.cars) or {}) do
        if c.tier ~= 'real' and c.tier ~= 'player' and c.s > st.s + 300 and c.s < st.s + 1500 and (not best or c.s < best.s) then best = c end
      end
      if best then
        st.s, st.lat = best.s, best.lat or laneLat(G, best.lane or 0, best.s)
        st.teleported = true; st.resetNow = reset
      end
    end
    st.s = st.s + st.v * dt
  end
end
Sc.teleport_onto_model = { player = ontoModel(true), seconds = 50 }
Sc.teleport_onto_model_noreset = { player = ontoModel(false), seconds = 50 }
-- boxed in: rush hour, cap 1-2, matching traffic speed in the middle lane, then brake hard and swerve both ways
Sc.boxed_in_slots1 = { slots = 1, tod = 0.22, player = function(st, t, dt, G)
  local ph = t % 6
  st.head = 1
  st.v = approach(st.v, ph < 3 and 25 or 8, 8, dt); st.s = st.s + st.v * dt
  local m = laneLat(G, 1, st.s)
  st.lat = approach(st.lat, ph < 3 and m or m + 3.6 * math.sin(t * 2.2), 4, dt) end }
Sc.boxed_in_slots2 = { slots = 2, tod = 0.22, player = Sc.boxed_in_slots1.player }
-- pulling out of the shoulder from a stop into the lanes
Sc.pull_out = { player = function(st, t, dt, G)
  local ph = t % 10
  st.head = 1
  if ph < 4 then st.v = approach(st.v, 0, 8, dt); st.lat = approach(st.lat, edgeLat(G, st.s, 1, 1.4), 3, dt)
  else st.v = approach(st.v, 30, 3.5, dt); st.lat = approach(st.lat, laneLat(G, 0, st.s), 2.5, dt) end
  st.s = st.s + st.v * dt end }
-- crawling on the line between two lanes while traffic passes 0.3 m either side
Sc.straddle_crawl = { player = function(st, t, dt, G)
  st.v = 8; st.head = 1; st.s = st.s + 8 * dt
  st.lat = (laneLat(G, 0, st.s) + laneLat(G, 1, st.s)) / 2 end }
-- a bus-sized player (12 m)
Sc.bus_swerve = { player = swerver(30, 1), playerHalf = { 1.25, 6.0, 1.6 } }
-- a far orbit camera: impostors are drawn by distance from the camera (> 30 m)
local function farCam(E)
  core_camera.getPosition = function() local p = E.player.pos; return vec3(p.x - E.player.dir.x * 40, p.y - E.player.dir.y * 40, p.z + 25) end
end
Sc.farcam_weave = { player = Sc.weave.player, cam = farCam }
-- binds that land off (+-0.6 m), resets that take 1-60 frames or never land
Sc.messy_binds_swerve = { player = swerver(42, 1), poseNoise = 0.6, resetDelay = { 1, 60 }, resetDrop = 0.05 }
Sc.messy_binds_wrongway = { player = Sc.wrongway_weave.player, poseNoise = 0.6, resetDelay = { 1, 60 }, resetDrop = 0.05 }
Sc.fade_distance_weave = { player = Sc.weave.player, tcfg = { fadeStatic = 'distance' } }
-- slow motion (game time slower than real time) is left to the in-game runs

-- positive controls (must FAIL: they prove the oracle sees model cars): no physics cars at all
-- and no give-way (the last resort that hides a car he is about to touch)
local function noProtection()
  local tiers = require('hwTraffic/tiers')
  local config = require('hwTraffic/config')
  config.v.giveWay_s = -1
  tiers.touchingHim = function() return false end
  require('hwTraffic/contactguard').hits = function() return false end
end
Sc.control_noreal_weave = { player = Sc.weave.player, slots = 0, patch = noProtection }
Sc.control_noreal_wrongway = { player = Sc.wrongway_lane.player, slots = 0, patch = noProtection }

-- the order tools/stress_contact.py runs them in; --quick runs the first QUICK
Sc.ORDER = {
  'lane_160', 'shoulder_right_150', 'wrongway_lane', 'swerve_right', 'weave', 'parked_lane', 'reverse_lane',
  'teleport_ahead', 'slots2_swerve', 'hitch_swerve', 'slowbind_swerve', 'lanedrop_weave',
  'lane_250', 'lane_330', 'lane_0_200', 'shoulder_left_150', 'shoulder_right_250', 'shoulder_half_right',
  'wrongway_lane_fast', 'wrongway_shoulder', 'wrongway_weave', 'weave_fast', 'swerve_left', 'swerve_slow_traffic',
  'parked_lane0', 'brake_check', 'reverse_weave', 'cross_median', 'teleport_back', 'teleport_near', 'hitch_lane',
  'fps20_swerve', 'fps15_weave', 'slowbind_weave', 'slowbind_wrongway', 'slots1_weave', 'slots3_wrongway',
  'slots2_parked', 'slots1_reverse', 'lanedrop_shoulder', 'lanedrop_swerve', 'ramp_merge',
  'offramp_dive', 'parked_under_bridge', 'teleport_onto_model', 'teleport_onto_model_noreset', 'boxed_in_slots1',
  'boxed_in_slots2', 'pull_out', 'straddle_crawl', 'bus_swerve', 'farcam_weave', 'messy_binds_swerve',
  'messy_binds_wrongway', 'fade_distance_weave',
}
Sc.QUICK = 12
Sc.CONTROLS = { 'control_noreal_weave', 'control_noreal_wrongway' }
return Sc
