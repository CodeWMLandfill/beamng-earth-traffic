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

return S
