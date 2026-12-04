-- A model car stopped just ahead of him in a jam: a soft body, never a vanish.
local config = require('hwTraffic/config')
local corridor = require('hwTraffic/corridor')
local model = require('hwTraffic/model')
local micro = require('hwTraffic/micro')
local cars = require('hwTraffic/cars')
local tiers = require('hwTraffic/tiers')
local S = {}
local function run(gap0, vP, fps, free)
  cars.resetIds(); config.v.cell_m = 200
  local saved = config.v.realSlots; config.v.realSlots = 5
  local cw = T.straightCorridor(6000, 3, {}, { demand = { aadt = 1000 } })
  local cor = corridor.new('test', 'test'); corridor.add(cor, cw)
  local W = model.new(cor, { hour = 3, seed = 5 })
  local ms = W.mic.test; ms.cars = {}
  local player = cars.newPinned('player'); micro.addPinned(ms, player)
  player.width = 2.0
  local Tt = tiers.new()
  local l0 = micro.laneLat(ms.cw, 0, 2000)
  local X = cars.newCar(ms.r, false)
  local s0 = 2000
  X.s, X.sPrev, X.v, X.lane, X.lat, X.latPrev, X.len, X.width, X.cwId = s0 + gap0 + 4.6, s0 + gap0 + 4.6, 0, 0, l0, l0, 4.6, 1.9, 'test'
  X.tier = 'near'; ms.cars[#ms.cars + 1] = X
  local log = {}
  local q, hid, firstHide, firstInside = 0, 0, nil, nil
  for f = 0, 3 * fps do
    local now = 100 + f / fps
    local s = s0 + f * vP / fps
    if s > X.s - 4.6 - 0.05 then s = X.s - 4.6 - 0.05 end
    micro.pin(ms, player, s, l0, vP, 0)
    X.sPrev = X.s
    local ctx = { now = now, cam = { x = s, y = 0, z = 2, fx = 1, fy = 0, fz = 0, cosHalfFov = 0.5 },
      player = { car = player, cw = 'test', x = s - 2.3, y = -l0, dx = 1, dy = 0, onCorridor = true, vs = vP, vl = 0,
        wvx = vP, wvy = 0, z = 0 }, lists = W.mic, freeSlots = free, slotCap = 5,
      posOf = function(c) return micro.pose(ms, c, 1) end }
    tiers.update(Tt, ctx)
    local ins = tiers.insideHim(X, ctx)
    if ins and not firstInside then firstInside = X.s - 4.6 - s end
    for _, c in ipairs(Tt.promote) do if c == X then q = q + 1; tiers.onPromoted(Tt, c, now) end end
    if X.gaveWay then hid = hid + 1; if not firstHide then firstHide = X.s - 4.6 - s end end
    if X.tier == 'real' then break end
  end
  config.v.realSlots = saved
  return X.tier, q, hid, firstHide, firstInside
end
-- Contrarian on the round 11 code #1: stopped behind a stopped model car 0.8-1.0 m ahead (a jam), it was hidden while
-- nothing moved (the reach assumed he pulls away at once) or could never be bound (its spot within the forced spacing
-- of him). Now: hidden only when touching or he is moving onto it, and the stand-in is set down clear of him (slid up
-- to 1 m away along the road), so it becomes a soft body.
function S.stopped_car_just_ahead_becomes_a_soft_body()
  for _, g in ipairs({ 1.2, 1.0, 0.9, 0.8, 0.5 }) do
    local tier, _, hid = run(g, 0, 60, 1)
    T.eq(hid, 0, string.format('%.1f m ahead, both stopped: never hidden', g))
    T.eq(tier, 'real', string.format('%.1f m ahead: swapped for a soft body', g))
  end
end
return S
