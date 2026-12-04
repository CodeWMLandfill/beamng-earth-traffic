-- Contrarian on the round 10 code (2026-12-04): a refused car must not take a slot from a car that can be bound.
local config = require('hwTraffic/config')
local corridor = require('hwTraffic/corridor')
local model = require('hwTraffic/model')
local micro = require('hwTraffic/micro')
local cars = require('hwTraffic/cars')
local tiers = require('hwTraffic/tiers')
local S = {}
local function run(withA)
  cars.resetIds(); config.v.cell_m = 200
  local saved = config.v.realSlots; config.v.realSlots = 5
  local cw = T.straightCorridor(6000, 3, {}, { demand = { aadt = 1000 } })
  local cor = corridor.new('test', 'test'); corridor.add(cor, cw)
  local W = model.new(cor, { hour = 3, seed = 5 })
  local ms = W.mic.test; ms.cars = {}
  local player = cars.newPinned('player'); micro.addPinned(ms, player)
  player.width = 2.0
  local Tt = tiers.new()
  local l1, l0 = micro.laneLat(ms.cw, 1, 2000), micro.laneLat(ms.cw, 0, 2000)
  local sgn = l0 > l1 and 1 or -1
  local py = l0 - sgn * ((1.9 + 2.0) / 2 + 0.3)     -- A 0.3 m clear beside him: inside (bind refused), not touching
  local A = cars.newCar(ms.r, false)
  A.s, A.sPrev, A.v, A.lane, A.lat, A.latPrev, A.len, A.width, A.cwId = 2001, 2001, 20, 0, l0, l0, 4.6, 1.9, 'test'
  A.tier = 'near'
  if withA then ms.cars[#ms.cars + 1] = A end
  local B = cars.newCar(ms.r, false)
  B.s, B.sPrev, B.v, B.lane, B.lat, B.latPrev, B.len, B.width, B.cwId = 2030, 2030, 12, 1, l1, l1, 4.6, 1.9, 'test'
  B.tier = 'near'; ms.cars[#ms.cars + 1] = B
  local hidB, qB, qA, insideA = 0, 0, 0, 0
  local fps = 60
  for f = 0, 260 do
    local now = 100 + f / fps
    local s = 2000 + f * 20 / fps
    micro.pin(ms, player, s, py, 20, 0)
    A.s = 2001 + f * 20 / fps; A.sPrev = A.s
    B.sPrev = B.s; B.s = 2030 + f * 12 / fps
    if B.s - B.len / 2 < s + 1.5 then B.s = s + B.len / 2 + 1.5 end   -- stop before contact
    local ctx = { now = now, cam = { x = s, y = 0, z = 2, fx = 1, fy = 0, fz = 0, cosHalfFov = 0.5 },
      player = { car = player, cw = 'test', x = s - 2.3, y = -py, dx = 1, dy = 0, onCorridor = true, vs = 20, vl = 0,
        wvx = 20, wvy = 0, z = 0 }, lists = W.mic, freeSlots = 1, slotCap = 5,
      posOf = function(c) return micro.pose(ms, c, 1) end }
    tiers.update(Tt, ctx)
    if withA and tiers.insideHim(A, ctx) then insideA = insideA + 1 end
    for _, c in ipairs(Tt.promote) do
      if c == B then qB = qB + 1 end
      if c == A then qA = qA + 1 end
      tiers.onPromoteFailed(Tt, c, 'blocked by player', now)   -- no engine: every queued bind refused (A's is in reality)
      if c == B then c.bindFailAt = nil; c.retryAt = nil end  -- B's spot is clear: pretend nothing happened
    end
    if B.gaveWay then hidB = hidB + 1 end
  end
  config.v.realSlots = saved
  return qA, qB, hidB, insideA
end
-- Contrarian on the round 10 code #1: a car beside him whose bind is refused ("inside") took the free slot every frame
-- (queued, refused, queued again) and the car he was really closing on got none
function S.refused_car_beside_him_takes_no_slot()
  local qA, qB, hidB, insideA = run(true)
  T.ok(insideA > 200, 'A is beside him all along (inside ' .. insideA .. ' frames)')
  T.eq(qA, 0, 'A, whose bind is refused, is never queued')
  T.ok(qB > 0, 'B, the car he closes on, gets the slot (queued ' .. qB .. ')')
end
return S
