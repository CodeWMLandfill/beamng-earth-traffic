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
  T.ok((real.badWhy or {})['crossing road'] or (real.badWhy or {})['other level'], 'the bridge node was rejected')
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

return S
