-- 0.4 fixes: real-car routes never use a node of a road crossing on a bridge (cars turned 90 degrees), and far
-- impostors do not jump when their cell's speed changes (they flashed).
local S = {}

function S.route_skips_the_overpass_node()
  local E = require('engine_stub')
  local corridor = require('hwTraffic/corridor')
  local real = require('hwTraffic/real')
  local cw = corridor.buildCarriageway({ id = 'NB', points = { { 0, 0, 0 }, { 0, 10000, 0 } }, lanes = 3, speed_kmh = 100, ramps = {} })
  local veh = E.newVehicle(vec3(0, 4900, 0.5), vec3(0, 1, 0), 27)
  local sent = {}
  local q = veh.queueLuaCommand
  veh.queueLuaCommand = function(self, cmd) sent[#sent + 1] = cmd; if q then return q(self, cmd) end end
  local car = { s = 4900, len = 4.6, lane = 1, v = 27, v0f = 1 }
  local e = { vid = veh.id, car = car, routeT = -1e9 }
  real.route(e, cw, true)
  local cmd = sent[#sent]
  T.ok(cmd and cmd:find('driveUsingPath'), 'a route was sent: ' .. tostring(cmd))
  T.ok(not cmd:find('xo'), 'no bridge node in the route: ' .. cmd)
  T.ok(cmd:find('nb5'), 'mainline nodes used: ' .. cmd)
  -- (the stub's findClosestRoad measures in 3D since 2026-12-03 (the game's takes a 3D point; assumed 3D), so the overpass is not even
  -- offered here; the rejection itself is what keeps 'xo' out when the game offers it)
end

function S.impostors_do_not_jump_when_speed_changes()
  local config = require('hwTraffic/config')
  local corridor = require('hwTraffic/corridor')
  local model = require('hwTraffic/model')
  local world = require('hwTraffic/world')
  local impostors = require('hwTraffic/impostors')
  config.v.cell_m = 200
  local cw = T.straightCorridor(8000, 3, {}, { demand = { aadt = 150000 } })
  local cor = corridor.new('imp', 'imp')
  corridor.add(cor, cw)
  local W = model.new(cor, { hour = 8, seed = 3 })
  model.warmStart(W, 0.5)
  local pts = {}
  local box, sph = world.drawBox, world.drawSphere
  world.drawBox = function(x, y) pts[#pts + 1] = { x, y } end
  world.drawSphere = function(x, y) pts[#pts + 1] = { x, y } end
  local cam = { x = 4000, y = -30, z = 20, fx = 1, fy = 0, fz = 0, cosHalfFov = 0.5 }
  local function frame(t) pts = {}; impostors.update(W, cam, nil, false, {}, t); return pts end
  local t = 5000
  frame(t)
  local a = frame(t + 1 / 60)
  for i = 1, W.mac[cw.id].n do W.mac[cw.id].v[i] = W.mac[cw.id].v[i] + 0.5 end     -- every cell 0.5 m/s faster
  local b = frame(t + 2 / 60)
  world.drawBox, world.drawSphere = box, sph
  T.ok(#a > 50 and #a == #b, string.format('same impostors drawn: %d then %d', #a, #b))
  local worst = 0
  for i = 1, #a do
    local d = math.sqrt((a[i][1] - b[i][1]) ^ 2 + (a[i][2] - b[i][2]) ^ 2)
    if d > worst then worst = d end
  end
  T.ok(worst < 2, string.format('largest impostor move in one frame %.1f m', worst))
end

-- 0.6: LOD 2's range follows its count cap (nearest first): heavy traffic pulls it in, light traffic lets it out to
-- the max (Aidan: rural roads up to 10 km, a busy city a few km)
function S.lod2_range_adapts_to_traffic()
  local config = require('hwTraffic/config')
  local corridor = require('hwTraffic/corridor')
  local model = require('hwTraffic/model')
  local world = require('hwTraffic/world')
  local impostors = require('hwTraffic/impostors')
  config.v.cell_m = 200
  config.t.adaptiveRange = true
  local cull0 = config.t.viewCull
  config.t.viewCull = false     -- the cap and range logic alone (culling: see lod2_draws_only_what_the_camera_sees)
  local box, sph = world.drawBox, world.drawSphere
  world.drawBox, world.drawSphere = function() end, function() end
  local cap0, rng0 = config.v.impostorCap, config.v.impostorRangeDay_m
  config.v.impostorCap, config.v.impostorRangeDay_m = 600, 10000
  local function run(aadt, hour)
    local cw = T.straightCorridor(24000, 3, {}, { demand = { aadt = aadt } })
    local cor = corridor.new('r' .. aadt, 'r' .. aadt)
    corridor.add(cor, cw)
    local W = model.new(cor, { hour = hour, seed = 3 })
    model.warmStart(W, 0.5)
    impostors.effRange = nil
    local cam = { x = 12000, y = -30, z = 20, fx = 1, fy = 0, fz = 0, cosHalfFov = 0.5 }
    for f = 1, 400 do impostors.update(W, cam, nil, false, {}, 5000 + f / 60) end
    return impostors.stats.range, impostors.stats.drawn
  end
  local cityR, cityN = run(200000, 8)
  local ruralR, ruralN = run(8000, 12)
  world.drawBox, world.drawSphere = box, sph
  config.v.impostorCap, config.v.impostorRangeDay_m = cap0, rng0
  config.t.viewCull = cull0
  print(string.format('      LOD 2 range: busy road %.1f km (%d cars), quiet road %.1f km (%d cars)', cityR / 1000, cityN,
    ruralR / 1000, ruralN))
  T.ok(cityR < 8000 and cityN <= 600 and cityN > 500, string.format('busy road: range pulled in to fit the cap (%.0f m, %d cars)', cityR, cityN))
  T.ok(ruralR > 9000 and ruralN > 0 and ruralN < 600, 'quiet road: range out to the max, under the cap')
  T.ok(cityR < ruralR, 'range shrinks with traffic')
end

-- 2026-12-03 view culling: LOD 2 cars behind the camera (beyond 400 m) are not drawn and free the cap for the view
function S.lod2_draws_only_what_the_camera_sees()
  local config = require('hwTraffic/config')
  local corridor = require('hwTraffic/corridor')
  local model = require('hwTraffic/model')
  local world = require('hwTraffic/world')
  local impostors = require('hwTraffic/impostors')
  config.v.cell_m = 200
  local cw = T.straightCorridor(8000, 3, {}, { demand = { aadt = 60000 } })
  local cor = corridor.new('cull', 'cull')
  corridor.add(cor, cw)
  local W = model.new(cor, { hour = 12, seed = 3 })
  model.warmStart(W, 0.5)
  local pts = {}
  local box, sph = world.drawBox, world.drawSphere
  world.drawBox = function(x, y) pts[#pts + 1] = { x, y } end
  world.drawSphere = function(x, y) pts[#pts + 1] = { x, y } end
  local cam = { x = 4000, y = -30, z = 20, fx = 1, fy = 0, fz = 0, cosHalfFov = 0.5 }
  local function count()
    pts = {}
    impostors.effRange = nil
    impostors.update(W, cam, nil, false, {}, 5000)
    local ahead, behind = 0, 0
    for _, p in ipairs(pts) do
      if p[1] > cam.x + 400 then ahead = ahead + 1 elseif p[1] < cam.x - 400 then behind = behind + 1 end
    end
    return ahead, behind
  end
  local saved = config.t.viewCull
  config.t.viewCull = false
  local a0, b0 = count()
  config.t.viewCull = true
  local a1, b1 = count()
  cam.fz = -0.99; cam.fx = 0.1                       -- looking straight down: nothing culled
  local _, b2 = count()
  config.t.viewCull = saved
  world.drawBox, world.drawSphere = box, sph
  T.ok(b0 > 10 and a0 > 10, string.format('without culling both ways are drawn: %d ahead, %d behind', a0, b0))
  T.eq(b1, 0, 'with culling nothing far behind the camera')
  T.ok(a1 >= a0, string.format('and at least as much ahead: %d (was %d)', a1, a0))
  T.ok(b2 > 10, 'looking down: nothing culled')
end

return S
