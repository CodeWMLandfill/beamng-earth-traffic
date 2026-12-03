-- Gaps in the game's road graph (navgap.lua). I-90 Vantage drive 2026-12-03: BeamNG.Earth's graph leaves out
-- 75-150 m of I-90 at bridges; soft-body cars routed across them left the road.
local geo = require('hwTraffic/geo')
local navgap = require('hwTraffic/navgap')
local ground = require('hwTraffic/ground')

local S = {}

function S.gaps_are_found_and_routes_know_them()
  local savedVec = rawget(_G, 'vec3')
  if not savedVec then vec3 = function(x, y, z) return { x = x, y = y, z = z } end end
  ground.reset()
  navgap.reset()
  local pts = {}
  for y = 0, 5000, 100 do pts[#pts + 1] = { 0, y, 0 } end
  local cw = { id = 'EB', line = geo.polyline(pts) }
  -- the game's road follows our line except from y 2000 to 2125, where the nearest road is 100 m away
  local function closest(_, y) if y >= 2000 and y <= 2125 then return 100 end return 1.5 end
  for _ = 1, 100 do navgap.update(cw, 1800, 5, closest) end
  T.eq(navgap.first(cw, 1500, 1900), nil, 'no gap before it')
  local g = navgap.first(cw, 1500, 2600)
  T.ok(g and g >= 2000 and g <= 2025, 'the gap found where it starts: ' .. tostring(g))
  T.eq(navgap.first(cw, 2150, 2600), nil, 'and none after it')
  -- far from the player the game has no road graph (found nothing near = a false gap): such samples are not checked
  navgap.reset()
  local function graphNear(_, y) if math.abs(y - 1000) > 450 then return 300 end return 1.5 end
  for _ = 1, 200 do navgap.update(cw, 1000, 5, graphNear) end
  T.eq(navgap.first(cw, 0, 5000), nil, 'nothing beyond the road graph marked a gap')
  -- a sample found bad at the edge of the graph (still filling there) is checked again once the player is near
  navgap.reset()
  local filled = false
  local function filling(_, y) if y >= 1200 and y <= 1225 and not filled then return 50 end return 1.5 end
  for _ = 1, 100 do navgap.update(cw, 1000, 5, filling) end
  T.ok(navgap.first(cw, 1100, 1300), 'the edge sample first looked like a gap')
  filled = true
  for _ = 1, 100 do navgap.update(cw, 1150, 5, filling) end
  T.eq(navgap.first(cw, 1100, 1300), nil, 'and is road once checked from near')
  -- no road graph at all (a stock map without one): nothing is a gap
  navgap.reset()
  for _ = 1, 100 do navgap.update(cw, 1800, 5, function() return nil end) end
  T.eq(navgap.first(cw, 0, 5000), nil, 'no graph: no gaps')
  if not savedVec then vec3 = nil end
end

return S
