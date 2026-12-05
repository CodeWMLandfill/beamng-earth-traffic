-- Micro model + coupling: conservation across the window, no overlaps, ramps, lane blocks, density cap, tiers.
local config = require('hwTraffic/config')
local corridor = require('hwTraffic/corridor')
local model = require('hwTraffic/model')
local micro = require('hwTraffic/micro')
local cars = require('hwTraffic/cars')
local tiers = require('hwTraffic/tiers')

local S = {}

local function setup(opts)
  opts = opts or {}
  cars.resetIds()     -- car ids pick the mesh variant (length): without this a test depends on the ones before it
  config.v.cell_m = 200
  local cw = T.straightCorridor(opts.length or 8000, opts.lanes or 3, opts.ramps or {
    { s_m = 3000, kind = 'on', lanes = 1, length_m = 300 },
    { s_m = 4600, kind = 'off', lanes = 1, length_m = 250, split = 0.15 } },
    { demand = { aadt = opts.aadt or 150000 } })
  local cor = corridor.new('test', 'test')
  corridor.add(cor, cw)
  local W = model.new(cor, { hour = opts.hour or 8, seed = opts.seed or 11 })
  return W, cw
end

-- the test player drives like a model car (IDM in its lane) but is pinned, as the real player would be
local function drivePlayer(ms, player, dt)
  local by = micro.sortLanes(ms)
  local a = micro.accIn(ms, player, player.lane, player.s, player.v, by)
  player.sPrev = player.s
  local vn = math.max(0, player.v + a * dt)
  player.s = player.s + (player.v + vn) / 2 * dt
  player.v = vn
end

local function checkLanes(ms)
  local by = micro.sortLanes(ms)
  local worst, info = math.huge, ''
  for lane, arr in pairs(by) do
    for i = 2, #arr do
      local g = arr[i].s - arr[i].len - arr[i - 1].s
      if g < worst and not arr[i].pinned and not arr[i - 1].pinned then
        worst = g
        info = string.format('lane %d s %.1f (%s, lc %s) behind s %.1f (%s, lc %s)', lane, arr[i - 1].s, arr[i - 1].tier,
          tostring(arr[i - 1].lcT), arr[i].s, arr[i].tier, tostring(arr[i].lcT))
      end
    end
  end
  return worst, info
end

