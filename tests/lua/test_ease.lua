-- Owner 2026-12-03: "Traffic data often pops in while I'm driving in an area still. If it's not the initial load, it
-- should ease in, no direct spawn ins near the player". A micro window opened with env.noSpawnNear (main.lua, after
-- the first load) leaves the cars near the camera as ghosts; they are still counted (conservation) and the traffic
-- around drives into the gap.
local config = require('hwTraffic/config')
local corridor = require('hwTraffic/corridor')
local model = require('hwTraffic/model')
local micro = require('hwTraffic/micro')
local cars = require('hwTraffic/cars')

local S = {}

local function world()
  cars.resetIds()
  config.v.cell_m = 200
  local cw = T.straightCorridor(6000, 3, {}, { demand = { aadt = 120000 } })
  local cor = corridor.new('test', 'test')
  corridor.add(cor, cw)
  local W = model.new(cor, { hour = 17, seed = 5 })
  model.warmStart(W, 1)
  return W
end

local function near(cars_, a, b)
  local n = 0
  for _, c in ipairs(cars_) do if c.s > a and c.s < b then n = n + 1 end end
  return n
end

function S.window_opened_later_eases_in()
  -- control: the first load fills the window everywhere
  local W = world()
  local env = { centre = { test = 3000 }, playerS = { test = 3000 } }
  model.update(W, 0.2, env)
  local ms = W.mic.test
  T.ok(near(ms.cars, 2800, 3200) > 10, 'first load: cars next to the player ' .. near(ms.cars, 2800, 3200))
  -- a later window: nothing within 200 m of the player, the rest as before
  local W2 = world()
  local env2 = { centre = { test = 3000 }, playerS = { test = 3000 },
    noSpawnNear = function(_, s) return math.abs(s - 3000) < 200 end }
  model.update(W2, 0.2, env2)
  local ms2 = W2.mic.test
  T.eq(near(ms2.cars, 2800, 3200), 0, 'eased: cars spawned within 200 m of the player')
  T.ok(near(ms2.cars, 3400, 4000) > 10, 'eased: cars further on are there ' .. near(ms2.cars, 3400, 4000))
  T.ok(ms2.stats.eased > 0, 'eased count')
  T.ok(math.abs(model.balance(W2, 'test')) < 1e-6, 'ghosts conserve: ' .. model.balance(W2, 'test'))
  -- the eased cars come back once their spot is no longer near (the camera moved on): none left over
  local env3 = { centre = { test = 3000 }, playerS = { test = 3000 } }
  for _ = 1, 50 do model.update(W2, 0.2, env3) end
  T.ok(near(ms2.cars, 2800, 3200) > 5, 'eased cars back once allowed ' .. near(ms2.cars, 2800, 3200))
  T.ok(math.abs(model.balance(W2, 'test')) < 1e-6, 'still conserved: ' .. model.balance(W2, 'test'))
  -- and the gap fills from behind as the traffic drives on (a minute later)
  for _ = 1, 60 * 5 do model.update(W2, 0.2, env2) end
  T.ok(near(ms2.cars, 2800, 3200) > 0, 'a minute later cars have driven into the gap ' .. near(ms2.cars, 2800, 3200))
end

return S
