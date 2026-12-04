-- KNOWN-BUG PROBE (python tools/run_tests.py --known). Player on the hard shoulder, faster than a stopped queue
-- faster than traffic in the shoulder, either oncoming or opposing"). Offline probe of what the model and the tiers do
-- when the pinned player passes a queue it is not part of.
--   same way:  the player's lateral offset is past the outer lane line, so micro.pin clamps it INTO lane 0 and
--              micro.separate pushes every model car it overlaps along the lane (cars jump; a snowplough ahead)
--   wrong way: micro.pin clamps the speed to 0, so the model sees a stopped car in lane 0 sweeping backwards
-- The asserts are the behaviour we want; they are expected to FAIL on 0.9.2-test (they document the bug).
local config = require('hwTraffic/config')
local corridor = require('hwTraffic/corridor')
local model = require('hwTraffic/model')
local micro = require('hwTraffic/micro')
local cars = require('hwTraffic/cars')
local tiers = require('hwTraffic/tiers')

local S = {}

local LANES = 3

local function setupQueue(seed)
  cars.resetIds()
  config.v.cell_m = 200
  local cw = T.straightCorridor(8000, LANES, {}, { demand = { aadt = 150000 } })
  local cor = corridor.new('test', 'test')
  corridor.add(cor, cw)
  local W = model.new(cor, { hour = 8, seed = seed or 11 })
  model.warmStart(W, 0.5)
  local ms = W.mic.test
  -- every lane closed at 4200 m: a stopped queue builds up behind it (a crash ahead)
  for l = 0, LANES - 1 do micro.addBlock(ms, l, 4200, 4210) end
  local env = { centre = { test = 3600 }, playerS = {} }
  for _ = 1, 5 * 60 * 5 do model.update(W, 0.2, env) end   -- 5 min: queue a few hundred metres long
  return W, ms
end

local function queueStats(ms, s0, s1)
  local n, slow = 0, 0
  for _, c in ipairs(ms.cars) do
    if not c.pinned and c.s > s0 and c.s < s1 then n = n + 1; if c.v < 3 then slow = slow + 1 end end
  end
  return n, slow
end

