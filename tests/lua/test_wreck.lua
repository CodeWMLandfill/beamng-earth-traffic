-- Owner 2026-12-03: crashed-into cars "should only be swapped out as a last ditch cause or once the player has left
-- the area". A wreck (real.updateBound sets car.wrecked from the game's damage) stays a soft body while the player is
-- within wreckKeep_m, whatever its reach time or carriageway; once he is farther, the usual demotions apply.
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

-- one frame of tiers.update with the player at s (x = s on the straight test road), the camera looking away
local function frame(Tt, W, player, s, onCorridor, now)
  local ms = W.mic.test
  micro.pin(ms, player, s, 0, 0, 0)
  tiers.update(Tt, { now = now, cam = { x = s, y = 0, z = 2, fx = -1, fy = 0, fz = 0, cosHalfFov = 0.5 },
    player = { car = player, cw = 'test', x = s, y = 0, dx = 1, dy = 0, onCorridor = onCorridor },
    lists = W.mic, freeSlots = 0, posOf = function(c) return micro.pose(ms, c, 1) end })
  local out = {}
  for _, c in ipairs(Tt.demote) do out[c] = c.demWhy or true end
  return out
end

function S.wreck_stays_a_soft_body_until_the_player_leaves()
  local W = world()
  local ms = W.mic.test
  local player = cars.newPinned('player')
  micro.addPinned(ms, player)
  local Tt = tiers.new()
  -- a stopped car 150 m behind the player, real for a minute: unwanted, out of the bubble, 'far' by reach time
  local c = cars.newPinned('real')
  c.s, c.sPrev, c.v, c.lane, c.lat, c.latPrev, c.len, c.cwId = 1850, 1850, 0, 1, micro.laneLat(ms.cw, 1, 1850),
    micro.laneLat(ms.cw, 1, 1850), 4.6, 'test'
  micro.addPinned(ms, c)
  tiers.onPromoted(Tt, c, -60)
  c.wx, c.wy = 1850, 0
  frame(Tt, W, player, 2000, true, -config.v.farHold_s - 0.5)   -- 'far' needs farHold_s (0.9.3)
  local d = frame(Tt, W, player, 2000, true, 0)
  T.ok(d[c], 'control: an undamaged car out here is demoted')
  -- the same car wrecked: kept on the road, off the road (player crashed beside it), and when a bubble car wants a slot
  c.wrecked = 1
  d = frame(Tt, W, player, 2000, true, 1)
  T.ok(not d[c], 'a wreck 150 m away is kept: ' .. tostring(d[c]))
  d = frame(Tt, W, player, 2000, false, 2)
  T.ok(not d[c], 'a wreck is kept while the player is off the carriageway nearby: ' .. tostring(d[c]))
  T.ok(tiers.keepWreck(c, { x = 2000, y = 0 }), 'keepWreck near')
  -- the player drives on past wreckKeep_m: now it goes
  d = frame(Tt, W, player, 1850 + config.v.wreckKeep_m + 50, true, 3)
  T.ok(d[c], 'a wreck is demoted once the player has left the area')
  T.ok(not tiers.keepWreck(c, { x = 1850 + config.v.wreckKeep_m + 50, y = 0 }), 'keepWreck far')
  c.removed = true
  T.ok(not tiers.keepWreck(c, { x = 1850, y = 0 }), 'a removed car is never kept')
end

return S
