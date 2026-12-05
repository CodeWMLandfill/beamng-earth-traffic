-- A model car beside him he steers into is hidden before he touches it, whatever its bind is doing.
local config = require('hwTraffic/config')
local corridor = require('hwTraffic/corridor')
local model = require('hwTraffic/model')
local micro = require('hwTraffic/micro')
local cars = require('hwTraffic/cars')
local tiers = require('hwTraffic/tiers')
local S = {}
-- latV: his lateral speed toward the car (m/s); bindFrames: frames a queued bind stays 'binding' before it is refused
-- returns frames drawn touching him (not hidden), first touch frame, hide frame
local function run(latVmax, bindFrames, startClear, fps, refuse, acc)
  local latV = 0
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
  local x = cars.newCar(ms.r, false)
  x.s, x.sPrev, x.v, x.lane, x.lat, x.latPrev, x.len, x.width, x.cwId = 2001, 2001, 20, 0, l0, l0, 4.6, 1.9, 'test'
  x.tier = 'near'; ms.cars[#ms.cars + 1] = x
  local py = l0 - sgn * ((1.9 + 2.0) / 2 + startClear)
  local bad, firstTouch, hideF, binding = 0, nil, nil, 0
  for f = 0, 200 do
    local now = 100 + f / fps
    local s = 2000 + f * 20 / fps
    micro.pin(ms, player, s, py, 20, 0)
    x.s = 2001 + f * 20 / fps; x.sPrev = x.s; x.lat, x.latPrev, x.lane = l0, l0, 0
    local ctx = { now = now, cam = { x = s, y = 0, z = 2, fx = 1, fy = 0, fz = 0, cosHalfFov = 0.5 },
      player = { car = player, cw = 'test', x = s - 2.3, y = -py, dx = 1, dy = 0, onCorridor = true, vs = 20, vl = 0,
        wvx = 20, wvy = -sgn * latV * -1, z = 0 }, lists = W.mic, freeSlots = 1, slotCap = 5,
      posOf = function(c) return micro.pose(ms, c, 1) end }
    -- y = -lat: moving lat toward l0 by +sgn*latV means y changes by -sgn*latV
    ctx.player.wvy = -sgn * latV
    tiers.update(Tt, ctx)
    if acc then latV = math.min(latVmax, latV + acc / fps) else latV = latVmax end
    for _, c in ipairs(Tt.promote) do if c == x then binding = bindFrames end end
    if x.promoting then
      if binding <= 0 then tiers.onPromoteFailed(Tt, x, refuse and 'blocked by player' or 'blocked by real 1', now)
      else binding = binding - 1 end
    end
    local touch = tiers.touchingHim(x, ctx)
    if touch and not firstTouch then firstTouch = f end
    if x.gaveWay and not hideF then hideF = f end
    if touch and not x.gaveWay then bad = bad + 1 end
    py = py + sgn * latV / fps
  end
  config.v.realSlots = saved
  return bad, firstTouch, hideF
end
-- Contrarian on the round 10 code #2: while a bind was pending (a parked stand-in: up to 1 s) the give-way check did
-- not run, and he swerved through the model car (45 frames drawn inside him). Swerves at 1-4 m/s from 0.1-0.8 m clear,
-- binds of 0-60 frames, refused or not: never drawn touching him.
function S.swerve_into_a_car_beside_him_never_drives_through_it()
  for _, bf in ipairs({ 0, 1, 3, 30, 60 }) do
    for _, cl in ipairs({ 0.1, 0.3, 0.5, 0.8 }) do
      for _, refuse in ipairs({ true, false }) do
        local bad = run(4, bf, cl, 60, refuse, 8)
        T.eq(bad, 0, string.format('ramp to 4 m/s from %.1f m clear, bind %d frames, refused %s', cl, bf, tostring(refuse)))
        local bad2 = run(2, bf, cl, 60, refuse)
        T.eq(bad2, 0, string.format('2 m/s from %.1f m clear, bind %d frames, refused %s', cl, bf, tostring(refuse)))
      end
    end
  end
end
return S
