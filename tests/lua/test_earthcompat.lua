-- 2026-12-03 harness batch: BeamNG.Earth counted our parked pool cars as player cars, made collision round each and
-- deleted them 2.5 km from the player (farcars.lua). earthcompat wraps Earth's collisionfoci.isProp so that they are
-- left out, and only they.
local real = require('hwTraffic/real')
local earthcompat = require('hwTraffic/earthcompat')

local S = {}

local function obj(id) return { getId = function() return id end } end

function S.parked_pool_cars_are_props_for_earth()
  local seen = {}
  local cf = { isProp = function(o) seen[#seen + 1] = o:getId(); return o:getId() == 99 end }
  package.loaded['beamngEarth/collisionfoci'] = cf
  local saved, savedT = real.byVid, real.byTrailer
  real.byVid = { [10] = { state = 'parked' }, [11] = { state = 'bound' }, [12] = { state = 'standby' },
    [13] = { state = 'lost' } }
  real.byTrailer = { [20] = { state = 'parked' }, [21] = { state = 'bound' } }
  earthcompat.update()
  earthcompat.update()     -- wrapped once only
  T.ok(cf.isProp(obj(10)), 'parked pool car is a prop')
  T.ok(cf.isProp(obj(12)), 'standby pool car is a prop')
  T.ok(cf.isProp(obj(20)), 'trailer of a parked semi is a prop')
  T.ok(not cf.isProp(obj(11)), 'a bound car stays a vehicle')
  T.ok(not cf.isProp(obj(21)), 'the trailer of a bound semi stays a vehicle')
  T.ok(not cf.isProp(obj(13)), 'a lost car is not ours')
  T.ok(not cf.isProp(obj(5)), 'another car: Earth decides')
  T.ok(cf.isProp(obj(99)), "Earth's own props still props")
  T.eq(#seen, 5, 'the original isProp asked for every car not ours to hide')
  real.byVid, real.byTrailer = saved, savedT
  package.loaded['beamngEarth/collisionfoci'] = nil
end

return S
