-- Road height profile (ground.lua): puppets must sit on the road, never on an overpass or a gantry above it, even
-- when the corridor line's own heights are far off (a pack built without --elev). v1 test feedback: "puppets in the
-- sky".
local geo = require('hwTraffic/geo')
local ground = require('hwTraffic/ground')

local S = {}

-- a road climbing 4 % northwards, an overpass deck 7 m above it at y 600..620 and a sign gantry 6 m up at y 1200
local function roadZ(y) return 0.04 * y end
local function surfaceBelow(p)
  local hits = { roadZ(p.y) }
  if p.y >= 600 and p.y <= 620 then hits[#hits + 1] = roadZ(p.y) + 7 end
  if p.y >= 1200 and p.y <= 1201 then hits[#hits + 1] = roadZ(p.y) + 6 end
  local best = -1e10
  for _, h in ipairs(hits) do if h <= p.z and h > best then best = h end end
  return best
end

function S.profile_follows_the_road_not_the_overpass()
  local saved = rawget(_G, 'be')
  local savedVec = rawget(_G, 'vec3')
  be = { getSurfaceHeightBelow = function(_, p) return surfaceBelow(p) end }
  if not savedVec then vec3 = function(x, y, z) return { x = x, y = y, z = z } end end
  -- the line's heights are 30 m too low (no elevations in the pack)
  local pts = {}
  for y = 0, 2000, 50 do pts[#pts + 1] = { 0, y, -30 } end
  local cw = { id = 'NB', line = geo.polyline(pts) }
  ground.reset()
  local now = 0
  local i0 = ground.seed(cw, 100, roadZ(100) + 0.5, now)       -- player's car at s 100
  for _ = 1, 20 do ground.update(cw, i0, 1800, 200, now, 40) end
  local worst, at = 0, 0
  for s = 0, 1800, 5 do
    local z = ground.at(cw, s)
    T.ok(z, 'profile covers s ' .. s)
    local e = math.abs(z - roadZ(s))
    if e > worst then worst, at = e, s end
  end
  T.ok(worst < 0.5, string.format('profile on the road everywhere: worst %.2f m at s %d', worst, at))
  -- a car under the overpass: the per-car ray must not climb onto the deck
  local car = { s = 612, len = 4.6 }
  local z = ground.carZ(cw, car, 0, 610, -30, true)
  T.ok(math.abs(z - roadZ(610)) < 0.5, string.format('car under the overpass on the road: %.2f vs %.2f', z, roadZ(610)))
  print(string.format('      ground: %d rays, %d estimated, worst error %.2f m', ground.stats.rays, ground.stats.estimated, worst))
  be = saved
  if not savedVec then vec3 = nil end
end

-- v1 test feedback: "cars jumping up and down, in and out of the ground". The per-car ray alternates between the
-- road mesh and the terrain 0.5 m under it, and some rays miss: the drawn height must stay steady. Past the end
-- of the profile a car keeps the nearest profile height instead of dropping to the line height 30 m below.
function S.car_height_is_steady()
  local saved = rawget(_G, 'be')
  local savedVec = rawget(_G, 'vec3')
  local n = 0
  be = { getSurfaceHeightBelow = function(_, p)
    n = n + 1
    if n % 3 == 0 then return -1e10 end
    return roadZ(p.y) - ((n % 2 == 0) and 0.5 or 0)
  end }
  if not savedVec then vec3 = function(x, y, z) return { x = x, y = y, z = z } end end
  local pts = {}
  for k = 0, 40 do pts[#pts + 1] = { 0, k * 50, 0.04 * k * 50 - 30 } end
  local cw = { id = 'NB', line = geo.polyline(pts) }
  ground.reset()
  local i0 = ground.seed(cw, 500, roadZ(500), 0)
  ground.update(cw, i0, 400, 400, 0, 1000)
  local car = { s = 700, len = 4.6 }
  local last, worst = nil, 0
  for f = 1, 200 do
    car.s = 700 + f * 0.5
    local x, y = geo.sample(cw.line, car.s, 0)
    local z = ground.carZ(cw, car, x, y, 0, f % 5 == 0) - roadZ(y)
    if last then worst = math.max(worst, math.abs(z - last)) end
    last = z
  end
  T.ok(worst < 0.25, string.format('height above the road changes at most %.2f m between frames', worst))
  -- past the profile's far end (it reaches s 900): the profile goes on at its grade (0.7.1; it used to be held
  -- flat), not the line height (30 m low)
  car.s = 1000
  local zEnd = ground.rawCarZ(cw, car, 0, 1000, roadZ(1000) - 30, false)
  T.ok(math.abs(zEnd - roadZ(1000 - 2.3)) < 1.5, string.format('past the end: %.1f (road there %.1f)', zEnd, roadZ(997.7)))
  be = saved
  if not savedVec then vec3 = nil end
end

-- 0.7.0-test: "LOD 1 cars bouncing way up and down". Whatever the height source does (here it flips 3 m up and
-- down every other frame), the drawn height moves no faster than a car can climb.
function S.drawn_height_is_rate_limited()
  local car = { v = 30 }
  local t, last, worst = 0, nil, 0
  for f = 1, 120 do
    t = t + 1 / 60
    local z = ground.limit(car, 10 + ((f % 2 == 0) and 3 or 0), t)
    if last then worst = math.max(worst, math.abs(z - last)) end
    last = z
  end
  local maxStep = (30 * ground.RATE_GRADE + ground.RATE_BASE) / 60
  T.ok(worst <= maxStep + 1e-9, string.format('at most %.3f m per frame, saw %.3f', maxStep, worst))
  -- a car shown again after a pause, or a jump past SNAP_M, is put there at once
  T.eq(ground.limit(car, 50, t + 5), 50, 'shown again: no glide')
  T.eq(ground.limit(car, 10, t + 5 + 1 / 60), 10, 'jump past SNAP_M: no glide')
end

-- 0.7.0-test: "soft-body cars spawn above the ground and fall down". The teleport height comes from the model's own
-- ride height (reference node above the bottom of its bounding box), not a fixed 0.5 m.
function S.swap_uses_the_model_ride_height()
  require('engine_stub')
  local real = require('hwTraffic/real')
  local world = require('hwTraffic/world')
  local E = require('engine_stub')
  local veh = E.newVehicle(vec3(0, 0, 100.9), vec3(0, 1, 0), 0)
  veh.half = { 1.2, 6, 1.9 }
  veh.getSpawnWorldOOBB = function()
    return { getCenter = function() return vec3(0, 0, 101.9) end, getHalfExtents = function() return vec3(1.2, 6, 1.9) end }
  end
  T.near(world.vehRefClear(veh), 0.9, 1e-6, 'ref node 0.9 m above the tyres')
  local e = { clear = 0.5 }
  T.near(real.clearOf(e, veh), 0.9 + real.SWAP_GAP, 1e-6, 'teleport puts the tyres just on the road')
  local e2 = { clear = 0.5 }
  T.near(real.clearOf(e2, { getSpawnWorldOOBB = function() error('no box') end, getPosition = function() return vec3(0, 0, 0) end }),
    0.5, 1e-6, 'no box: the old clearance')
end

return S