function S.window_conservation_and_flow()
  local W = setup()
  model.warmStart(W, 0.5)
  local player = cars.newPinned('player')
  local ms = W.mic.test
  micro.addPinned(ms, player)
  player.s, player.v, player.lane = 1000, 27, 1
  local removed = 0
  local env = { centre = { test = player.s }, playerS = { test = player.s }, playerCw = 'test',
    onRemove = function() removed = removed + 1 end }
  local worstGap, worstInfo = math.huge, nil
  for k = 1, 4 * 60 * 30 do              -- 4 min at 30 fps (player drives 6.5 km)
    local dt = 1 / 30
    drivePlayer(ms, player, dt)
    env.centre.test, env.playerS.test = player.s, player.s
    model.update(W, dt, env)
    if k % 30 == 0 then
      local g, info = checkLanes(ms)
      if g < worstGap then worstGap = g; worstInfo = info .. string.format(' t=%.1f', W.t) end
      local b = model.balance(W, 'test')
      if math.abs(b) > 3 then error(string.format('conservation broke at t=%.1f: %.2f', W.t, b)) end
    end
  end
  T.ok(worstGap > -1.5, 'cars overlap in a lane: worst gap ' .. worstGap .. ' ' .. tostring(worstInfo))
  T.ok(ms.stats.inserted > 100, 'cars entered the window: ' .. ms.stats.inserted)
  T.ok(ms.stats.spawned > 50, 'cars spawned from density: ' .. ms.stats.spawned)
  -- (> 40 before 0.6.0; the measured PeMS day shape puts ~20% less traffic in the 08:00 hour than the old one)
  T.ok(#ms.cars > 30, 'window holds cars: ' .. #ms.cars)
  print(string.format('      stats: %d cars, inserted %d rampIn %d exited %d left %d spawned %d returned %d lc %d fail %d'
    .. ' forced %d, worst gap %.2f, balance %.2f',
    #ms.cars, ms.stats.inserted, ms.stats.rampIn, ms.stats.exited, ms.stats.leftWindow, ms.stats.spawned,
    ms.stats.returned, ms.stats.lc, ms.stats.insertFail, ms.stats.forcedMerge, worstGap, model.balance(W, 'test')))
end

function S.ramps_merge_and_exit()
  local W = setup({ aadt = 120000, ramps = {
    { s_m = 3000, kind = 'on', lanes = 1, length_m = 300 },
    { s_m = 3700, kind = 'off', lanes = 1, length_m = 250, split = 0.15 } } })
  model.warmStart(W, 0.5)
  local env = { centre = { test = 3200 }, playerS = {} }
  for k = 1, 10 * 60 * 5 do model.update(W, 0.2, env) end
  local ms = W.mic.test
  T.ok(ms.stats.rampIn > 20, 'on-ramp cars entered: ' .. ms.stats.rampIn)
  T.ok(ms.stats.exited > 20, 'off-ramp cars left: ' .. ms.stats.exited)
  T.ok(ms.stats.forcedMerge <= ms.stats.rampIn * 0.2, 'most ramp cars merge on their own: forced ' .. ms.stats.forcedMerge)
  T.ok(math.abs(model.balance(W, 'test')) < 3, 'balance ' .. model.balance(W, 'test'))
end

function S.blocked_lane_queues_and_zips()
  local W = setup({ ramps = {}, aadt = 140000 })
  model.warmStart(W, 0.5)
  local ms = W.mic.test
  micro.addBlock(ms, 0, 3500, 3510)
  local env = { centre = { test = 3300 }, playerS = {} }
  for k = 1, 10 * 60 * 5 do model.update(W, 0.2, env) end
  -- nobody drives through the block
  for _, c in ipairs(ms.cars) do
    if c.lane == 0 then T.ok(not (c.s > 3500 and c.s - c.len < 3510), 'car inside the block') end
  end
  T.ok(ms.stats.lc > 50, 'lane changes around the block: ' .. ms.stats.lc)
  T.ok(ms.stats.leftWindow > 50, 'traffic still flows past: ' .. ms.stats.leftWindow)
end

function S.density_cap_near_player()
  local W, cw = setup({ ramps = {} })
  local st = W.mac.test
  for i = 1, st.n do st.k[i] = 110 / 1000 * cw.cells.lanes[i] end   -- 110 veh/km/lane jam everywhere
  st.totalIn = require('hwTraffic/macro').vehicles(st)
  local env = { centre = { test = 4000 }, playerS = { test = 4000 } }
  config.t.densityCap = true
  model.update(W, 0.2, env)
  local ms = W.mic.test
  local n = 0
  for _, c in ipairs(ms.cars) do if math.abs(c.s - 4000) < 100 then n = n + 1 end end
  local cap = config.v.densityCap_vkl * 0.2 * 3
  T.ok(n <= cap + 3, string.format('cars next to the player %d <= cap %.0f', n, cap))
  T.ok(ms.stats.capped > 0, 'ghosts kept')
  T.ok(math.abs(model.balance(W, 'test')) < 1e-6, 'ghosts conserve: ' .. model.balance(W, 'test'))
end

function S.tiers_bubble_first_and_rarely_miss()
  local W = setup({ ramps = {}, aadt = 180000 })
  model.warmStart(W, 0.5)
  local ms = W.mic.test
  local player = cars.newPinned('player')
  micro.addPinned(ms, player)
  player.s, player.v, player.lane, player.lat = 2000, 30, 1, 0
  local Tt = tiers.new()
  local slots = 10
  local env = { centre = { test = player.s }, playerS = { test = player.s }, playerCw = 'test' }
  local maxPerFrame, maxOut, bubbleGaps, frames = 0, 0, 0, 0
  local now = 0
  for k = 1, 3 * 60 * 30 do
    local dt = 1 / 30
    now = now + dt
    drivePlayer(ms, player, dt)
    env.centre.test, env.playerS.test = player.s, player.s
    model.update(W, dt, env)
    local x, y, _, dx, dy = micro.pose(ms, player, 1)
    tiers.update(Tt, { now = now, cam = { x = x - dx * 6, y = y - dy * 6, z = 2, fx = dx, fy = dy, fz = 0, cosHalfFov = 0.5 },
      player = { car = player, cw = 'test', x = x, y = y, dx = dx, dy = dy, onCorridor = true },
      lists = W.mic, freeSlots = slots - Tt.nReal,
      posOf = function(c) return micro.pose(ms, c, W.alpha) end })
    local p, pOut = 0, 0
    for _, c in ipairs(Tt.demote) do tiers.onDemoted(Tt, c, now) end
    for _, c in ipairs(Tt.promote) do
      if not c.bubble then pOut = pOut + 1 end
      tiers.onPromoted(Tt, c, now); p = p + 1
    end
    if p > maxPerFrame then maxPerFrame = p end
    if pOut > maxOut then maxOut = pOut end
    -- every car in the safety bubble is real after this frame, unless all slots are taken by bubble cars
    local nr, nb = 0, 0
    for c in pairs(Tt.real) do nr = nr + 1; if c.bubble then nb = nb + 1 end end
    for _, c in ipairs(ms.cars) do
      if c.bubble and c.tier ~= 'real' and nb < slots then bubbleGaps = bubbleGaps + 1 end
    end
    frames = frames + 1
    T.ok(nr <= slots, 'never more real cars than slots: ' .. nr)
  end
  T.ok(Tt.stats.promotions > 5, 'promotions happen: ' .. Tt.stats.promotions)
  T.ok(maxOut <= 1, 'outside the bubble one promotion per frame: ' .. maxOut)
  T.ok(maxPerFrame <= 1 + config.v.bubblePromotionsPerFrame, 'bubble promotions capped per frame: ' .. maxPerFrame)
  T.ok(bubbleGaps <= frames * 0.01, string.format('bubble cars not real (slots free): %d in %d frames', bubbleGaps, frames))
  T.ok(Tt.stats.misses <= 2, 'misses: ' .. Tt.stats.misses)
  print(string.format('      tiers: promotions %d demotions %d forced %d overlaps %d yields %d misses %d deferred %d',
    Tt.stats.promotions, Tt.stats.demotions, Tt.stats.forced, Tt.stats.overlaps, Tt.stats.yields, Tt.stats.misses, Tt.stats.deferred))
  print(string.format('      bubble: swaps %d, waits %d, gaps %d / %d frames', Tt.stats.bubble, Tt.stats.bubbleWait, bubbleGaps, frames))
end

-- v1 test feedback: cars "weave around instead of sticking to their lanes". No discretionary change back to the
-- lane just left within lcNoReturn_s, and a pause between changes.
function S.lane_changes_do_not_weave()
  local W = setup({ ramps = {}, aadt = 150000 })
  model.warmStart(W, 0.5)
  local ms = W.mic.test
  local env = { centre = { test = 3000 }, playerS = {} }
  local hist = {}
  local backs, changes, quick = 0, 0, 0
  for k = 1, 5 * 120 do
    model.update(W, 0.2, env)
    for _, d in ipairs(ms.cars) do
      local h = hist[d]
      if not h then h = { lane = d.lane }; hist[d] = h end
      if d.lane ~= h.lane and d.lane >= 0 and h.lane >= 0 then
        changes = changes + 1
        if h.prev == d.lane and ms.t - h.t < (config.v.lcNoReturn_s or 30) then backs = backs + 1 end
        if h.t and ms.t - h.t < config.v.laneChangeDur_s + 0.5 * (config.v.lcCooldown_s or 10) then quick = quick + 1 end
        h.prev, h.lane, h.t = h.lane, d.lane, ms.t
      end
    end
  end
  print(string.format('      lane changes %d in 120 s, back %d, rushed %d', changes, backs, quick))
  T.ok(changes >= 2, 'lane changes still happen: ' .. changes)
  T.eq(backs, 0, 'changes straight back to the lane just left')
  T.eq(quick, 0, 'changes closer together than the pause')
end

-- a real car driving on a lane line must not flip lanes every frame (the cars round it re-planned each time)
function S.pinned_lane_has_hysteresis()
  local W, cw = setup({ ramps = {} })
  local ms = W.mic.test
  local d = cars.newPinned('real')
  micro.addPinned(ms, d)
  local w = config.v.laneWidth_m
  local boundary = micro.laneLat(cw, 1, 1000) + w / 2           -- line between lane 1 and lane 0 (right)
  micro.pin(ms, d, 1000, micro.laneLat(cw, 1, 1000), 30, 0)
  T.eq(d.lane, 1, 'starts in lane 1')
  local flips, last = 0, d.lane
  for k = 1, 200 do
    local jitter = (k % 2 == 0) and 0.25 or -0.25
    micro.pin(ms, d, 1000 + k, boundary + jitter, 30, 0)
    if d.lane ~= last then flips = flips + 1; last = d.lane end
  end
  T.ok(flips <= 1, 'lane flips on the line: ' .. flips)
  micro.pin(ms, d, 1300, micro.laneLat(cw, 0, 1300), 30, 0)
  T.eq(d.lane, 0, 'a real lane change is still seen')
end

function S.puppet_budget_and_range()
  local W = setup({ ramps = {} })
  model.warmStart(W, 1)
  local env = { centre = { test = 4000 }, playerS = {} }
  for k = 1, 60 * 5 do model.update(W, 0.2, env) end
  local ms = W.mic.test
  config.applyPreset('Low')
  local Tt = tiers.new()
  local all = {}
  for _, c in ipairs(ms.cars) do
    local x, y, z = micro.pose(ms, c, 1)
    all[#all + 1] = { car = c, cwId = 'test', x = x, y = y, z = z }
  end
  tiers.updatePuppets(Tt, { all = all, cam = { x = 4000, y = -5, z = 3, fx = 1, fy = 0, fz = 0, cosHalfFov = 0.5 } })
  T.ok(Tt.nPuppets <= 50, 'Low preset caps puppets at 50: ' .. Tt.nPuppets)
  T.ok(Tt.puppetFarthest <= config.v.puppetRange_m + 1, 'puppet range: ' .. Tt.puppetFarthest)
  config.applyPreset('High')
end

-- Contrarian review 2 (2026-12-04) #6: the drawn heading came from the lateral rate of the current 5 Hz model step
-- only: during a lane change it snapped every 0.2 s. Now it blends from the last step's rate to this one's: no step at
-- the boundary.
function S.heading_has_no_step_at_a_model_step()
  local geo = require('hwTraffic/geo')
  local pts = {}
  for y = 0, 2000, 50 do pts[#pts + 1] = { 0, y, 0 } end
  local cw = { id = 'NB', line = geo.polyline(pts), cells = { n = 40, len = 50, lanes = {} }, ramps = {} }
  for i = 1, 40 do cw.cells.lanes[i] = 3 end
  local ms = { cw = cw }
  local d = { s = 504, sPrev = 500, lat = 0.2, latPrev = 0, len = 4.6 }
  -- the end of this step (alpha 1)
  local _, _, _, dx1, dy1 = micro.pose(ms, d, 1)
  -- the next step: the lane change speeds up (0.2 m per 4 m, then 0.6 m per 4 m)
  micro.advance(d)
  d.s, d.lat = 508, 0.8
  local _, _, _, dx0, dy0 = micro.pose(ms, d, 0)
  local a1, a0 = math.atan2(dy1, dx1), math.atan2(dy0, dx0)
  T.ok(math.abs(a1 - a0) < 0.005, string.format('heading at the step boundary: %.4f then %.4f rad', a1, a0))
end

-- Contrarian on the round 2 code #6: kPrev was kept across a stop and a teleport (sPrev = s): moving again the heading
-- blended from a lateral rate it had long before
function S.heading_forgets_the_rate_after_a_stop()
  local geo = require('hwTraffic/geo')
  local pts = {}
  for y = 0, 2000, 50 do pts[#pts + 1] = { 0, y, 0 } end
  local cw = { id = 'NB', line = geo.polyline(pts), cells = { n = 40, len = 50, lanes = {} }, ramps = {} }
  for i = 1, 40 do cw.cells.lanes[i] = 3 end
  local ms = { cw = cw }
  local d = { s = 504, sPrev = 500, lat = 1.0, latPrev = 0, len = 4.6 }   -- swerving hard
  micro.advance(d)
  -- it stops (several steps without moving), then drives straight on
  for _ = 1, 3 do micro.advance(d) end
  micro.advance(d)
  d.s = d.sPrev + 4
  local _, _, _, dx, dy = micro.pose(ms, d, 0)
  T.ok(math.abs(math.atan2(dx, dy)) < 0.01, 'straight on after the stop, heading ' .. math.atan2(dx, dy))
end

-- Contrarian on the round 3 code #8: pinned twice in a frame, the second pin overwrote latPrev and kept the old
-- latDt: the lateral rate read 0
function S.second_pin_in_a_frame_keeps_the_rate()
  local geo = require('hwTraffic/geo')
  local world = require('hwTraffic/world')
  local pts = {}
  for y = 0, 2000, 50 do pts[#pts + 1] = { 0, y, 0 } end
  local cw = { id = 'NB', line = geo.polyline(pts), cells = { n = 40, len = 50, lanes = {} }, ramps = {} }
  for i = 1, 40 do cw.cells.lanes[i] = 3 end
  local ms = { cw = cw, cars = {} }
  local saved, t = world.now, 10
  world.now = function() return t end
  local d = { s = 500, sPrev = 500, lat = 0, latPrev = 0, len = 4.6, pinned = true }
  micro.pin(ms, d, 500, 0, 20, 0)
  t = t + 1 / 60
  micro.pin(ms, d, 500.33, 0.05, 20, 0)
  micro.pin(ms, d, 500.33, 0.05, 20, 0)          -- the same frame again
  world.now = saved
  T.near(d.lat - d.latPrev, 0.05, 1e-9, 'the rate of the last frame kept')
  T.near(d.latDt, 1 / 60, 1e-9, 'over the frame time')
end

return S
