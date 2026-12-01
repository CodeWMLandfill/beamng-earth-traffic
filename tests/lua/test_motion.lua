-- Tier choice follows the player's motion vector (0.5.1): motion.lua state, reach times and the safety bubble when
-- driving against the traffic, steering prediction, and no real/puppet flicker while the car spins.
local config = require('hwTraffic/config')
local motion = require('hwTraffic/motion')
local tiers = require('hwTraffic/tiers')

local S = {}

local function car(id, s, lane, v, len)
  local w = config.v.laneWidth_m
  return { id = id, s = s, lane = lane, lat = -(lane - 1) * w, v = v, len = len or 4.7, width = 1.9, tier = 'micro',
    cwId = 'A' }
end

-- player pinned car (front bumper s, like micro) + the motion main passes in ctx.player
local function playerAt(s, lane, vs, extra)
  local pc = { id = 0, s = s + 2.3, lane = lane, lat = -(lane - 1) * config.v.laneWidth_m, v = math.max(0, vs),
    len = 4.6, width = 1.9, tier = 'player', pinned = true }
  local p = { car = pc, cw = 'A', x = 0, y = 0, dx = 0, dy = 1, onCorridor = true, lat = pc.lat, vs = vs, vl = 0,
    omega = 0, omegaT = 0, headSign = 1 }
  for k, val in pairs(extra or {}) do p[k] = val end
  return p, pc
end

function S.motion_spin_keeps_travel_direction()
  local m = motion.new()
  local dt = 1 / 60
  -- sliding north at 25 m/s while the body spins at 6 rad/s for 2 s
  local yaw = 0
  for _ = 1, 120 do
    yaw = yaw + 6 * dt
    motion.update(m, dt, 0, 25, math.cos(yaw), math.sin(yaw), 0.8 * math.sin(yaw * 3))
    T.ok(math.abs(m.dirX) < 1e-6 and math.abs(m.dirY - 1) < 1e-6, 'travel direction is the velocity, not the body')
  end
  T.ok(math.abs(m.omega) < 0.05, 'travel direction not turning: ' .. m.omega)
  T.ok(m.steerSign == 0, 'steering sign not learned from a spin')
  -- nearly stopped: the body stands in
  motion.update(m, dt, 0.2, 0, 0, -1, 0)
  T.ok(m.dirY == -1, 'stopped: body heading used')
end

function S.motion_learns_steering_and_predicts_turn()
  local m = motion.new()
  local dt = 1 / 60
  -- gripping right-hand turn (clockwise) with steering input +0.4: the game's sign is learned from it
  local ang, sp = math.pi / 2, 20
  for _ = 1, 400 do
    ang = ang - 0.2 * dt
    motion.update(m, dt, sp * math.cos(ang), sp * math.sin(ang), math.cos(ang), math.sin(ang), 0.4)
  end
  T.eq(m.steerSign, -1, 'positive input turns clockwise here')
  -- now going straight, wheel suddenly turned the other way: the target rate leads the measured one
  for _ = 1, 30 do motion.update(m, dt, sp * math.cos(ang), sp * math.sin(ang), math.cos(ang), math.sin(ang), 0) end
  motion.update(m, dt, sp * math.cos(ang), sp * math.sin(ang), math.cos(ang), math.sin(ang), -0.4)
  T.ok(math.abs(m.omega) < 0.05 and m.omegaT > 0.1, string.format('steering predicts a left turn: now %.2f target %.2f',
    m.omega, m.omegaT))
  -- sliding (body 40 degrees off the travel): steering no longer trusted
  local h = ang + 0.7
  motion.update(m, dt, sp * math.cos(ang), sp * math.sin(ang), math.cos(h), math.sin(h), -1)
  T.ok(math.abs(m.omegaT - m.omega) < 1e-9, 'sliding: target is the measured rate')
end

