-- Owner 2026-12-04: while semis are off, the truck share of the traffic volume becomes cars (I-40 west of
-- Albuquerque: 26 % trucks, "no traffic in my lane"). The volume in the data (AADT) counts every vehicle, trucks
-- included: with semis off the model must carry the same number of vehicles as with a 0 % truck share, as cars.
local config = require('hwTraffic/config')
local corridor = require('hwTraffic/corridor')
local model = require('hwTraffic/model')
require('hwTraffic/micro')
local cars = require('hwTraffic/cars')

local S = {}

local function run(share)
  cars.resetIds()
  config.v.cell_m = 200
  local cw = T.straightCorridor(8000, 2, {}, { demand = { aadt = 27000, truckShare = share } })
  local cor = corridor.new('test', 'test')
  corridor.add(cor, cw)
  local W = model.new(cor, { hour = 12, seed = 11 })
  model.warmStart(W, 1)
  local env = { centre = { test = 4000 }, playerS = { test = 4000 } }
  local n, trucks, samples = 0, 0, 0
  for k = 1, 60 * 5 * 4 do
    model.update(W, 0.2, env)
    if k % 25 == 0 then
      for _, c in ipairs(W.mic.test.cars) do
        if not c.pinned then
          n = n + 1
          if c.variant and c.variant.body == 5 then trucks = trucks + 1 end
        end
      end
      samples = samples + 1
    end
  end
  return n / samples, trucks
end

function S.truck_share_becomes_cars_while_semis_are_off()
  local saved = config.t.semis
  config.t.semis = false
  local n0 = run(0)
  local n26, trucks = run(0.26)
  config.t.semis = saved
  T.eq(trucks, 0, 'no semis drawn while they are off')
  T.ok(n0 > 5 and math.abs(n26 - n0) / n0 < 0.08, string.format('same vehicles with 26 %% trucks as cars: %.1f vs %.1f', n26, n0))
end

return S
