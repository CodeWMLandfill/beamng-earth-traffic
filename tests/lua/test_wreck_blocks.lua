-- 2026-12-03, drive-i5-am: a wreck lying across the road was in one lane of the model; cars in the next lanes were
-- swapped in at 22 m/s just behind it and drove into it (4 more wrecks in 8 s). A wreck now blocks every lane its
-- body covers (real.wreckBlocks): model cars stop or change lane before it.
local S = {}

local function setup()
  local E = require('engine_stub')
  local model = require('hwTraffic/model')
  local corridor = require('hwTraffic/corridor')
  local micro = require('hwTraffic/micro')
  local real = require('hwTraffic/real')
  local cw = T.straightCorridor(8000, 3, {})
  local cor = corridor.new('wb', 'wb')
  corridor.add(cor, cw)
  local W = model.new(cor, { hour = 3, seed = 1 })
  return E, real, micro, cw, W.mic[cw.id]
end

function S.footprint_of_a_car_along_its_lane_is_that_lane()
  local _, real, micro, cw = setup()
  local lat = micro.laneLat(cw, 1, 2000)
  local lanes = real.footprintLanes(cw, 2000, -lat, 1, 0, 4.6, 1.9, 2000)
  T.eq(#lanes, 1, 'one lane')
  T.eq(lanes[1], 1, 'lane 1')
end

function S.footprint_of_a_car_lying_across_covers_the_lanes_it_reaches()
  local _, real, micro, cw = setup()
  local lat = micro.laneLat(cw, 1, 2000)
  -- sideways in the middle of lane 1, 4.6 m long: reaches 2.3 m each side, into lanes 0 and 2 (3.65 m lanes)
  local lanes, s0, s1 = real.footprintLanes(cw, 2000, -lat, 0, 1, 4.6, 1.9, 2000)
  T.eq(#lanes, 3, 'lanes 0, 1 and 2: ' .. table.concat(lanes, ','))
  T.ok(s1 - s0 > 1.5 and s1 - s0 < 2.5, string.format('as long as the car is wide (%.1f m)', s1 - s0))
end

function S.wreck_blocks_its_lanes_and_they_go_with_it()
  local E, real, micro, cw, ms = setup()
  local cars = require('hwTraffic/cars')
  local lat = micro.laneLat(cw, 1, 2000)
  local veh = E.newVehicle(vec3(2000, -lat, 0.5), vec3(0, 1, 0), 0)   -- lying across lane 1
  local car = cars.newPinned('real', 4.6)
  car.s, car.lane, car.cwId, car.wrecked = 2002.3, 1, cw.id, 1
  micro.addPinned(ms, car)
  ms.blocks = { { lane = 2, s0 = 5000, s1 = 5100 } }                  -- a scenario block stays
  local e = { vid = veh.id, car = car, state = 'bound', since = 0 }
  real.pool[#real.pool + 1] = e
  real.byVid[veh.id] = e
  local msOf = function() return ms end
  real.wreckBlocks(msOf)
  local n = 0
  for _, b in ipairs(ms.blocks) do if b.wreck == veh.id then n = n + 1 end end
  T.eq(n, 3, 'the wreck blocks 3 lanes')
  real.wreckBlocks(msOf)
  n = 0
  for _, b in ipairs(ms.blocks) do if b.wreck then n = n + 1 end end
  T.eq(n, 3, 'rebuilt, not added again')
  -- a model car behind it in lane 0 sees the block
  local d = cars.newPinned('real', 4.6)
  d.a, d.b, d.T, d.s0, d.v0f, d.pinned = 1.3, 1.6, 1.2, 2.9, 1, nil
  local a = micro.accIn(ms, d, 0, 1960, 25, micro.sortLanes(ms))
  T.ok(a < -3, string.format('a car at 25 m/s 40 m before it brakes hard in lane 0 (%.1f)', a))
  e.state = 'parked'
  real.wreckBlocks(msOf)
  n = 0
  for _, b in ipairs(ms.blocks) do if b.wreck then n = n + 1 end end
  T.eq(n, 0, 'gone with the wreck')
  T.eq(#ms.blocks, 1, 'the scenario block is kept')
  table.remove(real.pool)
  real.byVid[veh.id] = nil
end

return S
