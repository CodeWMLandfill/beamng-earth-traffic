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
      if not rd.hidden and p.y >= (rd.y0 or -1e9) and p.y <= (rd.y1 or 1e9) then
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

-- Contrarian review 2 (2026-12-04) #5: each sample picked its edge on its own (the smallest shift of three probes),
-- so where another road of our direction lies beside our line (a collector, a ramp) a few samples took it: cars swerved
-- a lane over in 25 m. A new sample takes the candidate nearest its known neighbours.
function S.a_road_beside_ours_does_not_pull_a_few_samples_over()
  local cw = ourCw(3)
  withStubs(graph({ { x = 3.0, r = 5.4, lanes = '+++', oneWay = true, north = true },
                    { x = -0.8, r = 5.4, lanes = '+++', oneWay = true, north = true, y0 = 590, y1 = 710 } }), function()
    settle(cw, 500)
    T.near(drawnX(cw, 1, 500), 3.0, 0.05, 'on our road')
    T.near(drawnX(cw, 1, 650), 3.0, 0.05, 'still on our road beside the other one (0.9.3+drive2: -0.8)')
  end)
end

-- ... and a re-measure does not flip known samples to a short road (a ramp) that streams in beside ours
function S.remeasure_keeps_the_road_it_had()
  local cw = ourCw(3)
  local roads = { { x = 3.0, r = 5.4, lanes = '+++', oneWay = true, north = true },
                  { x = -0.8, r = 5.4, lanes = '+++', oneWay = true, north = true, hidden = true, y0 = 440, y1 = 560 } }
  withStubs(graph(roads), function()
    local world = require('hwTraffic/world')
    local savedNow, t = world.now, 1000
    world.now = function() return t end
    settle(cw, 500)
    roads[2].hidden = false
    t = t + lanefix.REMEASURE_S + 0.1
    settle(cw, 500)
    world.now = savedNow
    T.near(drawnX(cw, 1, 500), 3.0, 0.05, 'kept on its road (0.9.3+drive2: moved to the new one)')
  end)
end

