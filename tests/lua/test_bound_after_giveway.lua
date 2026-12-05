-- Contrarian on the round 11 code #2: a car that gave way (its model hidden, him about to reach it) and was then bound
-- appeared at alpha 0 and faded in over 0.5 s: nothing visible, then a see-through car in front of him. Shown at once.
local S = {}

function S.soft_body_of_a_car_that_gave_way_is_shown_at_once()
  require('engine_stub')
  local main = require('hwTraffic/main')
  local real = require('hwTraffic/real')
  local fade = require('hwTraffic/fade')
  local saved = fade.vehicleIn
  local faded = {}
  fade.vehicleIn = function(vid) faded[#faded + 1] = vid end
  main.S.T = main.S.T or require('hwTraffic/tiers').new()
  local car = { id = 1, s = 100, len = 4.6, gaveWay = true, handedBackHidden = true }
  real.onBound(car, { vid = 77 })
  T.eq(#faded, 0, 'not faded in')
  T.ok(not car.gaveWay and not car.handedBackHidden, 'its give-way is over')
  local car2 = { id = 2, s = 100, len = 4.6 }
  real.onBound(car2, { vid = 78 })
  T.eq(#faded, 1, 'an ordinary swap still cross-fades')
  fade.vehicleIn = saved
end

return S
