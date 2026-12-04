-- lanefix.lua: our lanes follow the game's road centre (owner 2026-12-04: "cars not lined up in the lanes")
local geo = require('hwTraffic/geo')
local lanefix = require('hwTraffic/lanefix')

local S = {}

function S.offset_follows_the_game_road_and_ignores_crossings()
  local savedVec, savedMap = rawget(_G, 'vec3'), rawget(_G, 'map')
  if not savedVec then vec3 = function(x, y, z) return { x = x, y = y, z = z } end end
  -- our line runs north along x = 0; the game road lies 1.2 m east (right of travel) up to y 500, then a crossing
  -- road (along x) is the closest edge at y 500..550, then the game road is 9 m off (another road: not used)
  local nodes = { cA = { pos = { x = -50, y = 525, z = 0 } }, cB = { pos = { x = 50, y = 525, z = 0 } } }
  for y = 0, 2000, 50 do nodes[y] = { pos = { x = (y < 600) and 1.2 or 9, y = y, z = 0 } } end
  map = { getMap = function() return { nodes = nodes } end,
    findClosestRoad = function(p)
      if p.y >= 500 and p.y <= 550 then return 'cA', 'cB', 0 end
      local a = math.max(0, math.min(1950, math.floor(p.y / 50) * 50))
      return a, a + 50, 0
    end }
  local pts = {}
  for y = 0, 2000, 50 do pts[#pts + 1] = { 0, y, 0 } end
  local cw = { id = 'NB', line = geo.polyline(pts) }
  lanefix.reset()
  for _ = 1, 20 do lanefix.update(cw, 300, 10) end
  T.near(lanefix.at(cw, 300), 1.2, 0.05, 'game road 1.2 m right of our line')
  T.near(lanefix.at(cw, 525), 0, 0.05, 'a crossing road is not used')
  T.near(lanefix.at(cw, 1500), 0, 0.05, 'unknown: no shift')
  lanefix.ON = false
  T.near(lanefix.at(cw, 300), 0, 0.01, 'switched off')
  lanefix.ON = true
  map = savedMap
  if not savedVec then vec3 = nil end
end

return S