-- #7: a streamed reload replaces the line (its s origin moves): every sample is carried over, not only those that land
-- within 2 m of the new grid, and the shift between the two lines is taken into account
function S.reload_carries_every_sample_over()
  local cw = ourCw(3)
  withStubs(graph({ { x = 1.0, r = 5.4, lanes = '+++', oneWay = true, north = true } }), function()
    settle(cw, 500)
    local pts = {}
    for y = 10, 2010, 50 do pts[#pts + 1] = { 0.3, y, 0 } end
    cw.line = geo.polyline(pts)               -- starts 10 m further on, 0.3 m to the right
    lanefix.update(cw, 490, 0, nil, 0)        -- nothing measured yet
    for _, y in ipairs({ 450, 500, 537 }) do
      T.near(drawnX(cw, 1, y - 10), 1.0, 0.05, 'at y = ' .. y .. ' still on the game\'s lane right after the reload')
    end
  end)
end

-- #8: a gap between two known samples is interpolated, not held from each side and switched in one step
function S.gap_between_known_samples_is_interpolated()
  local cw = ourCw(3)
  lanefix.reset()
  local k = {}
  k[10] = { a = 1, b = 1, ta = 1, tb = 1, ok = true, t = 0 }
  k[16] = { a = 3, b = 1, ta = 3, tb = 1, ok = true, t = 0 }
  for i = 11, 15 do k[i] = { ok = false, t = 0 } end
  lanefix.state[cw.id] = { line = cw.line, k = k }
  local prev
  for i = 10, 16 do
    local a = lanefix.mapAB(cw, i * lanefix.STEP)
    T.near(a, 1 + (i - 10) / 3, 1e-6, 'linear across the gap at ' .. i)
    if prev then T.ok(a - prev < 0.34, 'no step') end
    prev = a
  end
  lanefix.reset()
end

-- Contrarian on the round 2 code #4: the nearest-to-neighbour pick had no bound, so one wrong first pick spread along
-- the road for good. A candidate far from the plain best (the smallest shift) is not taken for continuity alone, and
-- a re-measure now and then looks without the reference.
function S.wrong_first_pick_does_not_spread()
  local cw = ourCw(3)
  -- at y 450..550 only a parallel road 3 m to the left is found (a gap in our own edges); ours is centred at 0.4
  local roads = { { x = 0.4, r = 5.4, lanes = '+++', oneWay = true, north = true, y0 = 560 },
                  { x = 0.4, r = 5.4, lanes = '+++', oneWay = true, north = true, y1 = 440 },
                  { x = -3.4, r = 5.4, lanes = '+++', oneWay = true, north = true } }
  withStubs(graph(roads), function()
    settle(cw, 500)
    T.near(drawnX(cw, 1, 700), 0.4, 0.05, 'beyond the gap: on our own road')
    T.near(drawnX(cw, 1, 300), 0.4, 0.05, 'and before it')
  end)
end

-- Contrarian on the round 3 code #5: the vote reached 200 m each side, so a real change of the game's lanes (a lane
-- added on the left here) was outvoted by the road before it for up to 200 m. The majority overrides a sample's own pick
-- only when it is found on both sides of it.
function S.real_lane_change_is_not_outvoted()
  local cw = ourCw(3)
  withStubs(graph({ { x = 1.0, r = 5.475, lanes = '+++', oneWay = true, north = true, y1 = 1000 },
                    { x = 0.325, r = 7.3, lanes = '++++', oneWay = true, north = true, y0 = 1000 } }), function()
    settle(cw, 1000)
    T.near(drawnX(cw, 1, 900), 1.0, 0.05, 'before: on the 3-lane road')
    T.near(drawnX(cw, 2, 1060), -5.15, 0.05, 'after: our left lane on its left lane (median side)')
  end)
end

-- I-80 SLC lanes run 2026-12-04 (edges probe): our pack adds a 4th lane where the game keeps 3 through lanes and
-- draws the extra one as a separate ramp edge 18 m over. 'fewer lanes' left those samples unknown: every car on the
-- pack's lanes, 0.6-1.6 m off the game's. Our left lanes now go on the game's lanes (the median side), the extra lane
-- on the right continues at the game's lane width.
function S.one_lane_fewer_in_the_game_still_maps_our_lanes()
  local cw = ourCw(4)
  withStubs(graph({ { x = -1.8, r = 5.4, lanes = '+++', oneWay = true, north = true } }), function()
    settle(cw, 500)
    T.near(drawnX(cw, 3, 500), -5.4, 0.05, "our left lane on the game's left lane")
    T.near(drawnX(cw, 1, 500), 1.8, 0.05, "our third lane on the game's right lane")
    T.near(drawnX(cw, 0, 500), 5.4, 0.05, 'the extra lane one game lane further right')
  end)
end

-- ... but the main road is preferred to a one-lane ramp edge beside it, and a one-lane edge alone is never our road
function S.full_road_preferred_to_a_short_one()
  local cw = ourCw(4)
  withStubs(graph({ { x = -1.8, r = 5.4, lanes = '+++', oneWay = true, north = true },
                    { x = 6.5, r = 2.4, lanes = '+', oneWay = true, north = true } }), function()
    settle(cw, 500)
    T.near(drawnX(cw, 3, 500), -5.4, 0.05, 'on the main road, not the ramp')
  end)
  local cw3 = ourCw(3)
  withStubs(graph({ { x = 1.0, r = 2.4, lanes = '+', oneWay = true, north = true } }), function()
    settle(cw3, 500)
    T.near(drawnX(cw3, 1, 500), 0.0, 0.05, 'a one-lane edge is not our three-lane road: unchanged')
  end)
end

