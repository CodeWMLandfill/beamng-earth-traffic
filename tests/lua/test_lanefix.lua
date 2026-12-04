-- lanefix.lua: model cars drawn on the game AI's lanes (owner 2026-12-04, twice: "cars not lined up in the lanes";
-- "snap cars to Earth's lanes, the same lane data BeamNG's own AI drives on"). The game's lanes: per graph edge its
-- half width (inRadius / outRadius) and lanes string ('+' along in -> out), the AI on the 2r / #lanes strips.
local geo = require('hwTraffic/geo')
local lanefix = require('hwTraffic/lanefix')
local micro = require('hwTraffic/micro')

local S = {}

-- our carriageway: north along x = 0, n lanes all along
local function ourCw(n, id)
  local pts = {}
  for y = 0, 2000, 50 do pts[#pts + 1] = { 0, y, 0 } end
  local line = geo.polyline(pts)
  local cells = { n = 40, len = 50, lanes = {} }
  for i = 1, 40 do cells.lanes[i] = n end
  return { id = id or 'NB', line = line, cells = cells, ramps = {} }
end

-- a graph of straight edges every 50 m: { x = centre x, r = half width, lanes = '+++', oneWay, north = true }
local function graph(roads)
  local nodes = {}
  for k, rd in ipairs(roads) do
    for y = 0, 2000, 50 do
      nodes[k .. ':' .. y] = { pos = { x = rd.x, y = y, z = 0 }, radius = rd.r, links = {} }
    end
    for y = 0, 1950, 50 do
      local a, b = k .. ':' .. y, k .. ':' .. (y + 50)
      local inN = rd.north and a or b
      local outN = inN == a and b or a
      local e = { inNode = inN, outNode = outN, lanes = rd.lanes, oneWay = rd.oneWay, inRadius = rd.r, outRadius = rd.r }
      nodes[a].links[b] = e
      nodes[b].links[a] = e
    end
  end
  local function closest(p)
    local best, bd
    for k, rd in ipairs(roads) do
      if not rd.hidden then
        local d = math.abs(p.x - rd.x)
        if not bd or d < bd then best, bd = k, d end
      end
    end
    if not best then return nil end
    local y0 = math.max(0, math.min(1950, math.floor(p.y / 50) * 50))
    return best .. ':' .. y0, best .. ':' .. (y0 + 50), bd
  end
  return { getMap = function() return { nodes = nodes } end, findClosestRoad = closest }
end

local function withStubs(m, fn)
  local savedVec, savedMap = rawget(_G, 'vec3'), rawget(_G, 'map')
  if not savedVec then rawset(_G, 'vec3', function(x, y, z) return { x = x, y = y, z = z } end) end
  rawset(_G, 'map', m)
  lanefix.reset()
  local ok, err = pcall(fn)
  rawset(_G, 'map', savedMap)
  if not savedVec then rawset(_G, 'vec3', nil) end
  lanefix.reset()
  if not ok then error(err, 0) end
end

-- where micro draws a car of lane `lane` at s: its x (our line runs along x = 0, so x is m right of travel)
local function drawnX(cw, lane, s)
  local lat = micro.laneLat(cw, lane, s)
  local d = { s = s + 2.3, sPrev = s + 2.3, lat = lat, latPrev = lat, len = 4.6 }
  local x = micro.pose({ cw = cw }, d, 1)
  return x
end

local function settle(cw, s)
  for _ = 1, 200 do lanefix.update(cw, s, 50, nil, 0.1) end
end

-- 3 lanes of 3.6 m in the game, centre 1.0 m right of our line; ours 3 x 3.65: every lane on the game's lane
function S.cars_drawn_on_the_game_lane_centres()
  local cw = ourCw(3)
  withStubs(graph({ { x = 1.0, r = 5.4, lanes = '+++', oneWay = true, north = true } }), function()
    settle(cw, 500)
    -- game lanes (m right of our line), left to right: 1 - 5.4 + 1.8 = -2.6, 1.0, 4.6; our lane 0 is the rightmost
    T.near(drawnX(cw, 0, 500), 4.6, 0.05, 'lane 0 on the game\'s right lane')
    T.near(drawnX(cw, 1, 500), 1.0, 0.05, 'lane 1 on the game\'s middle lane')
    T.near(drawnX(cw, 2, 500), -2.6, 0.05, 'lane 2 on the game\'s left lane')
  end)
end

-- the game counts an auxiliary lane on the right (4 lanes, OSM lanes=4 at an on-ramp) where we keep 3 through lanes:
-- our lanes on its three left lanes (the median side), not centred across four
function S.extra_game_lane_on_the_right_keeps_our_lanes_left_aligned()
  local cw = ourCw(3)
  withStubs(graph({ { x = 1.8, r = 7.3, lanes = '++++', oneWay = true, north = true } }), function()
    settle(cw, 500)
    local w = 2 * 7.3 / 4
    local left = 1.8 - 7.3 + w / 2
    T.near(drawnX(cw, 2, 500), left, 0.05, 'our left lane on the game\'s left lane')
    T.near(drawnX(cw, 0, 500), left + 2 * w, 0.05, 'our right lane on the game\'s third lane, not the aux lane')
  end)
end

-- the other carriageway (one-way the other way) lies nearer our centre line than our own does: never used
function S.opposite_carriageway_is_never_used()
  local cw = ourCw(3)
  withStubs(graph({ { x = -1.0, r = 5.4, lanes = '+++', oneWay = true, north = false },
                    { x = 3.0, r = 5.4, lanes = '+++', oneWay = true, north = true } }), function()
    settle(cw, 500)
    T.near(drawnX(cw, 0, 500), 3.0 + 3.6, 0.05, 'lane 0 on our own carriageway\'s right lane')
    T.near(drawnX(cw, 2, 500), 3.0 - 3.6, 0.05, 'lane 2 on our own carriageway\'s left lane')
  end)
end

-- a two-way road ('--++', right-hand traffic): our direction's lanes are the '+' ones, on the right
function S.two_way_road_uses_our_direction_lanes()
  local cw = ourCw(2)
  withStubs(graph({ { x = -3.6, r = 7.2, lanes = '--++', oneWay = false, north = true } }), function()
    settle(cw, 500)
    T.near(drawnX(cw, 0, 500), -3.6 + 5.4, 0.05, 'lane 0 on the right-hand lane')
    T.near(drawnX(cw, 1, 500), -3.6 + 1.8, 0.05, 'lane 1 on the inner lane of our direction')
  end)
  -- the same road driven the other way (our travel against in -> out): our lanes are the '-' ones
  local cw2 = ourCw(2, 'SB')
  withStubs(graph({ { x = -3.6, r = 7.2, lanes = '--++', oneWay = false, north = false } }), function()
    settle(cw2, 500)
    T.near(drawnX(cw2, 0, 500), -3.6 + 5.4, 0.05, 'against in -> out: lane 0 on its right lane')
  end)
end

-- BeamNG.Earth streams the graph in round the player: a sample looked at before it arrived is looked at again
-- (0.9.3 kept it unknown for good, and the cars kept the pack's lanes there)
function S.graph_that_arrives_late_is_used()
  local cw = ourCw(3)
  local roads = { { x = 1.0, r = 5.4, lanes = '+++', oneWay = true, north = true, hidden = true } }
  withStubs(graph(roads), function()
    lanefix.update(cw, 500, 100, nil, 0.1)
    T.near(drawnX(cw, 0, 500), micro.laneLat(cw, 0, 500), 0.01, 'nothing known yet: our own lanes')
    roads[1].hidden = false
    -- time moves on past the retry (lanefix asks world.now)
    local world = require('hwTraffic/world')
    local savedNow, t = world.now, 1000
    world.now = function() return t end
    lanefix.update(cw, 500, 100, nil, 0.1)
    t = t + lanefix.RETRY_S + 0.1
    settle(cw, 500)
    world.now = savedNow
    T.near(drawnX(cw, 0, 500), 4.6, 0.05, 'graph arrived: on the game\'s lane')
  end)
end

-- a measurement that arrives under a drawn car moves it at most EASE_MS sideways: no jump
function S.new_measurement_eases_in()
  local cw = ourCw(3)
  local roads = { { x = 1.0, r = 5.4, lanes = '+++', oneWay = true, north = true } }
  withStubs(graph(roads), function()
    settle(cw, 500)
    local x0 = drawnX(cw, 1, 500)
    -- a new measurement 1.5 m further right (as a re-measure after REMEASURE_S would bring)
    for _, smp in pairs(lanefix.state[cw.id].k) do if smp.ok then smp.ta = smp.ta + 1.5 end end
    local prev = x0
    local maxStep = 0
    for _ = 1, 40 do
      lanefix.update(cw, 500, 0, nil, 0.05)
      local x = drawnX(cw, 1, 500)
      maxStep = math.max(maxStep, math.abs(x - prev))
      prev = x
    end
    T.ok(maxStep <= lanefix.EASE_MS * 0.05 * 1.1 + 1e-6, 'moved at most EASE_MS per step, max ' .. maxStep)
    T.near(prev, 2.5, 0.05, 'and got there')
  end)
end

-- the player's lateral position read back into our lanes is the inverse of the drawing map
function S.unmap_is_the_inverse()
  local cw = ourCw(3)
  withStubs(graph({ { x = 1.0, r = 5.4, lanes = '+++', oneWay = true, north = true } }), function()
    settle(cw, 500)
    for _, lat in ipairs({ -4, -1.2, 0, 2.5, 6 }) do
      T.near(lanefix.unmap(cw, 500, lanefix.map(cw, 500, lat)), lat, 1e-6, 'round trip at ' .. lat)
    end
    lanefix.ON = false
    T.near(lanefix.map(cw, 500, 1.5), 1.5, 1e-9, 'switched off: no change')
    lanefix.ON = true
  end)
end

return S
