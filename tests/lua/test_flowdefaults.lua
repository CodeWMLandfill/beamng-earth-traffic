-- No-data fallback volumes (flowdefaults): HPMS medians by lanes and setting, used by corridor and usdata at tier 4.
local S = {}

function S.table_shape_and_lookup()
  local fd = require('hwTraffic/flowdefaults')
  for class, t in pairs(fd.AADT) do
    for setting, r in pairs(t) do
      T.eq(#r, 6, class .. '/' .. setting .. ' has 6 lane counts')
      for i = 2, #r do T.ok(r[i] >= r[i - 1], class .. '/' .. setting .. ' grows with lanes at ' .. i) end
    end
    T.ok(t.urban[2] > t.rural[2], class .. ': urban busier than rural')
  end
  T.eq(fd.twoWay(2), fd.AADT.motorway.any[2], 'unknown setting -> any')
  T.eq(fd.twoWay(3, 'motorway', 'urban'), 82600, 'urban 3-lane motorway')
  T.eq(fd.twoWay(2, 'trunk', 'rural'), 8700, 'rural 2-lane trunk')
  T.eq(fd.twoWay(0.4), fd.AADT.motorway.any[1], 'fewer than 1 lane -> 1')
  local r = fd.AADT.motorway.any
  T.eq(fd.twoWay(8), r[6] + 2 * (r[6] - r[5]), 'past 6 lanes: extrapolated')
  T.eq(fd.twoWay(nil), r[2], 'no lane count -> 2')
  T.ok(fd.semiShare('motorway', 'rural') > fd.semiShare('motorway', 'urban'), 'rural motorways carry more semis')
end

function S.corridor_uses_it_without_data()
  local corridor = require('hwTraffic/corridor')
  local usdata = require('hwTraffic/usdata')
  local fd = require('hwTraffic/flowdefaults')
  local info = usdata.infoFromDemand({ demand = { tier = 4 }, cells = { lanes = { 3 } } }, 2026)
  T.eq(info.res, 'default', 'tier 4 is the default resolution')
  T.near(info.dirAadt, fd.twoWay(3) * 0.5, 1, 'one direction of the any-setting table')
  T.ok(corridor.DEFAULT_AADT_PER_LANE.urban, 'old table still there for old callers')
  T.eq(usdata.TIER.model, 3, 'flow-model runs feed the macro model like transfers')
  local s, g = usdata.score('model', 'state', 2024, 2026)
  T.eq(s, 60, 'model 15 + state profile 20 + age 25')
  T.eq(g, 'C', 'grade C')
end

return S