-- contrarian on the round 6 code #3: the game's missing lane on the LEFT (an HOV lane split off): left-aligned put every
-- car one lane right. The right-aligned position is offered too and wins where it fits our line clearly better.
function S.one_lane_fewer_on_the_left_is_right_aligned()
  local a = lanefix.fromEdge(0, 100, 0, 1, 4, 3.65, { x = 1.825, y = 0, z = 0 }, { x = 1.825, y = 200, z = 0 }, 5.475, 5.475,
    '+++', true)
  T.near(a, 0, 0.1, "our right three lanes on the game's three")
  local a2 = lanefix.fromEdge(0, 100, 0, 1, 4, 3.65, { x = -1.825, y = 0, z = 0 }, { x = -1.825, y = 200, z = 0 }, 5.475,
    5.475, '+++', true)
  T.near(a2, 0, 0.1, 'the I-80 case (extra lane on the right) still left-aligned')
end

-- contrarian on the round 7 code #3: the right-aligned position must fit clearly better (half a game lane), the median
-- side (left) is the default as for every other road
function S.short_road_stays_left_aligned_unless_right_is_clearly_better()
  local a = lanefix.fromEdge(0, 100, 0, 1, 4, 3.65, { x = -0.3, y = 0, z = 0 }, { x = -0.3, y = 200, z = 0 }, 5.4, 5.4,
    '+++', true)
  T.near(a, 1.5, 0.1, 'left-aligned (a 1.5 m shift) over right-aligned (2.1 m the other way)')
  local a2 = lanefix.fromEdge(0, 100, 0, 1, 4, 3.65, { x = 0.7, y = 0, z = 0 }, { x = 0.7, y = 200, z = 0 }, 5.4, 5.4,
    '+++', true)
  T.near(a2, 2.5, 0.1, 'still left at 2.5 against 1.1: not half a lane better')
end

-- ramps_i80 2026-12-04 (cw A, the 'Ogden;Provo;Belt Route' exit): mid-taper of our lane count (4 -> 3, n 3.37) on a
-- game edge still drawing the 4 lanes, the right-aligned position fitted our line better and every car moved one game
-- lane right for ~140 m (the dropping lane is still on the road during the taper). The alignments are counted with
-- the lanes still on the road (n rounded up), so the median side stays put through a taper.
function S.lane_taper_keeps_the_median_side()
  -- game edge: 4 lanes, r 8 (4 m lanes), centre 1.66 m left of our line; our n 3.37
  local a = lanefix.fromEdge(0, 100, 0, 1, 3.37, 3.65, { x = -1.66, y = 0, z = 0 }, { x = -1.66, y = 200, z = 0 }, 8, 8,
    '++++', true)
  T.near(a, -1.66 - 8 + 3.37 / 2 * 3.65 * (8 / 2 / 3.65), 0.05, 'left-aligned through the taper, no game-lane flip')
  -- a real extra game lane on the left (5 lanes for our 4) still offers the right-aligned position
  local a2 = lanefix.fromEdge(0, 100, 0, 1, 4, 3.65, { x = -2, y = 0, z = 0 }, { x = -2, y = 200, z = 0 }, 10, 10,
    '+++++', true)
  T.near(a2, 0, 0.05, 'our four on the game right four (an HOV lane on the left)')
end