function S.motion_road_frame_and_path()
  local m = motion.new()
  -- road heading north; travelling south at 30 m/s = against the traffic
  motion.update(m, 1 / 60, 0, -30, 0, -1, 0)
  local vs, vl = motion.roadFrame(m, 0, 1, 0)
  T.ok(vs < -29.9 and math.abs(vl) < 1e-9, 'against the traffic: vs negative ' .. vs)
  -- drifting right of travel at 5 m/s while going north
  motion.update(m, 1 / 60, 5, 30, 0, 1, 0)
  vs, vl = motion.roadFrame(m, 0, 1, 0)
  T.ok(vl > 4.9 and vs > 29.9, 'lateral velocity right of travel: ' .. vl)
  local P = motion.path(30, 0, 0, 0.3, 4, 0.2)      -- turning right (+ in the road frame) towards 0.3 rad/s
  T.ok(P.ls[P.n] > 5 and P.ss[P.n] > 100, string.format('path bends right: s %.1f lat %.1f', P.ss[P.n], P.ls[P.n]))
end

function S.wrong_way_oncoming_cars_are_ahead()
  -- player at s=1000 in lane 1 driving the wrong way at 30 m/s (vs < 0); traffic at 30 m/s
  local p, pc = playerAt(1000, 1, -30)
  local pm = tiers.playerMotion(p, pc)
  T.eq(pm.sign, -1, 'travelling towards lower s')
  local oncoming = car(1, 850, 1, 30)            -- 150 m "behind" in s, coming straight at the player
  local leaving = car(2, 1150, 1, 30)            -- 150 m "ahead" in s, driving away from the player
  local r1 = tiers.reach(oncoming, pm)
  local r2 = tiers.reach(leaving, pm)
  T.ok(r1 < 3, 'oncoming car reached in under 3 s: ' .. r1)
  T.ok(r2 > 20, 'car driving away is not urgent: ' .. r2)
  T.ok(tiers.inBubble(oncoming, pm), 'oncoming car in the safety bubble (closing 60 m/s)')
  T.ok(not tiers.inBubble(leaving, pm), 'car driving away not in the bubble')
  -- the same layout driving WITH the traffic: the car ahead in s is the one that matters
  local p2, pc2 = playerAt(1000, 1, 35)
  local pm2 = tiers.playerMotion(p2, pc2)
  T.ok(tiers.reach(leaving, pm2) < tiers.reach(oncoming, pm2), 'with the traffic: the car ahead ranks first')
end

