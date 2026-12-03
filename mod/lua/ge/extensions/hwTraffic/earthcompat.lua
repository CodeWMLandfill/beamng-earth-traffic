-- hwTraffic earthcompat: our parked pool vehicles kept out of BeamNG.Earth's player-car handling (2026-12-03).
--
-- Official BeamNG.Earth (beamngEarth/collisionfoci.lua vehicles()) counts every vehicle that is neither in the game's
-- traffic list nor parked by gameplay_parking as a 'player' car. Our pool (fleet.lua) is neither, so:
--   * every parked pool car was a collision focus: Earth made terrain patches, roads and solid trees round each and
--     reloaded collision for them (the "Physics collision reloading" lines and Earth's farcars/roads hitches);
--   * beamngEarth/farcars.lua saved and DELETED each one once it was 2.5 km from the player for 5 s (game log "far
--     car: state not saved, kept: <vid>" for the semis it could not save). After two minutes of driving the pool was
--     gone: no soft bodies, and no LOD 0 (its models come from the pool cars) for the rest of the session (harness
--     batch 2026-12-03 11:25: bound 13 -> 0 from 105 s, near 14 -> 0 from 150 s, both 0 in every later suite).
-- Earth leaves out its walker and the game's prop vehicles (collisionfoci.isProp). We wrap isProp so that a pool car
-- not on the road (parked, standby, new) and its trailer count as props too. A bound car stays a normal vehicle: it
-- drives on Earth's ground near the player. Guarded: nothing happens without that module, and the wrapper asks the
-- live real.lua each call (a reloaded or unloaded mod is never consulted through a stale table).
local M = {}

M.wrapped = nil          -- the collisionfoci table we wrapped
M.stats = { hidden = 0 }

local ON_ROAD = { bound = true, binding = true, arming = true }

-- Is vehicle id one of our pool cars that Earth should not treat as a player car?
function M.offRoadPool(id)
  local real = package.loaded['hwTraffic/real']
  local config = package.loaded['hwTraffic/config']
  if not (real and config and config.modEnabled ~= false and config.t.earthHidePool ~= false) then return false end
  local e = real.byVid and real.byVid[id]
  if not e and real.byTrailer then e = real.byTrailer[id] end
  if not e or e.state == 'lost' then return false end
  return not ON_ROAD[e.state]
end

-- Called about once a second (main.lua): wrap Earth's isProp once it is loaded.
function M.update()
  local cf = package.loaded['beamngEarth/collisionfoci']
  if type(cf) ~= 'table' or type(cf.isProp) ~= 'function' or cf == M.wrapped then return end
  if cf.__hwTrafficProp then M.wrapped = cf; return end
  local orig = cf.isProp
  cf.isProp = function(o)
    local okI, id = pcall(function() return o:getId() end)
    if okI and id and M.offRoadPool(id) then M.stats.hidden = M.stats.hidden + 1; return true end
    return orig(o)
  end
  cf.__hwTrafficProp = true
  M.wrapped = cf
  local diag = package.loaded['hwTraffic/diag']
  if diag then diag.log('I', 'earth', 'parked pool cars left out of BeamNG.Earth player-car handling (collisionfoci.isProp)') end
end

return M
