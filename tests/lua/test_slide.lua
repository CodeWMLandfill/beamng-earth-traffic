-- Contrarian on the round 12 code (2026-12-04):
-- #1 the forced slide cleared only his road-aligned box: angled 5 degrees behind a stopped model car the slid spot was
--    still inside his turned box, so the car could never bind.
-- #2 the slide could push the stand-in into a real car ahead of it: insideHim said "bindable", the bind was refused
--    by the real car, and the car was queued (and evicted for) every frame.
-- #3 stop-go behind a car that cannot bind: hidden while he creeps, shown when he stops, hidden again (flicker).
local config = require('hwTraffic/config')
local corridor = require('hwTraffic/corridor')
local model = require('hwTraffic/model')
local micro = require('hwTraffic/micro')
local cars = require('hwTraffic/cars')
local tiers = require('hwTraffic/tiers')
local S = {}

local function setup(gap, deg, v)
  cars.resetIds(); config.v.cell_m = 200
  local cw = T.straightCorridor(6000, 3, {}, { demand = { aadt = 1000 } })
  local cor = corridor.new('test', 'test'); corridor.add(cor, cw)
  local W = model.new(cor, { hour = 3, seed = 5 })
  local ms = W.mic.test; ms.cars = {}
  local player = cars.newPinned('player'); micro.addPinned(ms, player); player.width = 2.0
  local l0 = micro.laneLat(ms.cw, 0, 2000)
  local X = cars.newCar(ms.r, false)
  local s = 2000
  X.s, X.sPrev, X.v, X.lane, X.lat, X.latPrev, X.len, X.width, X.cwId = s + gap + 4.6, s + gap + 4.6, 0, 0, l0, l0, 4.6,
    1.9, 'test'
  X.tier = 'near'; ms.cars[#ms.cars + 1] = X
  micro.pin(ms, player, s, l0, v or 0, 0)
  local a = math.rad(deg)
  local ctx = { now = 100, player = { car = player, cw = 'test', x = s - 2.3, y = -l0, dx = math.cos(a), dy = math.sin(a),
    onCorridor = true, vs = v or 0, vl = 0, wvx = v or 0, wvy = 0, z = 0 }, lists = W.mic,
    posOf = function(c) return micro.pose(ms, c, 1) end }
  return X, ctx, ms, W, player, l0
end

-- a bound real car whose centre is at (x, y), for real.blockedAt / bindPose (pure: the world is stubbed)
local function withRealCar(x, y, fn)
  require('engine_stub')
  local world = require('hwTraffic/world')
  local real = require('hwTraffic/real')
  local saved = { world.getObj, world.vehCentre, world.playerVehicle }
  local pool = real.pool
  local obj = { pos = vec3(x, y, 0) }
  real.pool = { { vid = 9001, state = 'bound', len = 4.6 } }
  world.getObj = function(vid) return vid == 9001 and obj or nil end
  world.vehCentre = function(veh) return veh.pos end
  world.playerVehicle = function() return nil end
  local ok, err = pcall(fn, real)
  world.getObj, world.vehCentre, world.playerVehicle = saved[1], saved[2], saved[3]
  real.pool = pool
  if not ok then error(err, 0) end
end

function S.slide_holds_when_he_sits_at_an_angle()
  local real = require('hwTraffic/real')
  for _, deg in ipairs({ 0, 2, 3, 5, 10 }) do
    for _, gap in ipairs({ 0.3, 0.8 }) do
      local X, ctx = setup(gap, deg)
      T.ok(not tiers.insideHim(X, ctx), string.format('%d deg, %.1f m: bindable after the slide', deg, gap))
      local x = real.bindPose(X, ctx.lists.test.cw, { x = ctx.player.x, y = ctx.player.y, len = 4.6, width = 2.0,
        dx = ctx.player.dx, dy = ctx.player.dy })
      T.ok(x - (X.s - 2.3) <= real.FORCED_SLIDE_M + 1e-6, 'never slid more than FORCED_SLIDE_M')
      -- (a margin for the swap-lead residual: contrarian on the round 13b code #3)
      if math.abs(x - (X.s - 2.3)) > 1e-6 then
        local _, y = real.bindPose(X, ctx.lists.test.cw)
        T.ok(not real.blockedByPlayer(x, y, 1, 0, 4.6, 1.9, config.v.forcedSpacing_m + 0.08, ctx.player.x, ctx.player.y,
          ctx.player.dx, ctx.player.dy, 4.6, 2.0), string.format('%d deg, %.1f m: 8 cm to spare', deg, gap))
      end
    end
  end
end

function S.slide_never_lands_on_a_real_car_ahead()
  -- he is 0.3 m behind model X; a real car 1.2 m ahead of X: sliding X 0.75 m forward leaves 0.45 m to it
  local X, ctx, ms = setup(0.3, 0)
  local cx = X.s - 2.3
  withRealCar(cx + 4.6 + 1.2, ctx.player.y, function(real)
    local x = real.bindPose(X, ms.cw, { x = ctx.player.x, y = ctx.player.y, len = 4.6, width = 2.0, dx = 1, dy = 0 })
    T.near(x, cx, 1e-6, 'not slid into the real car ahead')
    T.ok(tiers.insideHim(X, ctx), 'so the forced bind would be refused for him: insideHim says so (no queue, no evict)')
  end)
end

function S.slide_used_when_the_real_car_ahead_is_far()
  local X, ctx, ms = setup(0.3, 0)
  local cx = X.s - 2.3
  withRealCar(cx + 4.6 + 3.0, ctx.player.y, function(real)
    local x = real.bindPose(X, ms.cw, { x = ctx.player.x, y = ctx.player.y, len = 4.6, width = 2.0, dx = 1, dy = 0 })
    T.ok(x > cx + 0.5, 'slid forward, clear of him and of the real car 3 m ahead')
    T.ok(not tiers.insideHim(X, ctx), 'bindable')
  end)
end

function S.stop_go_behind_a_car_that_cannot_bind_does_not_flicker()
  -- no free slot ever (the car cannot bind); he creeps 0.6 m/s and stops, again and again, 0.3 m behind it
  local saved = config.v.realSlots; config.v.realSlots = 5
  local X, ctx, ms, W, player, l0 = setup(0.3, 0)
  local Tt = tiers.new()
  local s = 2000
  local flips, last = 0, nil
  for f = 0, 6 * 60 do
    local moving = math.floor(f / 30) % 2 == 1
    local v = moving and 0.6 or 0
    -- he never closes in (X creeps with him): only his speed changes
    X.v = v; X.s = X.s + v / 60; X.sPrev = X.s
    s = s + v / 60
    micro.pin(ms, player, s, l0, v, 0)
    ctx.now = 100 + f / 60
    ctx.player.x, ctx.player.vs, ctx.player.wvx = s - 2.3, v, v
    ctx.freeSlots, ctx.slotCap, ctx.cam = 0, 5, { x = s, y = 0, z = 2, fx = 1, fy = 0, fz = 0, cosHalfFov = 0.5 }
    tiers.update(Tt, ctx)
    local h = X.gaveWay and true or false
    if last ~= nil and h ~= last then flips = flips + 1 end
    last = h
  end
  config.v.realSlots = saved
  T.ok(flips <= 1, 'hidden or shown, not both in turn (flips ' .. flips .. ')')
end

function S.held_car_shows_once_he_backs_off()
  local saved = config.v.realSlots; config.v.realSlots = 5
  local X, ctx, ms, W, player, l0 = setup(0.3, 0)
  local Tt = tiers.new()
  X.gaveWay = true
  local s = 2000
  for f = 0, 3 * 60 do
    s = s - 2 / 60          -- he reverses away at 2 m/s
    micro.pin(ms, player, s, l0, -2, 0)
    ctx.now = 100 + f / 60
    ctx.player.x, ctx.player.vs, ctx.player.wvx = s - 2.3, -2, -2
    ctx.freeSlots, ctx.slotCap, ctx.cam = 0, 5, { x = s, y = 0, z = 2, fx = 1, fy = 0, fz = 0, cosHalfFov = 0.5 }
    tiers.update(Tt, ctx)
  end
  config.v.realSlots = saved
  T.ok(not X.gaveWay, 'shown again once he is well clear of it')
end

-- Contrarian on the round 13 code:
-- #1 the swap lead (-0.11 s: a correction, the body lands ~0.15 s x speed ahead without it) was skipped after a slide,
--    so a car slid back toward him landed ahead of the checked spot, into him
function S.swap_lead_kept_after_a_slide()
  local real = require('hwTraffic/real')
  T.ok(real.swapLead, 'real.swapLead exists')
  T.near(real.swapLead(5, false, -0.7), real.swapLead(5, false, 0), 1e-9, 'same correction slid or not')
  T.near(real.swapLead(5, true, 0), 0, 1e-9, 'none for a semi with its trailer')
end

-- #2 forced for every car with gap < 3 made cars two lanes over forced binds: swapped in plain view (the reach rule,
-- forceAt_s, is set aside here: it is the older rule for cars alongside)
function S.car_two_lanes_over_is_not_a_forced_bind()
  local saved = config.v.realSlots; config.v.realSlots = 5
  local savedF = config.v.forceAt_s; config.v.forceAt_s = 0
  local X, ctx, ms, W, player = setup(0, 0, 20)
  local l2 = micro.laneLat(ms.cw, 2, 2000)
  X.lane, X.lat, X.latPrev, X.v = 2, l2, l2, 26
  X.s, X.sPrev = 2000 + 2, 2000 + 2                     -- alongside him two lanes over, pulling away
  local Tt = tiers.new()
  ctx.freeSlots, ctx.slotCap, ctx.cam = 1, 5, { x = 2000, y = 0, z = 2, fx = 1, fy = 0, fz = 0, cosHalfFov = 0.5 }
  tiers.update(Tt, ctx)
  config.v.realSlots, config.v.forceAt_s = saved, savedF
  T.ok(not X.promoteForced, 'not a forced bind')
end

-- #3 the hold ended 2 s into a stop: in stop-go with 3-5 s stops the car ahead came back, and hid again at the creep
function S.stop_go_with_long_stops_does_not_flicker()
  local saved = config.v.realSlots; config.v.realSlots = 5
  local X, ctx, ms, W, player, l0 = setup(0.3, 0)
  local Tt = tiers.new()
  local s = 2000
  local flips, last = 0, nil
  for f = 0, 20 * 60 do
    local moving = (f % 300) >= 240                      -- 4 s stopped, 1 s creeping
    local v = moving and 0.6 or 0
    X.v = v; X.s = X.s + v / 60; X.sPrev = X.s
    s = s + v / 60
    micro.pin(ms, player, s, l0, v, 0)
    ctx.now = 100 + f / 60
    ctx.player.x, ctx.player.vs, ctx.player.wvx = s - 2.3, v, v
    ctx.freeSlots, ctx.slotCap, ctx.cam = 0, 5, { x = s, y = 0, z = 2, fx = 1, fy = 0, fz = 0, cosHalfFov = 0.5 }
    tiers.update(Tt, ctx)
    local h = X.gaveWay and true or false
    if last ~= nil and h ~= last then flips = flips + 1 end
    last = h
  end
  config.v.realSlots = saved
  T.ok(flips <= 1, 'flips ' .. flips)
end

-- a car hidden right behind him comes back during a long stop (a red light, his mirror)
function S.car_behind_him_shows_in_a_long_stop()
  local saved = config.v.realSlots; config.v.realSlots = 5
  local X, ctx, ms, W, player, l0 = setup(0.3, 0)
  X.s, X.sPrev = 2000 - 4.6 - 0.3, 2000 - 4.6 - 0.3        -- its front 0.3 m behind his rear
  X.gaveWay = true
  local Tt = tiers.new()
  Tt.heMovedAt = 100
  for f = 0, 5 * 60 do
    ctx.now = 100 + f / 60
    ctx.freeSlots, ctx.slotCap, ctx.cam = 0, 5, { x = 2000, y = 0, z = 2, fx = 1, fy = 0, fz = 0, cosHalfFov = 0.5 }
    tiers.update(Tt, ctx)
  end
  config.v.realSlots = saved
  T.ok(not X.gaveWay, 'shown again')
end

-- Contrarian on the round 13b code:
-- #1 a held car ahead (0.8-1.0 m off his nose, both stopped) was not a must car: with every slot a bubble car it was
--    never bound, and held hidden for the whole stop. A held car may take the lowest-priority soft body.
function S.held_car_ahead_takes_a_soft_body()
  local saved = config.v.realSlots; config.v.realSlots = 1
  local X, ctx, ms, W, player, l0 = setup(0.9, 0)
  local Tt = tiers.new()
  -- one soft body: stopped 25 m behind him in his lane (bubble, far less urgent than the car on his nose)
  local R = cars.newPinned('real')
  local sR = 2000 - 4.6 - 25
  R.s, R.sPrev, R.v, R.lane, R.lat, R.latPrev, R.len, R.width, R.cwId = sR, sR, 0, 0, l0, l0, 4.6, 1.9, 'test'
  micro.addPinned(ms, R)
  tiers.onPromoted(Tt, R, 50)
  X.gaveWay = true
  Tt.heMovedAt = 100
  ctx.freeSlots, ctx.slotCap, ctx.cam = 0, 1, { x = 2000, y = 0, z = 2, fx = 1, fy = 0, fz = 0, cosHalfFov = 0.5 }
  tiers.update(Tt, ctx)
  config.v.realSlots = saved
  local freed = false
  for _, c in ipairs(Tt.demote) do if c == R then freed = true end end
  T.ok(freed, 'the soft body far behind is given up for the hidden car on his nose')
end

-- ... and one that cannot be bound at all is shown after giveWayHoldAhead_s of standing still
function S.held_car_ahead_shows_in_a_long_stop()
  local saved = config.v.realSlots; config.v.realSlots = 5
  local X, ctx, ms, W, player, l0 = setup(0.3, 0)
  X.gaveWay = true
  local Tt = tiers.new()
  Tt.heMovedAt = 100
  local shownAt
  for f = 0, 15 * 60 do
    ctx.now = 100 + f / 60
    ctx.freeSlots, ctx.slotCap, ctx.cam = 0, 5, { x = 2000, y = 0, z = 2, fx = 1, fy = 0, fz = 0, cosHalfFov = 0.5 }
    tiers.update(Tt, ctx)
    if not X.gaveWay and not shownAt then shownAt = f / 60 end
  end
  config.v.realSlots = saved
  T.ok(shownAt and shownAt > 4 and shownAt <= config.v.giveWayHoldAhead_s + 0.1,
    'shown after the hold ahead, not before (' .. tostring(shownAt) .. ')')
end

-- #2 "ahead" had no lane check: a car diagonally ahead half in the next lane was held for the whole stop
function S.car_diagonally_ahead_in_the_next_lane_shows_in_a_stop()
  local saved = config.v.realSlots; config.v.realSlots = 5
  local X, ctx, ms, W, player, l0 = setup(0.5, 0)
  local sgn = micro.laneLat(ms.cw, 1, 2000) > l0 and 1 or -1
  X.lat, X.latPrev, X.lane = l0 + sgn * 1.5, l0 + sgn * 1.5, 1      -- the next lane's car, 1.5 m off his line
  X.gaveWay = true
  local Tt = tiers.new()
  Tt.heMovedAt = 100
  for f = 0, 4 * 60 do
    ctx.now = 100 + f / 60
    ctx.freeSlots, ctx.slotCap, ctx.cam = 0, 5, { x = 2000, y = 0, z = 2, fx = 1, fy = 0, fz = 0, cosHalfFov = 0.5 }
    tiers.update(Tt, ctx)
  end
  config.v.realSlots = saved
  T.ok(not X.gaveWay, 'shown 2 s into the stop like a car behind him')
end

-- #4 the plain-bind check used the drawn pose: a car mid lane change drawn clear of him is set down on its lane centre
function S.car_mid_lane_change_is_judged_at_its_bind_spot()
  local saved = config.v.realSlots; config.v.realSlots = 5
  local savedF = config.v.forceAt_s; config.v.forceAt_s = 0
  local X, ctx, ms = setup(1.5, 0, 20)
  local sgn = micro.laneLat(ms.cw, 1, 2000) > micro.laneLat(ms.cw, 0, 2000) and 1 or -1
  X.v = 20
  X.lat, X.latPrev = X.lat + sgn * 2.7, X.lat + sgn * 2.7     -- drawn 2.7 m over, its lane still his
  local Tt = tiers.new()
  ctx.freeSlots, ctx.slotCap, ctx.cam = 1, 5, { x = 2000, y = 0, z = 2, fx = 1, fy = 0, fz = 0, cosHalfFov = 0.5 }
  tiers.update(Tt, ctx)
  config.v.realSlots, config.v.forceAt_s = saved, savedF
  T.ok(X.promoteForced, 'a forced bind: a plain one would be refused for him at its lane centre')
end

-- contrarian on the round 14 code #3: "his lane" was |across| < 1 m centre to centre: stopped 1.3 m off his lane centre
-- the car ahead in his lane got the 2 s hold
function S.car_ahead_in_his_lane_is_held_when_he_is_off_centre()
  local saved = config.v.realSlots; config.v.realSlots = 5
  local X, ctx, ms, W, player, l0 = setup(0.3, 0)
  local sgn = micro.laneLat(ms.cw, 1, 2000) > l0 and 1 or -1
  micro.pin(ms, player, 2000, l0 + sgn * 1.3, 0, 0)
  ctx.player.y = -(l0 + sgn * 1.3)
  X.gaveWay = true
  local Tt = tiers.new()
  Tt.heMovedAt = 100
  for f = 0, 5 * 60 do
    ctx.now = 100 + f / 60
    ctx.freeSlots, ctx.slotCap, ctx.cam = 0, 5, { x = 2000, y = 0, z = 2, fx = 1, fy = 0, fz = 0, cosHalfFov = 0.5 }
    tiers.update(Tt, ctx)
  end
  config.v.realSlots = saved
  T.ok(X.gaveWay, 'still held 5 s into the stop')
end

-- #5: the extra 10 cm pushed the slid spot into a real car's spacing where 2 cm fitted: the car was hidden, not bound
function S.slide_falls_back_to_a_smaller_margin_before_a_real_car()
  local X, ctx, ms = setup(0.3, 0)
  withRealCar(X.s + 1.766 + 2.3, ctx.player.y, function(real)
    local x = real.bindPose(X, ms.cw, { x = ctx.player.x, y = ctx.player.y, len = 4.6, width = 2.0, dx = 1, dy = 0 })
    T.ok(x > X.s - 2.3 + 0.5, 'slid with the small margin')
    T.ok(not tiers.insideHim(X, ctx), 'bindable')
  end)
end

return S
