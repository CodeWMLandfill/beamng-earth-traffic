-- Contrarian on the round 9 code #1: a car pacing him in the next lane while he drives near the lane line was hidden in
-- plain sight (its bind spot, the lane centre, is refused for him: "inside"), although nothing touched him. A model car
-- is hidden only when he drives through it (touching) or is about to (box reach without steering under giveWay_s).
local config = require('hwTraffic/config')
local corridor = require('hwTraffic/corridor')
local model = require('hwTraffic/model')
local micro = require('hwTraffic/micro')
local cars = require('hwTraffic/cars')
local tiers = require('hwTraffic/tiers')
local S = {}
local function run(dLine)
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
  local line = l1 + sgn * 3.65 / 2
  local py = line - sgn * dLine          -- his centre dLine from the line, in lane 1
  local x = cars.newCar(ms.r, false)
  x.s, x.sPrev, x.v, x.lane, x.lat, x.latPrev, x.len, x.width, x.cwId = 2001, 2001, 20, 0, l0, l0, 4.6, 1.9, 'test'
  x.tier = 'near'; ms.cars[#ms.cars + 1] = x
  local hid = 0
  for f = 0, 30 do
    local s = 2000 + f * 0.33
    micro.pin(ms, player, s, py, 20, 0)
    x.s = 2001 + f * 0.33; x.sPrev = x.s; x.lat, x.latPrev, x.lane = l0, l0, 0
    tiers.update(Tt, { now = 100 + f / 60, cam = { x = s, y = 0, z = 2, fx = 1, fy = 0, fz = 0, cosHalfFov = 0.5 },
      player = { car = player, cw = 'test', x = s - 2.3, y = -py, dx = 1, dy = 0, onCorridor = true, vs = 20, vl = 0,
        wvx = 20, wvy = 0, z = 0 }, lists = W.mic, freeSlots = 1, slotCap = 5,
      posOf = function(c) return micro.pose(ms, c, 1) end })
    if x.gaveWay then hid = hid + 1 end
  end
  config.v.realSlots = saved
  return hid, math.abs(l0 - py) - (1.9 + 2.0) / 2
end
function S.lane_line_pacer_not_hidden()
  for _, d in ipairs({ 1.0, 0.6, 0.45, 0.40, 0.30, 0.20, 0.15 }) do
    local hid, clr = run(d)
    T.eq(hid, 0, string.format('a car %.2f m clear beside him (his centre %.2f m from the line) is not hidden', clr, d))
  end
end
return S