function S.wrong_way_promotes_the_oncoming_cars()
  local p, pc = playerAt(1000, 1, -30)
  local list = { pc }
  for i = 1, 8 do list[#list + 1] = car(i, 1000 - 60 * i, 1, 30) end        -- oncoming in the player's lane
  for i = 1, 8 do list[#list + 1] = car(20 + i, 1000 + 60 * i, 1, 30) end   -- driving away
  local Tt = tiers.new()
  local now = 0
  for _ = 1, 60 do
    now = now + 1 / 30
    tiers.update(Tt, { now = now, player = p, lists = { A = { cars = list } }, freeSlots = 10 - Tt.nReal })
    for _, c in ipairs(Tt.demote) do tiers.onDemoted(Tt, c, now) end
    for _, c in ipairs(Tt.promote) do tiers.onPromoted(Tt, c, now) end
  end
  local onc, away = 0, 0
  for c in pairs(Tt.real) do if c.id < 20 then onc = onc + 1 else away = away + 1 end end
  T.ok(onc >= 3, 'oncoming cars made real: ' .. onc)
  T.ok(onc > away, string.format('oncoming (%d) before cars driving away (%d)', onc, away))
end

function S.sliding_across_lanes_promotes_that_car()
  -- (lane 3 is two lanes left of lane 1: lat is metres right of travel, so sliding left is negative vl)
  -- 30 m ahead two lanes over at 20 m/s: the straight-line estimate adds a lane-change delay; sliding left at
  -- 4 m/s the predicted path meets it in about 2 s
  local c = car(1, 1030, 3, 20)
  local p, pc = playerAt(1000, 1, 30)
  local straight = tiers.reach(c, tiers.playerMotion(p, pc))
  local pS, pcS = playerAt(1000, 1, 30, { vl = -4 })
  local sliding = tiers.reach(c, tiers.playerMotion(pS, pcS))
  T.ok(sliding < straight - 1, string.format('sliding towards it: %.2f s vs straight %.2f s', sliding, straight))
  -- steering left (target rate) without sliding yet also brings it forward
  local pT, pcT = playerAt(1000, 1, 30, { omegaT = -0.12 })
  local steering = tiers.reach(c, tiers.playerMotion(pT, pcT))
  T.ok(steering < straight - 0.5, string.format('steering towards it: %.2f s vs straight %.2f s', steering, straight))
end

function S.spin_does_not_flicker()
  -- the player slides on at ~22 m/s along the road while the body spins; the velocity wobbles sideways. The car
  -- ahead must not be swapped back and forth.
  local list = {}
  local p, pc = playerAt(1000, 1, 22)
  list[1] = pc
  local ahead = car(1, 1040, 1, 15)
  list[2] = ahead
  for i = 1, 6 do list[#list + 1] = car(10 + i, 1000 + 120 * i, (i % 3), 27) end
  local Tt = tiers.new()
  local now, flips, last = 0, 0, nil
  local yaw = 0
  for k = 1, 30 * 6 do
    local dt = 1 / 30
    now = now + dt
    yaw = yaw + 5 * dt
    local vs = 22 - k * 0.05
    pc.s = pc.s + vs * dt
    p.vs, p.vl = vs, 3 * math.sin(k * 0.7)
    p.omega, p.omegaT = 0.4 * math.sin(k * 0.3), 0.4 * math.sin(k * 0.3)
    p.headSign = math.cos(yaw) >= 0 and 1 or -1        -- body pointing forwards / backwards in turn
    for _, c in ipairs(list) do if c ~= pc then c.s = c.s + c.v * dt end end
    -- camera behind the body, so the car ahead is often "hidden": demotions would happen if it were unwanted
    tiers.update(Tt, { now = now, player = p, lists = { A = { cars = list } }, freeSlots = 10 - Tt.nReal })
    for _, c in ipairs(Tt.demote) do tiers.onDemoted(Tt, c, now) end
    for _, c in ipairs(Tt.promote) do tiers.onPromoted(Tt, c, now) end
    local isReal = Tt.real[ahead] and true or false
    if last ~= nil and isReal ~= last then flips = flips + 1 end
    last = isReal
  end
  T.ok(last, 'the car being slid towards is real')
  T.ok(flips <= 1, 'swapped at most once: ' .. flips)
end

function S.cars_in_view_and_close_rank_first()
  -- two cars with the same reach time: one in the middle of the view 60 m ahead, one behind the camera
  local p, pc = playerAt(1000, 1, 30)
  local cam = { x = 0, y = 990, z = 2, fx = 0, fy = 1, fz = 0, cosHalfFov = 0.5 }
  local pos = function(c) return 0, c.s - c.len / 2, 0 end
  local ctx = { cam = cam, posOf = pos }
  local seen = car(1, 1060, 1, 30)
  local unseen = car(2, 900, 1, 30)
  local fSeen, fUnseen = tiers.preference(seen, ctx, 'A'), tiers.preference(unseen, ctx, 'A')
  T.ok(fSeen < 0.85 and fUnseen == 1, string.format('in view x%.2f, behind the camera x%.2f', fSeen, fUnseen))
  -- right next to the player (any direction) also counts
  local beside = car(3, 1001, 3, 30)
  local posBeside = function() return -7, 995, 0 end
  T.ok(tiers.preference(beside, { cam = { x = 0, y = 995, z = 2, fx = 0, fy = 1, fz = 0, cosHalfFov = 0.5 },
    posOf = posBeside }, 'A') < 0.7, 'a car alongside is preferred')
  -- in a full pool the car in view wins the last slot
  local list = { pc, seen, unseen }
  local Tt = tiers.new()
  tiers.update(Tt, { now = 1, cam = cam, posOf = pos, player = p, lists = { A = { cars = list } }, freeSlots = 1 })
  T.ok(Tt.candidates[1] == seen, 'the car in view ranks first')
end

return S