-- lanes-i405 2026-12-04 (jump log): a sample's majority fell between its two alignments (neighbours on another lane
-- layout of the game's road, free -1.74), and the sample flipped a whole game lane (0.38 -> -3.62): every car there one
-- lane off. The majority only moves a sample to a candidate that agrees with it (within VOTE_M); else its own pick.
function S.majority_between_two_alignments_keeps_the_own_pick()
  local g = { k = {} }
  for i = 0, 7 do g.k[i] = { ok = true, a = -1.74, b = 1, ta = -1.74, tb = 1, free = -1.74, cands = { -1.74, 1 }, t = 0 } end
  for i = 9, 16 do g.k[i] = { ok = true, a = -1.74, b = 1, ta = -1.74, tb = 1, free = -1.74, cands = { -1.74, 1 }, t = 0 } end
  g.k[8] = { ok = true, a = 0.38, b = 1.1, ta = 0.38, tb = 1.1, free = 0.38, cands = { 0.38, 1.1, -3.62, 1.1 }, t = 0 }
  lanefix._choose(g, { 8 })
  T.near(g.k[8].ta, 0.38, 0.01, 'own pick kept: neither alignment agrees with the majority')
  -- one that agrees is still taken (the wrong first pick case)
  g.k[8] = { ok = true, a = 0.38, b = 1, ta = 0.38, tb = 1, free = 0.38, cands = { 0.38, 1, -1.6, 1 }, t = 0 }
  lanefix._choose(g, { 8 })
  T.near(g.k[8].ta, -1.6, 0.01, 'a candidate within VOTE_M of the majority is taken')
end

