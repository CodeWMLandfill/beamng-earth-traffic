-- Hard rule (owner 2026-12-04): the player must NEVER touch a model car. The physics cap is never exceeded; instead
-- every soft body has a priority (how soon the player can reach it) and the one with the lowest priority is reused
-- for the model car the player is about to reach, whatever it is: a car beside or behind him, one only just swapped
-- in, a wreck. In-game contact-i405 on 0.9.3 (5 physics cars): 8 model cars driven into, every one in the bubble,
-- reach 0, all 5 soft bodies held by the "never evict" rules (bubble, young, wreck).
local config = require('hwTraffic/config')
local corridor = require('hwTraffic/corridor')
local model = require('hwTraffic/model')
local micro = require('hwTraffic/micro')
local cars = require('hwTraffic/cars')
local tiers = require('hwTraffic/tiers')

local S = {}

local function world()
  cars.resetIds()
  config.v.cell_m = 200
  local cw = T.straightCorridor(6000, 3, {}, { demand = { aadt = 1000 } })
  local cor = corridor.new('test', 'test')
  corridor.add(cor, cw)
  return model.new(cor, { hour = 3, seed = 5 })
end

local function place(ms, c, s, lane, v)
  local lat = micro.laneLat(ms.cw, lane, s)
  c.s, c.sPrev, c.v, c.lane, c.lat, c.latPrev, c.len, c.width, c.cwId = s, s, v or 0, lane, lat, lat, 4.6, 1.9, 'test'
  c.wx, c.wy = s - 2.3, lat
end

local function frame(Tt, W, player, s, vPlayer, now, freeSlots, slotCap, offRoad)
  local ms = W.mic.test
  micro.pin(ms, player, s, micro.laneLat(ms.cw, 1, s), vPlayer, 0)
  player.offRoad = offRoad
  return tiers.update(Tt, { now = now, cam = { x = s, y = 0, z = 2, fx = 1, fy = 0, fz = 0, cosHalfFov = 0.5 },
    player = { car = player, cw = 'test', x = s - 2.3, y = micro.laneLat(ms.cw, 1, s), dx = 1, dy = 0, onCorridor = true,
      vs = vPlayer, vl = 0, wvx = vPlayer, wvy = 0, z = 0 },
    lists = W.mic, freeSlots = freeSlots or 0, slotCap = slotCap,
    posOf = function(c) return micro.pose(ms, c, 1) end })
end

