-- 2026-12-03, stall-i405 (runs 20261203_132929 / _135242): a soft body stood at 0 km/h for minutes on an empty road,
-- the queue behind it too. From a stop the speed limit sent was v + a * 1 s (0.5-0.8 m/s), which the game AI does not
-- pull away at, and the 0.5 m/s dead-band never sent a higher one. real.updateBound now looks 3 s ahead below 3 m/s
-- and sends the target again every 2 s while the car stands and should go.
local S = {}

local function setup(a)
  local E = require('engine_stub')
  local model = require('hwTraffic/model')
  local corridor = require('hwTraffic/corridor')
  local micro = require('hwTraffic/micro')
  local real = require('hwTraffic/real')
  local cw = T.straightCorridor(8000, 3, {})
  local cor = corridor.new('pull', 'pull')
  corridor.add(cor, cw)
  local W = model.new(cor, { hour = 3, seed = 1 })
  local ms = W.mic[cw.id]
  for i = #ms.cars, 1, -1 do ms.cars[i] = nil end              -- an empty road
  local lat = micro.laneLat(cw, 1, 2000)
  local veh = E.newVehicle(vec3(2000, -lat, 0.5), vec3(1, 0, 0), 0)   -- standing
  local car = require('hwTraffic/cars').newPinned('real', 4.6)
  car.s, car.lane, car.v, car.cwId, car.a, car.b, car.T, car.s0, car.tier = 2002.3, 1, 0, cw.id, a, 1.6, 1.2, 2.9, 'real'
  micro.addPinned(ms, car)
  local e = { vid = veh.id, car = car, state = 'bound', since = -10, routeT = -1e9, lastSpeed = 0.6, lastSpeedT = -10 }
  real.byVid[veh.id] = e
  return real, ms, veh, e, micro
end

local function speeds(veh)
  local out = {}
  for _, c in ipairs(veh.cmds) do
    local v = c:match('ai%.setSpeed%(([%d%.]+)%)')
    if v then out[#out + 1] = tonumber(v) end
  end
  return out
end

function S.stopped_car_on_an_empty_road_is_told_to_go()
  for _, a in ipairs({ 0.5, 0.78, 1.3 }) do
    local real, ms, veh, e, micro = setup(a)
    veh.cmds = {}
    real.updateBound(e, ms, micro.sortLanes(ms), true)
    local sp = speeds(veh)
    T.ok(#sp == 1, string.format('a = %.2f: a speed is sent though the old one was 0.6 m/s (%d sent)', a, #sp))
    T.ok(sp[1] and sp[1] >= 1.4, string.format('a = %.2f: a limit it pulls away at (%s m/s)', a, tostring(sp[1])))
  end
end

function S.stopped_car_gets_its_speed_again_every_2_s()
  local real, ms, veh, e, micro = setup(1.0)
  local world = require('hwTraffic/world')
  real.updateBound(e, ms, micro.sortLanes(ms), true)
  veh.cmds = {}
  real.updateBound(e, ms, micro.sortLanes(ms), true)
  T.eq(#speeds(veh), 0, 'not again at once')
  e.lastSpeedT = world.now() - 2.5
  real.updateBound(e, ms, micro.sortLanes(ms), true)
  T.eq(#speeds(veh), 1, 'again after 2 s while it still stands')
end

function S.close_leader_still_holds_it()
  local real, ms, veh, e, micro = setup(1.0)
  local cars = require('hwTraffic/cars')
  local lead = cars.newPinned('real', 4.6)
  lead.s, lead.lane, lead.v, lead.tier = e.car.s + 4.6 + 2.0, 1, 0, 'real'   -- 2 m ahead, stopped
  micro.addPinned(ms, lead)
  veh.cmds = {}
  real.updateBound(e, ms, micro.sortLanes(ms), true)
  local sp = speeds(veh)
  T.ok(#sp == 0 or sp[1] < 0.5, 'a stopped car 2 m ahead: it stays put (' .. tostring(sp[1]) .. ')')
end

return S
