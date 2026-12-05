-- 0.4.1: cars swung round 90 degrees right after a swap (Aidan's video). The swap asked for gear 1 at motorway speed
-- (engine braking locked the driven wheels), and nothing caught a car that slewed in its first 2 s. Also the
-- watchdog re-parked the same parked cars every second.
local S = {}

local function setup()
  local E = require('engine_stub')
  local config = require('hwTraffic/config')
  local model = require('hwTraffic/model')
  local corridor = require('hwTraffic/corridor')
  local real = require('hwTraffic/real')
  local cw = T.straightCorridor(8000, 3, {})
  local cor = corridor.new('yaw', 'yaw')
  corridor.add(cor, cw)
  local W = model.new(cor, { hour = 3, seed = 1 })
  local ms = W.mic[cw.id]
  -- the line runs along +x; the car sits in lane 1 at s 2000
  local lat = require('hwTraffic/micro').laneLat(cw, 1, 2000)
  local veh = E.newVehicle(vec3(2000, -lat, 0.5), vec3(1, 0, 0), 27)
  local car = { id = 9001, s = 2002.3, len = 4.6, lane = 1, v = 27, v0f = 1 }
  local e = { vid = veh.id, car = car, state = 'bound', since = 0, routeT = -1e9,
    check = { t0 = require('hwTraffic/world').now() - 1, v = 27, x = 2000, y = -lat, dx = 1, dy = 0, frames = 4 } }
  real.byVid[veh.id] = e
  return E, config, real, ms, veh, e, car
end

function S.swap_prime_matches_gear_to_speed()
  local real = require('hwTraffic/real')
  local E = require('engine_stub')
  local config = require('hwTraffic/config')
  config.t.swapGearMatch = true
  local veh = E.newVehicle(vec3(0, 0, 0), vec3(1, 0, 0), 0)
  real.prime(veh, 29)
  local cmd = veh.cmds[#veh.cmds]
  T.ok(cmd:find('prime%(29%.000, "match"'), 'gear picked by speed in the car: ' .. cmd)
  T.ok(not cmd:find('prime%([%d%.]+, 1,'), 'never gear 1 at speed')
end

function S.gear_index_for_speed()
  local src = T.readFile('mod/lua/vehicle/extensions/hwTrafficVE.lua')
  local VE = assert(loadstring(src))()
  T.eq(VE.gearIndexFor(30, 6), 6, 'top gear at 108 km/h')
  T.eq(VE.gearIndexFor(2, 6), 1, 'first gear crawling')
  T.eq(VE.gearIndexFor(15, 8), 4, 'middle gear at 54 km/h')
end

function S.slewing_car_is_put_back_then_demoted()
  local E, config, real, ms, veh, e, car = setup()
  local failed
  real.onSwapFailed = function(c) failed = c end
  local by = require('hwTraffic/micro').sortLanes(ms)
  real.updateBound(e, ms, by, false)
  T.eq(real.stats.swapYaw or 0, 0, 'a car heading along the road is left alone')
  local tp0 = E.calls.teleport or 0
  veh.dir = vec3(0, 1, 0)                                  -- swung round 90 degrees
  -- in the first 0.15 s the heading is still the parked one (2026-12-03): no rescue then
  e.check.frames, e.check.t0 = 4, require('hwTraffic/world').now() - 0.05
  real.updateBound(e, ms, by, false)
  T.eq(real.stats.swapYaw or 0, 0, 'not judged in the first 0.15 s after the teleport')
  e.check.frames, e.check.t0 = 4, require('hwTraffic/world').now() - 1
  real.updateBound(e, ms, by, false)
  T.eq(real.stats.swapYaw, 1, 'slew detected')
  T.eq((E.calls.teleport or 0) - tp0, 1, 'car put back on its lane')
  T.ok(math.abs(veh.dir.x) > 0.99, string.format('heading along the road again (%.2f, %.2f)', veh.dir.x, veh.dir.y))
  local primed = false
  for _, c in ipairs(veh.cmds) do if c:find('hwTrafficVE.prime') then primed = true end end
  T.ok(primed, 'primed again after the rescue')
  for _ = 1, config.v.swapYawRetries do
    veh.dir = vec3(0, 1, 0); e.check.frames, e.check.t0 = 4, require('hwTraffic/world').now() - 1.1   -- unmoved since the rescue: judged after 1 s
    real.updateBound(e, ms, by, false)
  end
  T.ok(failed == car, 'after the retries the car goes back to a puppet')
  real.onSwapFailed = nil
end

function S.watchdog_does_not_repark_in_a_loop()
  local E = require('engine_stub')
  local real = require('hwTraffic/real')
  local world = require('hwTraffic/world')
  local veh = E.newVehicle(vec3(500, 500, 0), vec3(1, 0, 0), 0)
  local e = { vid = veh.id, state = 'parked', since = world.now() - 5 }
  local pool, byVid = real.pool, real.byVid
  real.pool, real.byVid = { e }, { [veh.id] = e }
  veh.active = false
  local n0 = real.stats.reparked
  -- the car never reached the graveyard spot (inactive cars may not take the teleport)
  for _ = 1, 5 do real.watchT = -1e9; real.update(0) end
  T.eq(real.stats.reparked - n0, 0, 'no re-park when the parked car simply stays where it is')
  veh.pos = vec3(5000, 500, 0)                             -- now the game really moves it
  real.watchT = -1e9; real.update(0)
  T.eq(real.stats.reparked - n0, 1, 'a real move is still caught')
  real.pool, real.byVid = pool, byVid
end

-- i405-reload 2026-12-03: the parked heading (149 deg) was still read up to 0.6 s after the teleport. A heading that
-- has not moved from its first reading is not judged before 1 s; one that turns is.
function S.stale_parked_heading_is_not_a_slew()
  local _, _, real, ms, veh, e = setup()
  local by = require('hwTraffic/micro').sortLanes(ms)
  local world = require('hwTraffic/world')
  veh.dir = vec3(-0.857, 0.515, 0)                        -- 149 deg off the road, the parked heading
  e.check = { t0 = world.now() - 0.5, v = 27, x = 2000, y = 0, dx = 1, dy = 0, frames = 4 }
  local n0 = real.stats.swapYaw or 0
  real.updateBound(e, ms, by, false)
  real.updateBound(e, ms, by, false)
  T.eq((real.stats.swapYaw or 0) - n0, 0, 'the same stale heading 0.5 s after the swap: no rescue')
  veh.dir = vec3(0, 1, 0)                                 -- it moves: now it is a real slew
  real.updateBound(e, ms, by, false)
  T.eq((real.stats.swapYaw or 0) - n0, 1, 'a heading that turns is judged')
  e.check = { t0 = world.now() - 1.2, v = 27, x = 2000, y = 0, dx = 1, dy = 0, frames = 4 }
  veh.dir = vec3(-0.857, 0.515, 0)
  real.updateBound(e, ms, by, false)
  T.eq((real.stats.swapYaw or 0) - n0, 2, 'after 1 s even an unmoved heading is judged')
end

-- Contrarian on the round 5 code #4: the keep timer (handed back hidden after stallForce_s) was never reset when the
-- player cleared: a later slew in the same check was hidden after the rest of the old timer
function S.keep_timer_resets_when_he_is_clear()
  local _, _, real, ms, veh, e = setup()
  local by = require('hwTraffic/micro').sortLanes(ms)
  local world = require('hwTraffic/world')
  local mode, got = 'keep', {}
  local cam = world.camera
  world.camera = function() return { x = 0, y = 5000, z = 1, fx = 0, fy = 1, fz = 0, cosHalfFov = 0.5 } end
  real.canHandBack = function(_, t) got[#got + 1] = t; return mode end
  local hid
  real.onSwapFailed = function(_, _, _, hide) hid = hide end
  veh.dir = vec3(0, 1, 0)
  e.check.frames, e.check.t0 = 4, world.now() - 1.2
  real.updateBound(e, ms, by, false)
  T.ok(e.check and e.check.keptSince, 'kept: the timer runs')
  e.check.keptSince = world.now() - 25
  mode = 'show'
  e.check.frames, e.check.t0 = 4, world.now() - 1.2
  real.updateBound(e, ms, by, false)
  T.ok(e.check and not e.check.keptSince, 'he is clear: the timer is reset')
  mode = 'keep'
  veh.dir = vec3(0, 1, 0)
  e.check.frames, e.check.t0, e.check.h0x = 4, world.now() - 1.2, nil
  real.updateBound(e, ms, by, false)
  T.ok(got[#got] < 1, 'a new keep starts from 0: ' .. tostring(got[#got]))
  T.ok(hid == nil, 'not hidden')
  real.canHandBack, real.onSwapFailed, world.camera = nil, nil, cam
  real.stats.swapYaw = nil
end

-- Contrarian on the round 5 code #3: a stalled soft body he is looking at was handed back hidden (it vanished in front
-- of him); while seen it is kept
function S.stalled_car_in_view_is_not_hidden()
  local real = require('hwTraffic/real')
  local world = require('hwTraffic/world')
  local saved = world.camera
  world.camera = function() return { x = 0, y = 0, z = 1, fx = 1, fy = 0, fz = 0, cosHalfFov = 0.5 } end
  local car = {}
  real.canHandBack = function() return 'hide' end
  T.eq(real.stallMode(car, { x = 6, y = 0, z = 1 }, 60), 'keep', 'in view 6 m ahead: kept')
  T.eq(real.stallMode(car, { x = -60, y = 0, z = 1 }, 1000), 'hide', 'behind the camera: hidden')
  -- contrarian on the round 6 code #2: a car against him is nearly always in view: kept for good, the stall again
  T.eq(real.stallMode(car, { x = 6, y = 0, z = 1 }, 10000), 'hide', 'in view but stalled for good: hidden in the end')
  real.canHandBack = function() return 'show' end
  T.eq(real.stallMode(car, { x = 6, y = 0, z = 1 }, 1000), 'show', 'he is clear: handed back as usual')
  real.canHandBack = nil
  T.eq(real.stallMode(car, { x = 6, y = 0, z = 1 }, 1000), 'show', 'no hook: handed back')
  world.camera = saved
end

-- contrarian on the round 6 code #6: the keep timer was not reset when the car came back to the road heading by itself
function S.keep_timer_resets_when_the_car_straightens()
  local _, _, real, ms, veh, e = setup()
  local by = require('hwTraffic/micro').sortLanes(ms)
  local world = require('hwTraffic/world')
  local cam = world.camera
  world.camera = function() return { x = 0, y = 5000, z = 1, fx = 0, fy = 1, fz = 0, cosHalfFov = 0.5 } end
  real.canHandBack = function() return 'keep' end
  veh.dir = vec3(0, 1, 0)
  e.check.frames, e.check.t0 = 4, world.now() - 1.2
  real.updateBound(e, ms, by, false)
  T.ok(e.check and e.check.keptSince, 'kept: the timer runs')
  veh.dir = vec3(1, 0, 0)
  e.check.frames, e.check.t0 = 4, world.now() - 1.2
  real.updateBound(e, ms, by, false)
  T.ok(not (e.check and e.check.keptSince), 'back on the road heading: timer reset')
  real.canHandBack, world.camera = nil, cam
  real.stats.swapYaw = nil
end

-- contrarian on the round 7 code #4: a car rocking round the limit (pinned against him) reset the timer on every frame
-- just under it and was kept for good
function S.keep_timer_holds_while_rocking_round_the_limit()
  local _, config, real, ms, veh, e = setup()
  local by = require('hwTraffic/micro').sortLanes(ms)
  local world = require('hwTraffic/world')
  local cam = world.camera
  world.camera = function() return { x = 0, y = 5000, z = 1, fx = 0, fy = 1, fz = 0, cosHalfFov = 0.5 } end
  real.canHandBack = function() return 'keep' end
  local lim = math.rad(config.v.swapYawLimit_deg)
  veh.dir = vec3(math.cos(lim + 0.05), math.sin(lim + 0.05), 0)
  e.check.frames, e.check.t0 = 4, world.now() - 1.2
  real.updateBound(e, ms, by, false)
  T.ok(e.check and e.check.keptSince, 'kept: the timer runs')
  veh.dir = vec3(math.cos(lim - 0.03), math.sin(lim - 0.03), 0)
  real.updateBound(e, ms, by, false)
  T.ok(e.check and e.check.keptSince, 'a frame just under the limit does not reset it')
  real.canHandBack, world.camera = nil, cam
  real.stats.swapYaw = nil
end

-- contrarian on the round 8 code #4: a car that stayed between limit-5 and the limit for a long time carried the old
-- timer over; under the limit for over 1 s resets it
function S.keep_timer_resets_after_a_second_under_the_limit()
  local _, config, real, ms, veh, e = setup()
  local by = require('hwTraffic/micro').sortLanes(ms)
  local world = require('hwTraffic/world')
  local cam = world.camera
  world.camera = function() return { x = 0, y = 5000, z = 1, fx = 0, fy = 1, fz = 0, cosHalfFov = 0.5 } end
  real.canHandBack = function() return 'keep' end
  local lim = math.rad(config.v.swapYawLimit_deg)
  veh.dir = vec3(math.cos(lim + 0.05), math.sin(lim + 0.05), 0)
  e.check.frames, e.check.t0 = 4, world.now() - 1.2
  real.updateBound(e, ms, by, false)
  T.ok(e.check and e.check.keptSince, 'kept: the timer runs')
  e.check.overT = world.now() - 2
  veh.dir = vec3(math.cos(lim - 0.03), math.sin(lim - 0.03), 0)
  real.updateBound(e, ms, by, false)
  T.ok(e.check and not e.check.keptSince, 'under the limit for 2 s: reset')
  real.canHandBack, world.camera = nil, cam
  real.stats.swapYaw = nil
end

return S