local function setup(vPlayer)
  local saved = config.v.realSlots
  config.v.realSlots = 5
  local W = world()
  local ms = W.mic.test
  ms.cars = {}
  local player = cars.newPinned('player')
  micro.addPinned(ms, player)
  local Tt = tiers.new()
  local now = 100
  -- five soft bodies: a wreck just behind in the player's lane, two cars beside / just behind him swapped in a
  -- second ago (bubble, young), two stopped cars a little further back: all five in the bubble behind him
  local real = {}
  local spots = { { 1985, 1, 0, 'wreck' }, { 1992, 0, 0 }, { 1990, 2, 0 }, { 1983, 0, 0 }, { 1982, 2, 0 } }
  for k, sp in ipairs(spots) do
    local c = cars.newPinned('real')
    place(ms, c, sp[1], sp[2], sp[3])
    micro.addPinned(ms, c)
    tiers.onPromoted(Tt, c, now - (k <= 3 and 1 or 30))
    if sp[4] == 'wreck' then c.wrecked = 1 end
    real[k] = c
  end
  -- the model car he is about to hit: stopped in his lane 30 m ahead
  local x = cars.newCar(ms.r, false)
  place(ms, x, 2030, 1, 0)
  x.tier = 'near'
  ms.cars[#ms.cars + 1] = x
  return W, Tt, player, real, x, now, function() config.v.realSlots = saved end
end

function S.lowest_priority_soft_body_is_reused_for_the_car_about_to_be_hit()
  local W, Tt, player, real, x, now, restore = setup(20)
  -- first frame: no free slot. The car ahead must be real; a soft body has to go
  frame(Tt, W, player, 2000, 20, now, 0, 5)
  T.ok(x.bubble, 'the car ahead is in the bubble')
  T.ok(#Tt.demote >= 1, 'a soft body is given up for it (0.9.3: none, all held)')
  local gone = Tt.demote[1]
  -- it is the one with the lowest priority: the largest reach time of the five
  if gone then
    for _, c in ipairs(real) do
      if c ~= gone then
        T.ok((gone.reachT or math.huge) >= (c.reachT or math.huge) - 1e-9,
          string.format('lowest priority given up: %.2f vs kept %.2f', gone.reachT or -1, c.reachT or -1))
      end
    end
    tiers.onDemoted(Tt, gone, now)
  end
  -- next frame the slot is free and the car ahead takes it; the cap is never exceeded
  frame(Tt, W, player, 2000.5, 20, now + 0.02, 1, 5)
  local promoted = false
  for _, c in ipairs(Tt.promote) do if c == x then promoted = true end end
  T.ok(promoted, 'the car about to be hit is promoted')
  T.ok(#Tt.promote <= 1, 'no more promotions than free slots: ' .. #Tt.promote)
  restore()
end

-- the cap: with no free slot, nothing is promoted in the same frame (the slot comes free only when the demotion lands)
-- (a guard: also true on 0.9.3)
function S.cap_is_never_exceeded()
  local W, Tt, player, _, _, now, restore = setup(20)
  frame(Tt, W, player, 2000, 20, now, 0, 5)
  T.eq(#Tt.promote, 0, 'no promotion without a free slot')
  restore()
end

-- a soft body the player is closer to reaching than the new car keeps its slot: priority, not age or flags
function S.soft_body_nearer_to_the_player_is_kept()
  local W, Tt, player, real, x, now, restore = setup(20)
  -- move every soft body ahead of the car, all in the player's lane or the next, nearer than it
  local ms = W.mic.test
  for k, c in ipairs(real) do place(ms, c, 2008 + k * 3, (k % 3), 0) end
  place(ms, x, 2060, 1, 0)
  frame(Tt, W, player, 2000, 20, now, 0, 5)
  for _, c in ipairs(Tt.demote) do
    T.ok(c.reachT >= x.reachT, string.format('only a soft body farther in reach than the car goes (%.2f < %.2f)',
      c.reachT or -1, x.reachT or -1))
  end
  restore()
end

-- world-space reach: touching = 0, closing = distance / closing speed, moving apart = never
function S.world_reach()
  local W, _, player, real, x, now, restore = setup(20)
  local ms = W.mic.test
  micro.pin(ms, player, 2000, micro.laneLat(ms.cw, 1, 2000), 20, 0)
  local ctx = { player = { car = player, x = 2000 - 2.3, y = micro.laneLat(ms.cw, 1, 2000), wvx = 20, wvy = 0 },
    posOf = function(c) return micro.pose(ms, c, 1) end }
  place(ms, real[1], 2000, 0, 20)
  T.eq(tiers.worldReach(real[1], ctx), 0, 'beside him: touching')
  local r = tiers.worldReach(x, ctx)
  T.ok(r > 0.5 and r < 2, 'stopped car 30 m ahead at 20 m/s: about 1 s, got ' .. r)
  place(ms, real[2], 1950, 1, 0)
  T.eq(tiers.worldReach(real[2], ctx), math.huge, 'a car behind that he moves away from: never')
  restore()
end

-- Off the lanes (shoulder / beside the road) the lane reach is 'huge' for every car (contrarian review 2026-12-04):
-- the guard still makes the car ahead a must car, a soft body still goes for it, and never the one beside him
function S.off_lanes_must_car_still_gets_a_slot_and_the_touching_car_is_kept()
  local W, Tt, player, real, x, now, restore = setup(20)
  local ms = W.mic.test
  place(ms, real[1], 2000, 0, 18)          -- a soft body right beside him
  frame(Tt, W, player, 2000, 20, now, 0, 5, true)
  T.ok(x.bubble, 'the guard makes the car ahead a must car')
  T.ok(#Tt.demote >= 1, 'a soft body is given up for it')
  for _, c in ipairs(Tt.demote) do T.ok(c ~= real[1], 'never the soft body beside him') end
  restore()
end

-- the margin: a soft body he reaches only a little later than the must car keeps its slot (no ping-pong)
function S.margin_keeps_a_soft_body_reached_about_as_soon()
  local W, Tt, player, real, x, now, restore = setup(20)
  local ms = W.mic.test
  -- every soft body stopped in lanes 0 / 2 just past the car ahead: reached about as soon as it (within the margin)
  for k, c in ipairs(real) do place(ms, c, 2031 + k * 0.5, k % 2 == 0 and 0 or 2, 0) end
  frame(Tt, W, player, 2000, 20, now, 0, 5)
  for _, c in ipairs(Tt.demote) do
    T.ok(false, string.format('a soft body within the margin was given up (%.2f vs %.2f)', c.reachT or -1, x.reachT or -1))
  end
  restore()
end

return S
