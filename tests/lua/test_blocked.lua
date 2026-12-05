-- Contrarian review 2 (2026-12-04) #4: real.blockedAt took the player as a road-aligned box 2.0 m wide. A player
-- angled to the road (on the shoulder, in a spin) reaches further sideways (and along): a forced stand-in set down
-- 0.3 m beside the road-aligned box landed inside him. The player is now his real oriented box.
local S = {}

local function setup(px, py, pdx, pdy)
  require('engine_stub')
  local world = require('hwTraffic/world')
  local real = require('hwTraffic/real')
  local saved = { world.playerVehicle, world.vehCentre, world.vehLength, world.vehPose, world.vehWidth }
  local pv = { pos = vec3(px, py, 0), dir = vec3(pdx, pdy, 0) }
  world.playerVehicle = function() return pv end
  world.vehCentre = function(veh) return veh.pos end
  world.vehLength = function() return 4.6 end
  world.vehWidth = function() return 1.9 end
  world.vehPose = function(veh) return veh.pos, vec3(0, 0, 0), veh.dir, vec3(0, 0, 1) end
  local pool = real.pool
  real.pool = {}
  return real, function()
    world.playerVehicle, world.vehCentre, world.vehLength, world.vehPose, world.vehWidth = saved[1], saved[2], saved[3],
      saved[4], saved[5]
    real.pool = pool
  end
end

function S.forced_stand_in_beside_an_angled_player_is_blocked()
  -- the player at the origin, 25 degrees to the road; a stand-in along the road 2.6 m to his side
  local a = math.rad(25)
  local real, restore = setup(0, 0, math.cos(a), math.sin(a))
  local config = require('hwTraffic/config')
  local who = real.blockedAt(0, 2.6, 1, 0, 4.6, 1.9, nil, config.v.forcedSpacing_m)
  T.eq(who, 'player', 'the angled player reaches 1.8 m to the side: a stand-in at 2.6 m would touch him')
  restore()
end

function S.forced_stand_in_beside_a_straight_player_is_allowed()
  local real, restore = setup(0, 0, 1, 0)
  local config = require('hwTraffic/config')
  T.eq(real.blockedAt(0, 3.4, 1, 0, 4.6, 1.9, nil, config.v.forcedSpacing_m), nil, 'the next lane over is fine')
  restore()
end

function S.forced_stand_in_ahead_of_an_angled_player_is_blocked()
  -- 40 degrees: his front corner reaches 2.3 cos40 + 0.95 sin40 = 2.37 m ahead; a stand-in whose rear is 3.0 m ahead
  -- of his centre is 0.6 m clear of it, under the forced spacing (1.0 m)
  local a = math.rad(40)
  local real, restore = setup(0, 0, math.cos(a), math.sin(a))
  local config = require('hwTraffic/config')
  T.eq(real.blockedAt(3.0 + 2.3, 0, 1, 0, 4.6, 1.9, nil, config.v.forcedSpacing_m), 'player', 'his front corner is near')
  restore()
end

return S
