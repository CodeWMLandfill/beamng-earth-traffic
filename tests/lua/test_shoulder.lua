-- Owner 2026-12-03: "When I'm driving fast beside stop and go traffic, the game often stutters ... coming from the real
-- cars", and he drives on the shoulder past traffic either way. The player on the shoulder was pinned into the edge
-- lane as a car there: the queue followed him, separate() pushed every car he passed along the lane, and the bubble
-- took two lanes of it (about 10 soft-body swaps a second, probe on 0.9.2). On the shoulder he is in no lane.
local config = require('hwTraffic/config')
local corridor = require('hwTraffic/corridor')
local model = require('hwTraffic/model')
local micro = require('hwTraffic/micro')
local cars = require('hwTraffic/cars')
local tiers = require('hwTraffic/tiers')

local S = {}

local function setup()
  cars.resetIds()
  config.v.cell_m = 200
  local cw = T.straightCorridor(6000, 3, {}, { demand = { aadt = 100000 } })
  local cor = corridor.new('test', 'test')
  corridor.add(cor, cw)
  local W = model.new(cor, { hour = 3, seed = 5 })
  return W, cw
end

-- a stopped queue in the edge lane, the player beside it on the shoulder
local function queue(ms, cw, lane, s0, n)
  local out = {}
  for k = 0, n - 1 do
    local c = cars.newPinned('real')     -- placed by hand like model cars: pinned only to keep the model off them
    c.pinned = nil
    c.s, c.sPrev, c.v, c.lane, c.lat, c.latPrev, c.len = s0 + k * 7, s0 + k * 7, 0, lane, micro.laneLat(cw, lane, s0),
      micro.laneLat(cw, lane, s0), 4.6
    ms.cars[#ms.cars + 1] = c
    out[#out + 1] = c
  end
  return out
end

function S.shoulder_driver_is_in_no_lane()
  local w = config.v.laneWidth_m
  for _, case in ipairs({ { 'right', 2, 30 }, { 'left', 0, 30 }, { 'left', 0, -25 } }) do
    local W, cw = setup()
    local ms = W.mic.test
    local q = queue(ms, cw, case[2], 2000, 30)
    local player = cars.newPinned('player')
    micro.addPinned(ms, player)
    local lat = micro.laneLat(cw, case[2], 2100) + (case[1] == 'right' and -1 or 1) * 1.1 * w
    local before = {}
    for i, c in ipairs(q) do before[i] = c.s end
    for s = 2000, 2200, 2 do
      micro.pin(ms, player, s, lat, case[3], 0)
      micro.separate(ms)
    end
    T.ok(player.shoulder, case[1] .. ' shoulder seen as the shoulder')
    local moved = 0
    for i, c in ipairs(q) do if c.s ~= before[i] then moved = moved + 1 end end
    T.eq(moved, 0, case[1] .. ': queued cars pushed along their lane as the player passed')
    local by = micro.sortLanes(ms)
    for _, c in ipairs(by[case[2]] or {}) do T.ok(c ~= player, 'the shoulder player is in no lane list') end
    -- the bubble: the queue beside him is not in it (a side gap over shoulderClear_m), a car he steers into is
    local pm = tiers.playerMotion({ lat = lat, vs = case[3] }, player)
    local inB = 0
    for _, c in ipairs(q) do if tiers.inBubble(c, pm) then inB = inB + 1 end end
    T.eq(inB, 0, case[1] .. ': queued cars beside the shoulder in the bubble')
    pm.lat = q[1].lat + (case[1] == 'right' and -1 or 1) * 1.5
    inB = 0
    for _, c in ipairs(q) do if tiers.inBubble(c, pm) then inB = inB + 1 end end
    T.ok(inB > 0, case[1] .. ': a car right beside the player is in the bubble')
    -- and the queue ahead in the edge lane is not "about to be reached" (it would be promoted and demoted again)
    pm.lat = lat
    local soon = 0
    for _, c in ipairs(q) do if tiers.reach(c, pm) < 5 then soon = soon + 1 end end
    T.eq(soon, 0, case[1] .. ': queued cars with a reach time under 5 s')
  end
  -- in-game run 2026-12-03: our line a metre or two off the game's road, the player on the right shoulder read
  -- as the right part of lane 0. Passing the stopped edge lane fast near its outer side = on the shoulder.
  do
    local W, cw = setup()
    local ms = W.mic.test
    queue(ms, cw, 0, 2000, 30)
    local p = cars.newPinned('player')
    micro.addPinned(ms, p)
    micro.pin(ms, p, 2100, micro.laneLat(cw, 0, 2100) + 0.3 * w, 25, 0)
    T.ok(not p.shoulder, 'geometry alone: lane 0')
    T.ok(micro.passingShoulder(ms, p), 'passing the stopped lane 0 at 90 km/h: on the shoulder')
    micro.pin(ms, p, 2100, micro.laneLat(cw, 0, 2100) + 0.3 * w, 2, 0)
    T.ok(not micro.passingShoulder(ms, p), 'at queue speed: in lane 0')
    micro.pin(ms, p, 2100, micro.laneLat(cw, 1, 2100), 25, 0)
    T.ok(not micro.passingShoulder(ms, p), 'in lane 1: not the shoulder')
  end
  -- a car on the edge of its lane, not past the line, is still in the lane
  local W, cw = setup()
  local ms = W.mic.test
  local d = cars.newPinned('player')
  micro.addPinned(ms, d)
  micro.pin(ms, d, 2000, micro.laneLat(cw, 2, 2000) - 0.4 * w, 30, 0)
  T.ok(not d.shoulder and d.lane == 2, 'a car at the lane edge stays in lane 2')
end

return S