-- lanes-i405 2026-12-04 (round 13 run): at a lane-count taper whole stretches flipped a game lane and back between
-- re-measures (the closest-road probes found another edge of the game's road): a re-measure keeps the alignment a
-- sample has while the game still offers it
function S.remeasure_keeps_its_alignment_along_a_whole_stretch()
  local cw = ourCw(3)
  -- (the other edge under SWITCH_M nearer our line: a taper's two edges, not a wrong first pick)
  local roads = { { x = 3.0, r = 5.4, lanes = '+++', oneWay = true, north = true },
                  { x = 2.0, r = 5.4, lanes = '+++', oneWay = true, north = true, hidden = true } }
  withStubs(graph(roads), function()
    local world = require('hwTraffic/world')
    local savedNow, t = world.now, 1000
    world.now = function() return t end
    settle(cw, 500)
    local before = drawnX(cw, 1, 500)
    lanefix.jumps = nil
    roads[2].hidden = false
    t = t + lanefix.REMEASURE_S + 0.1
    settle(cw, 500)
    local during = drawnX(cw, 1, 500)
    roads[2].hidden = true
    t = t + lanefix.REMEASURE_S + 0.1
    settle(cw, 500)
    world.now = savedNow
    T.near(before, 3.0, 0.05, 'on the game road first')
    T.near(during, 3.0, 0.05, 'kept while the other edge is found')
    T.near(drawnX(cw, 1, 500), 3.0, 0.05, 'still there (no flip and back)')
    T.ok(#(lanefix.jumps or {}) == 0, 'no jumps logged')
  end)
end

-- ... but a first pick on another road (ours not streamed in yet) is still corrected once ours is found (contrarian on
-- the stickiness plan #2)
function S.remeasure_still_corrects_a_first_pick_on_another_road()
  local cw = ourCw(3)
  local roads = { { x = 0.0, r = 5.4, lanes = '+++', oneWay = true, north = true, hidden = true },
                  { x = -3.6, r = 5.4, lanes = '+++', oneWay = true, north = true } }
  withStubs(graph(roads), function()
    local world = require('hwTraffic/world')
    local savedNow, t = world.now, 1000
    world.now = function() return t end
    settle(cw, 500)
    roads[1].hidden = false
    t = t + lanefix.REMEASURE_S + 0.1
    settle(cw, 500)
    world.now = savedNow
    T.near(drawnX(cw, 1, 500), 0.0, 0.05, 'moved to our road')
  end)
end

-- contrarian on the round 14 code #1: a first pick 1.8 m off (a C-D road) was locked in by the 2.5 m switch margin
function S.remeasure_corrects_a_first_pick_two_metres_off()
  local cw = ourCw(3)
  local roads = { { x = 0.0, r = 5.4, lanes = '+++', oneWay = true, north = true, hidden = true },
                  { x = -1.8, r = 5.4, lanes = '+++', oneWay = true, north = true } }
  withStubs(graph(roads), function()
    local world = require('hwTraffic/world')
    local savedNow, t = world.now, 1000
    world.now = function() return t end
    settle(cw, 500)
    roads[1].hidden = false
    t = t + lanefix.REMEASURE_S + 0.1
    settle(cw, 500)
    world.now = savedNow
    T.near(drawnX(cw, 1, 500), 0.0, 0.05, 'moved to our road')
  end)
end

-- contrarian on the round 14b code #1: one re-measure where the probes miss the sample's edge and find only another
-- one took the other edge's pick (and the next took it back): one miss is not a change of the game's road
function S.one_remeasure_missing_the_edge_changes_nothing()
  local cw = ourCw(3)
  local roads = { { x = 1.2, r = 5.4, lanes = '+++', oneWay = true, north = true },
                  { x = -2.4, r = 5.4, lanes = '+++', oneWay = true, north = true, hidden = true } }
  withStubs(graph(roads), function()
    local world = require('hwTraffic/world')
    local savedNow, t = world.now, 1000
    world.now = function() return t end
    settle(cw, 500)
    lanefix.jumps = nil
    roads[1].hidden, roads[2].hidden = true, false
    t = t + lanefix.REMEASURE_S + 0.1
    settle(cw, 500)
    local during = drawnX(cw, 1, 500)
    roads[1].hidden, roads[2].hidden = false, true
    t = t + lanefix.REMEASURE_S + 0.1
    settle(cw, 500)
    world.now = savedNow
    T.near(during, 1.2, 0.05, 'kept through one miss')
    T.near(drawnX(cw, 1, 500), 1.2, 0.05, 'and after')
    T.ok(#(lanefix.jumps or {}) == 0, 'no jumps')
  end)
end

-- contrarian on the round 14c code #1: a first pick on another road, which is no longer found once ours streams in,
-- was kept through two "misses" (16 s): a pick clearly nearer our line is taken at once
function S.wrong_first_pick_gone_is_corrected_at_the_first_remeasure()
  local cw = ourCw(3)
  local roads = { { x = 0.0, r = 5.4, lanes = '+++', oneWay = true, north = true, hidden = true },
                  { x = -3.6, r = 5.4, lanes = '+++', oneWay = true, north = true } }
  withStubs(graph(roads), function()
    local world = require('hwTraffic/world')
    local savedNow, t = world.now, 1000
    world.now = function() return t end
    settle(cw, 500)
    roads[1].hidden, roads[2].hidden = false, true
    t = t + lanefix.REMEASURE_S + 0.1
    settle(cw, 500)
    world.now = savedNow
    T.near(drawnX(cw, 1, 500), 0.0, 0.05, 'on our road after one re-measure')
  end)
end

-- lanes-ut-i80 (round 14d run): samples sat 0.8 m off for 24 s: a small correction (the game's edge refined, not a
-- lane-sized jump to another edge) is taken at the first re-measure
function S.small_correction_is_taken_at_once()
  local cw = ourCw(3)
  local roads = { { x = 0.8, r = 5.4, lanes = '+++', oneWay = true, north = true },
                  { x = 0.0, r = 5.4, lanes = '+++', oneWay = true, north = true, hidden = true } }
  withStubs(graph(roads), function()
    local world = require('hwTraffic/world')
    local savedNow, t = world.now, 1000
    world.now = function() return t end
    settle(cw, 500)
    roads[1].hidden, roads[2].hidden = true, false
    t = t + lanefix.REMEASURE_S + 0.1
    settle(cw, 500)
    t = t + 2.1                                -- confirmed by a quick re-measure
    settle(cw, 500)
    world.now = savedNow
    T.near(drawnX(cw, 1, 500), 0.0, 0.05, 'refined within about 2 s')
  end)
end

-- contrarian on the FLIP_M change: two edges 1 m apart offered in turn at every re-measure flipped the sample every 8 s
-- (I-405 taper, -0.19 / -1.21): one change at most, no flip back and forth
function S.two_edges_a_metre_apart_in_turn_change_it_once_at_most()
  local cw = ourCw(3)
  local roads = { { x = 0.2, r = 5.4, lanes = '+++', oneWay = true, north = true },
                  { x = -0.8, r = 5.4, lanes = '+++', oneWay = true, north = true, hidden = true } }
  withStubs(graph(roads), function()
    local world = require('hwTraffic/world')
    local savedNow, t = world.now, 1000
    world.now = function() return t end
    settle(cw, 500)
    local last, changes = drawnX(cw, 1, 500), 0
    for k = 1, 8 do
      roads[1].hidden, roads[2].hidden = k % 2 == 1, k % 2 == 0
      t = t + lanefix.REMEASURE_S + 0.1
      settle(cw, 500)
      t = t + 2.1
      settle(cw, 500)
      local x = drawnX(cw, 1, 500)
      if math.abs(x - last) > 0.3 then changes = changes + 1 end
      last = x
    end
    world.now = savedNow
    T.ok(changes <= 1, 'changes ' .. changes)
  end)
end

-- contrarian on the confirm rule #1: re-measures alternating +1 / -1 m around a pick no longer offered re-pended
-- forever (stale, a re-measure every 2 s): a disagreeing confirm counts as a miss
function S.confirm_that_never_agrees_ends()
  local cw = ourCw(3)
  local roads = { { x = 0.0, r = 5.4, lanes = '+++', oneWay = true, north = true },
                  { x = 1.0, r = 5.4, lanes = '+++', oneWay = true, north = true, hidden = true },
                  { x = -1.0, r = 5.4, lanes = '+++', oneWay = true, north = true, hidden = true } }
  withStubs(graph(roads), function()
    local world = require('hwTraffic/world')
    local savedNow, t = world.now, 1000
    world.now = function() return t end
    settle(cw, 500)
    roads[1].hidden = true
    t = t + lanefix.REMEASURE_S + 0.1
    for k = 1, 8 do
      roads[2].hidden, roads[3].hidden = k % 2 == 0, k % 2 == 1
      settle(cw, 500)
      t = t + 2.1
    end
    world.now = savedNow
    T.ok(math.abs(drawnX(cw, 1, 500)) > 0.5, 'moved off the road that is gone')
  end)
end

-- Lane tapers (owner 2026-12-04, PR 32 known limit "where Earth's lane count changes, cars sit up to 1 m off"):
-- lanes-i405 2026-12-04 bad list, cw A s 5260-5270: the game's road goes from 5 lanes (r 10) to 6 (r 12) at a node,
-- and its lane strips jump sideways there. Our samples every 25 m were interpolated straight across, so cars up to
-- 20 m from the node sat between the two layouts (0.6-1.8 m off). The node is now found between the two samples and
-- the change is made close round it: cars more than half the change's length from the node are on the game's lanes.

-- one carriageway as a single chain of edges (nodes every 50 m and at each joint), road k from joints[k-1] to joints[k]:
-- the edges carry their own end positions (inPos / outPos) and radii, as Earth's graph does
local function chain(roads, joints, south, branch)
  local ys = {}
  for y = 0, 2000, 50 do ys[#ys + 1] = y end
  for _, j in ipairs(joints) do ys[#ys + 1] = j end
  table.sort(ys)
  local function roadAt(y)
    for k = 1, #roads do if y < (joints[k] or 1e9) then return roads[k] end end
    return roads[#roads]
  end
  local nodes = {}
  for _, y in ipairs(ys) do nodes['c:' .. y] = { pos = { x = roadAt(y).x, y = y, z = 0 }, radius = roadAt(y).r, links = {} } end
  local segs = {}
  for i = 1, #ys - 1 do
    local y0, y1 = ys[i], ys[i + 1]
    if y1 > y0 then
      local rd = roadAt((y0 + y1) / 2)
      local a, b = 'c:' .. y0, 'c:' .. y1
      local ya, yb = y0, y1
      if south then a, b, ya, yb = b, a, y1, y0 end
      local e = { inNode = a, outNode = b, lanes = rd.lanes, oneWay = true, inRadius = rd.r, outRadius = rd.r,
        inPos = { x = rd.x, y = ya, z = 0 }, outPos = { x = rd.x, y = yb, z = 0 } }
      nodes[a].links[b] = e
      nodes[b].links[a] = e
      segs[#segs + 1] = { y0 = y0, y1 = y1, a = a, b = b, x = rd.x }
    end
  end
  -- a ramp leaving the mainline node at branch.y0 to the right, branch.slope m sideways per m (a short first edge)
  if branch then
    local from = nodes['c:' .. branch.y0]
    local px, py = from.pos.x + branch.dx, branch.y0 + branch.len
    nodes['b:1'] = { pos = { x = px, y = py, z = 0 }, radius = branch.r, links = {} }
    local e = { inNode = 'c:' .. branch.y0, outNode = 'b:1', lanes = branch.lanes, oneWay = true, inRadius = branch.r,
      outRadius = branch.r }
    from.links['b:1'] = e
    nodes['b:1'].links['c:' .. branch.y0] = e
  end
  local function closest(p)
    for _, sg in ipairs(segs) do
      if p.y >= sg.y0 and p.y < sg.y1 then return sg.a, sg.b, math.abs(p.x - sg.x) end
    end
    return nil
  end
  return { getMap = function() return { nodes = nodes } end, findClosestRoad = closest }
end
local function strips(x, r, N)
  local t = {}
  for k = 1, N do t[k] = x - r + (k - 0.5) * 2 * r / N end
  return t
end
local function nearestErr(xs, v)
  local best
  for _, c in ipairs(xs) do if not best or math.abs(c - v) < best then best = math.abs(c - v) end end
  return best
end
-- one joint case: our 3 lanes over road r1 up to the node at J, r2 after it. south: we (and the edges) run south.
local function jointCase(J, r1, r2, south, label, branch)
  local cw = ourCw(3)
  if south then
    local pts = {}
    for y = 2000, 0, -50 do pts[#pts + 1] = { 0, y, 0 } end
    cw.line = geo.polyline(pts)
    cw.id = 'SB'
  end
  -- s along our line at world y
  local function sOf(y) return south and 2000 - y or y end
  withStubs(chain({ r1, r2 }, { J }, south, branch), function()
    for _ = 1, 400 do lanefix.update(cw, sOf(J), 50, nil, 0.1) end
    local before, after = south and r2 or r1, south and r1 or r2
    local n1 = #before.lanes
    local n2 = #after.lanes
    local s1, s2 = strips(before.x, before.r, n1), strips(after.x, after.r, n2)
    -- each of our lanes keeps one game lane on each side (the one it sits on 25 m from the node)
    local want = {}
    local function nearestIdx(xs, v)
      local bi
      for k, c in ipairs(xs) do if not bi or math.abs(c - v) < math.abs(xs[bi] - v) then bi = k end end
      return bi
    end
    local sJ = sOf(J)
    for lane = 0, 2 do
      want[lane] = { nearestIdx(s1, drawnX(cw, lane, sJ - 25)), nearestIdx(s2, drawnX(cw, lane, sJ + 25)) }
      T.ok(math.abs(s1[want[lane][1]] - drawnX(cw, lane, sJ - 25)) < 0.06, label .. ': on a lane 25 m before')
      T.ok(math.abs(s2[want[lane][2]] - drawnX(cw, lane, sJ + 25)) < 0.06, label .. ': on a lane 25 m after')
    end
    local jumps = 0
    for lane = 0, 2 do jumps = math.max(jumps, math.abs(s2[want[lane][2]] - s1[want[lane][1]])) end
    local halfT = math.max(lanefix.JOINT_MIN or 8, math.min(lanefix.JOINT_MAX or 20, (lanefix.JOINT_PER_M or 8) * jumps)) / 2
    for sq = sJ - 30, sJ + 30, 0.5 do
      for lane = 0, 2 do
        local x = drawnX(cw, lane, sq)
        local onBefore = sq < sJ
        local e = math.abs(x - (onBefore and s1[want[lane][1]] or s2[want[lane][2]]))
        -- (a node within T/2 of a sample moves the window inside the 25 m between samples: up to T from the node)
        local reach = halfT
        local i = math.floor(sJ / lanefix.STEP)
        local t0 = math.max(i * lanefix.STEP, math.min((i + 1) * lanefix.STEP - 2 * halfT, sJ - halfT))
        if math.abs(sq - sJ) >= reach + 0.5 and (sq < t0 - 0.5 or sq > t0 + 2 * halfT + 0.5) then
          T.ok(e < 0.06, string.format('%s: lane %d at %.1f m from the node on its game lane: %.2f m off', label, lane,
            sq - sJ, e))
        end
        T.ok(e <= jumps + 0.06, string.format('%s: never further off than the game\'s own jump (%.2f): %.2f', label, jumps, e))
      end
    end
    -- settled: no new joint searches every update
    local n0 = lanefix.stats.joints or 0
    for _ = 1, 20 do lanefix.update(cw, sOf(J), 50, nil, 0.1) end
    T.ok((lanefix.stats.joints or 0) == n0, label .. ": no search every update (" .. ((lanefix.stats.joints or 0) - n0) .. ')')
  end)
end

function S.lane_count_change_is_made_at_the_game_node()
  local r1 = { x = -2.0, r = 10, lanes = '+++++' }
  local r2 = { x = -1.5, r = 12, lanes = '++++++' }
  jointCase(1010, r1, r2, false, '5 to 6 lanes')
  jointCase(1001, r1, r2, false, 'node 1 m past a sample')
  jointCase(1024, r1, r2, false, 'node 1 m before a sample')
  jointCase(1010, r1, { x = -1.0, r = 11, lanes = '+++++' }, false, 'wider lanes, same count')
  jointCase(1010, r1, r2, true, 'southbound')
  -- a ramp leaving the mainline at the sample before the node, on a short edge only 0.3 m off our line's direction at
  -- first: the walk stays on the mainline (contrarian on the joint code #2)
  jointCase(1010, r1, r2, false, 'ramp leaving before the node', { y0 = 1000, len = 8, dx = 0.3, lanes = '+', r = 2.4 })
end

-- a taper stepping at two nodes between the same two samples: no one node to make the change at, kept linear
function S.stepped_taper_stays_linear()
  local cw = ourCw(3)
  withStubs(chain({ { x = -2.0, r = 10, lanes = '+++++' }, { x = -2.0, r = 11, lanes = '+++++' },
                    { x = -1.5, r = 12, lanes = '++++++' } }, { 1005, 1015 }), function()
    local j0 = lanefix.stats.joints or 0
    settle(cw, 1000)
    T.ok((lanefix.stats.joints or 0) == j0, 'no joint: ' .. tostring((lanefix.stats.joints or 0) - j0))
    local a0, a1 = lanefix.mapAB(cw, 1000), lanefix.mapAB(cw, 1025)
    T.near(lanefix.mapAB(cw, 1012.5), (a0 + a1) / 2, 0.01, 'linear between the samples')
  end)
end

-- Earth's tapers proper (the radius changing along an edge, no node where the layout changes): no joint, the samples
-- interpolated as before
function S.gradual_taper_with_no_node_stays_linear()
  local cw = ourCw(3)
  withStubs(chain({ { x = 0, r = 6, lanes = '+++' }, { x = 0, r = 6, lanes = '+++' } }, { 1010 }), function()
    local j0 = lanefix.stats.joints or 0
    settle(cw, 1000)
    T.ok((lanefix.stats.joints or 0) == j0, 'no joint where nothing changes')
    T.near(drawnX(cw, 0, 1012), 4.0, 0.05, 'lane 0 on the right lane')
  end)
end

return S