-- drive the pinned player along the shoulder; returns stats
local function pass(W, ms, opts)
  local player = cars.newPinned('player')
  micro.addPinned(ms, player)
  local w = config.v.laneWidth_m
  local shoulderLat = (LANES * w / 2 + 2.0) * (opts.side or 1)     -- 2 m past the outer lane line
  local vAlong = opts.v
  local s = opts.s0
  player.s, player.v, player.lane, player.lat = s, math.max(0, vAlong), 0, shoulderLat
  player.sPrev, player.latPrev = s, shoulderLat
  local Tt = tiers.new()
  local slots = config.v.realSlots
  local now, dt = 0, 1 / 30
  local jumps, maxJump, overlaps, worstOverlap = 0, 0, 0, 0
  local swaps, maxBubble = 0, 0
  local lanes = {}
  local before = ms.stats.separated or 0
  local env = { centre = { test = s }, playerS = { test = s }, playerCw = 'test' }
  local frames = math.floor(opts.seconds / dt)
  for _ = 1, frames do
    now = now + dt
    s = s + vAlong * dt
    micro.pin(ms, player, s, shoulderLat, vAlong, 0)
    lanes[player.lane] = (lanes[player.lane] or 0) + 1
    env.centre.test, env.playerS.test = s, s
    local prev = {}
    for _, c in ipairs(ms.cars) do if not c.pinned then prev[c] = c.s end end
    model.update(W, dt, env)
    for c, ps in pairs(prev) do
      local d = math.abs(c.s - ps)
      -- a 5 Hz model step moves a 15 m/s car 3 m: a jump is more than its own step (semis off, 0.9.3, freed the queue)
      if d > 3 and d > c.v / config.v.microHz + 1 and math.abs(c.s - s) < 60 then jumps = jumps + 1; if d > maxJump then maxJump = d end end
    end
    -- model cars inside each other (same lane, bumper overlap > 1 m)
    local by = micro.sortLanes(ms)
    for _, arr in pairs(by) do
      for i = 2, #arr do
        local g = arr[i].s - arr[i].len - arr[i - 1].s
        if not arr[i].pinned and not arr[i - 1].pinned and g < -1 then
          overlaps = overlaps + 1; if -g > worstOverlap then worstOverlap = -g end
        end
      end
    end
    local x, y, _, dx, dy = micro.pose(ms, player, 1)
    if vAlong < 0 then dx, dy = -dx, -dy end
    tiers.update(Tt, { now = now, cam = { x = x - dx * 6, y = y - dy * 6, z = 2, fx = dx, fy = dy, fz = 0, cosHalfFov = 0.5 },
      player = { car = player, cw = 'test', x = x, y = y, dx = dx, dy = dy, onCorridor = true, lat = shoulderLat,
        vs = vAlong, vl = 0 },
      lists = W.mic, freeSlots = slots - Tt.nReal,
      posOf = function(c) return micro.pose(ms, c, W.alpha) end })
    for _, c in ipairs(Tt.demote) do tiers.onDemoted(Tt, c, now); swaps = swaps + 1 end
    for _, c in ipairs(Tt.promote) do tiers.onPromoted(Tt, c, now); swaps = swaps + 1 end
    if Tt.nBubble > maxBubble then maxBubble = Tt.nBubble end
  end
  local waits = Tt.stats.bubbleWait
  micro.removeCar(ms, player)
  local laneStr = {}
  for l, n in pairs(lanes) do laneStr[#laneStr + 1] = string.format('lane %d: %d', l, n) end
  return { separated = (ms.stats.separated or 0) - before, jumps = jumps, maxJump = maxJump, overlaps = overlaps,
    worstOverlap = worstOverlap, swapsPerS = swaps / opts.seconds, maxBubble = maxBubble, waits = waits,
    misses = Tt.stats.misses, lanes = table.concat(laneStr, ', ') }
end

local function report(name, r)
  print(string.format('      %s: separated %d, car jumps >3 m near player %d (max %.1f m), overlapping model cars %d'
    .. ' (worst %.1f m), swaps %.1f/s, max bubble %d, bubble waits %d, misses %d, player model lane {%s}',
    name, r.separated, r.jumps, r.maxJump, r.overlaps, r.worstOverlap, r.swapsPerS, r.maxBubble, r.waits, r.misses, r.lanes))
end

-- the same queue with no player: how many overlaps / jumps the queue has by itself
local function control(W, ms, seconds, s0, v)
  local dt, s = 1 / 30, s0
  local jumps, overlaps = 0, 0
  local env = { centre = { test = s }, playerS = {} }
  for _ = 1, math.floor(seconds / dt) do
    s = s + v * dt
    env.centre.test = s
    local prev = {}
    for _, c in ipairs(ms.cars) do prev[c] = c.s end
    model.update(W, dt, env)
    for c, ps in pairs(prev) do if math.abs(c.s - ps) > 3 and math.abs(c.s - s) < 60 then jumps = jumps + 1 end end
    for _, arr in pairs(micro.sortLanes(ms)) do
      for i = 2, #arr do if arr[i].s - arr[i].len - arr[i - 1].s < -1 then overlaps = overlaps + 1 end end
    end
  end
  return jumps, overlaps
end

function S.control_queue_without_player()
  local W, ms = setupQueue()
  local j, o = control(W, ms, 35, 3000, 30)
  print(string.format('      control (no player, window moving at 30 m/s): jumps %d, overlapping model cars %d', j, o))
end

function S.shoulder_same_way_past_queue()
  local W, ms = setupQueue()
  local n, slow = queueStats(ms, 3000, 4200)
  print(string.format('      queue 3000-4200 m: %d cars, %d under 3 m/s', n, slow))
  local r = pass(W, ms, { s0 = 3000, v = 30, seconds = 35, side = 1 })
  report('right shoulder, 108 km/h', r)
  T.ok(r.jumps == 0, 'model cars jump along the lane beside the shoulder player: ' .. r.jumps)
  T.ok(r.swapsPerS < 4, string.format('soft-body swaps while passing a stopped queue on the shoulder: %.1f/s', r.swapsPerS))
end

function S.shoulder_wrong_way_past_queue()
  local W, ms = setupQueue()
  local r = pass(W, ms, { s0 = 4150, v = -25, seconds = 40, side = -1 })
  report('left shoulder against traffic, 90 km/h', r)
  T.ok(r.jumps == 0, 'model cars jump beside the wrong-way shoulder player: ' .. r.jumps)
  T.ok(r.overlaps == 0, 'model cars pushed into each other: ' .. r.overlaps)
end

return S
