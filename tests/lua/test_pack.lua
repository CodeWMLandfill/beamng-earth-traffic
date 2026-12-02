-- A corridor pack (tools/build_corridor.py output on the synthetic OSM fixture) loads into the Lua model and runs.
local corridor = require('hwTraffic/corridor')
local geo = require('hwTraffic/geo')
local model = require('hwTraffic/model')
local config = require('hwTraffic/config')
local json = require('json')

local S = {}

function S.fixture_pack_runs()
  config.v.cell_m = 200
  local pack = json.decode(T.readFile(HW_ROOT .. '/tests/golden/fixture_pack.json'))
  local lat0, lon0 = pack.carriageways[1].points[1][1], pack.carriageways[1].points[1][2]
  local cor = assert(corridor.fromPack(pack, function(lat, lon, h)
    local x, y = geo.llToLocal(lat, lon, lat0, lon0)
    return x, y, h
  end))
  T.eq(#cor.order, 2, 'two carriageways')
  local nb = cor.cways.NB
  T.near(nb.line.length, 26350, 300, 'length')
  T.eq(#nb.ramps, 2, 'ramps')
  T.eq(nb.cells.lanes[1], 4, 'lanes at start')
  T.eq(nb.cells.lanes[nb.cells.n], 3, 'lanes at end (a lane drop)')
  local d = model.demand({ dayType = 'weekday' }, nb, 8)
  T.eq(d.tier, 3, 'tier 3 from --aadt')
  T.near(d.entry * 3600, 90000 * corridor.DAY_FACTOR.weekday * corridor.profileAt(corridor.DEFAULT_PROFILE.weekday, 8, 1), 1,
    'entry flow at 08:00 (the default shares are of one day: weekday factor applies)')
  local W = model.new(cor, { hour = 8 })
  model.warmStart(W, 1.0)
  for k = 1, 300 do model.update(W, 0.2, { centre = { NB = 5000 }, playerS = {} }) end
  T.ok(#W.mic.NB.cars > 30, 'cars in the window: ' .. #W.mic.NB.cars)
  T.ok(math.abs(model.balance(W, 'NB')) < 3, 'balance ' .. model.balance(W, 'NB'))
end

return S
