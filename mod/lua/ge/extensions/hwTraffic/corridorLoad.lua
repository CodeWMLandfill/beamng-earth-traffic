-- hwTraffic corridorLoad: gets a corridor into game coordinates.
--  1) a corridor pack (tools/build_corridor.py output, lat/lon) through BeamNG.Earth's toGame, re-placed at every
--     rebase; elevation from the pack plus an offset calibrated against the ground near the player;
--  2) "build here": a corridor traced from the game's own road graph (map.getMap()) from where the player is, so
--     the mod can be tested on any map (West Coast USA, Italy, ...) with tier-4 default demand.
local corridor = require('hwTraffic/corridor')
local geo = require('hwTraffic/geo')
local config = require('hwTraffic/config')
local diag = require('hwTraffic/diag')
local world = require('hwTraffic/world')
local usdata = require('hwTraffic/usdata')
local worldflow = require('hwTraffic/worldflow')

local M = {}

M.PACK_DIRS = { '/hwTraffic/corridors/', '/settings/hwTraffic/corridors/' }

function M.listPacks()
  local out = {}
  for _, d in ipairs(M.PACK_DIRS) do
    for _, f in ipairs(world.findFiles(d, '*.json')) do out[#out + 1] = f end
  end
  table.sort(out)
  return out
end

-- Load a pack in game coordinates (needs BeamNG.Earth ready). Returns corridor or nil, err.
function M.loadPack(path)
  local pack, err = world.readJson(path)
  if not pack then return nil, 'cannot read ' .. path .. ': ' .. tostring(err) end
  if not world.earthReady() then return nil, 'BeamNG.Earth is not ready (load the BeamNG.Earth level first)' end
  local cor, e2 = corridor.fromPack(pack, function(lat, lon, h) return world.toGame(lat, lon, h) end)
  if not cor then return nil, e2 end
  cor.path, cor.pack = path, pack
  cor.zOffset = 0
  return cor
end

-- ------------------------------------------------------------------ all-US highway data (usdata.lua)
local usInit = false
M.readYield = nil   -- set by main.lua's soft load while its coroutine runs
local function us()
  if not usInit then
    usdata.init(function(path)
      local t = world.readJson(path)
      if M.readYield then M.readYield() end   -- a soft load (main.lua) gives the frame back after each file
      return t
    end)
    usInit = true
  end
  return usdata
end
M.us = us

-- forget cached US files (after copying a new build into the user folder)
function M.usReload() usInit = false end

function M.usAvailable() return us().available() end

-- The motorway under the player from the US data, as a corridor: config.v.usBehind_m back, usAhead_m on, both
-- carriageways. Needs BeamNG.Earth (its position and toGame).
function M.loadUS()
  local u = us()
  if not u.available() then return nil, 'no US highway data installed (see docs/US_DATA.md)' end
  if not world.earthReady() then return nil, 'BeamNG.Earth is not ready (load the BeamNG.Earth level first)' end
  local p = world.pose()
  if not p then return nil, 'BeamNG.Earth gave no position' end
  local pack, err = u.buildPack(p.lat, p.lon, (not p.camera) and p.heading or nil,
    { ahead = config.v.usAhead_m, behind = config.v.usBehind_m, h = p.alt and (p.alt - 1) or 0, grid = config.v.cell_m })
  if not pack then return nil, err end
  if M.readYield then M.readYield() end   -- soft load: building the pack and placing it in separate frames
  local cor, e2 = corridor.fromPack(pack, function(lat, lon, h) return world.toGame(lat, lon, h) end)
  if not cor then return nil, e2 end
  cor.path, cor.pack, cor.us, cor.zOffset = string.format('US data %s %s', pack.us.state or '?', pack.us.chain or '?'),
    pack, pack.us, 0
  cor.us.h = p.alt and (p.alt - 1) or 0
  return cor
end

-- The window [s0, s1] of the US corridor's own chain (and its opposite), in game coordinates, for stream.lua.
-- Returns a new corridor (not loaded: stream.lua moves its carriageways into the running one) and its pack.
function M.usWindow(cor, s0, s1)
  local u, us0 = us(), cor.us
  local ch = u.chainById(us0.chain, us0.state)
  if not ch then return nil, 'chain ' .. tostring(us0.chain) .. ' not found' end
  local opp = us0.opposite and u.chainById(us0.opposite, us0.state) or nil
  local pack, err = u.packFor(ch, s0, s1, opp, { h = us0.h or 0, grid = config.v.cell_m })
  if not pack then return nil, err end
  local zo = cor.zOffset or 0
  local ncor, e2 = corridor.fromPack(pack, function(lat, lon, h)
    local x, y, z = world.toGame(lat, lon, h)
    return x, y, z and z + zo
  end)
  if not ncor then return nil, e2 end
  pack.us.h = us0.h
  return ncor, pack
end

-- After a rebase: same carriageways, new game coordinates. The model state (cells, cars by s) is kept.
function M.replace(cor)
  if not cor or cor.source ~= 'pack' or not cor.pack then return false end
  for _, c in ipairs(cor.pack.carriageways) do
    local cw = cor.cways[c.id]
    if cw then
      local pts = {}
      for _, p in ipairs(c.points) do
        local x, y, z = world.toGame(p[1], p[2], p[3] or 0)
        if x then pts[#pts + 1] = { x, y, (z or 0) + (cor.zOffset or 0) } end
      end
      local line = geo.polyline(pts)
      if line then cw.line = line end
    end
  end
  diag.log('I', 'corridor', 'rebased: %d carriageways re-placed', #cor.order)
  return true
end

-- Elevation offset: the road height under the player's own wheels minus the line height there, on the nearest
-- carriageway, smoothed over calls and applied to every line. (v1 cast rays from 50 m above every line point near
-- the player; those landed on overpasses, gantries and trees.) Puppets near the player use ground.lua instead; this
-- offset only matters for far impostors and as a fallback.
function M.calibrateZ(cor, x, y, z)
  if not z then return nil end
  local g = world.groundZ(x, y, z - 3)
  if not g or g > z + 0.5 or g < z - 3 then return nil end
  local best, bestLat
  for _, id in ipairs(cor.order) do
    local l = cor.cways[id].line
    local s, lat = geo.project(l, x, y)
    if s and (not bestLat or math.abs(lat) < bestLat) then best, bestLat = { l, s }, math.abs(lat) end
  end
  if not best or bestLat > 25 then return nil end
  local _, _, zl = geo.sample(best[1], best[2], 0)
  -- half the error per call (every 10 s): no jumps; the first call (nothing drawn yet) takes all of it
  local off = (g - zl) * (cor.zCal and 0.5 or 1)
  if math.abs(off) > 0.1 then
    for _, id in ipairs(cor.order) do
      local l = cor.cways[id].line
      for i = 1, l.n do l.zs[i] = l.zs[i] + off end
    end
    cor.zOffset = (cor.zOffset or 0) + off
  end
  return off, 1
end

-- ------------------------------------------------------------------ build from the game's road graph
local function mapData()
  local ok, m = pcall(function() return map.getMap() end)
  if ok and m and m.nodes then return m end
  return nil
end

local function nodePos(m, n)
  local nd = m.nodes[n]
  return nd and nd.pos
end

local function linkLanes(link, fromNode, radius)
  -- newer maps carry a lane string like "--++" relative to inNode; count lanes going our way
  if type(link.lanes) == 'string' and #link.lanes > 0 then
    local fwd, back = 0, 0
    for ch in link.lanes:gmatch('.') do if ch == '+' then fwd = fwd + 1 elseif ch == '-' then back = back + 1 end end
    if link.inNode and link.inNode ~= fromNode then fwd, back = back, fwd end
    if fwd > 0 then return fwd, back end
  end
  local w = 2 * (radius or 4)
  local total = math.max(1, math.floor(w / config.v.laneWidth_m + 0.3))
  if link.oneWay then return total, 0 end
  return math.max(1, math.floor(total / 2)), math.max(1, math.floor(total / 2))
end

-- BeamNG's road graph (map.getMap(), West Coast USA 0.40, probe 2026-12-02) stores a one-way link only under its
-- outNode: nodes[out].links[in], never nodes[in].links[out]; traffic runs inNode -> outNode. So a node's own links
-- miss every one-way road leaving it. The reverse index adds those (built once per graph table).
local outIndex = setmetatable({}, { __mode = 'k' })
local function outgoing(m)
  local idx = outIndex[m]
  if idx then return idx end
  idx = {}
  for a, nd in pairs(m.nodes) do
    for b, l in pairs(nd.links or {}) do
      -- l stored at a, leads to b; also reachable from b when b's own list lacks it
      if not (m.nodes[b] and m.nodes[b].links and m.nodes[b].links[a]) then
        idx[b] = idx[b] or {}
        idx[b][a] = l
      end
    end
  end
  outIndex[m] = idx
  return idx
end

-- the link between a and b, whichever node stores it
local function getLink(m, a, b)
  local na = m.nodes[a]
  local l = na and na.links and na.links[b]
  if l then return l end
  local nb = m.nodes[b]
  return nb and nb.links and nb.links[a] or nil
end

-- every neighbour of n with its link (own links plus the ones only the neighbour stores)
local function neighbours(m, n)
  local out = {}
  for nb, l in pairs(m.nodes[n].links or {}) do out[nb] = l end
  for nb, l in pairs(outgoing(m)[n] or {}) do if not out[nb] then out[nb] = l end end
  return out
end

-- Follow the road from edge (a -> b) along direction, choosing the straightest continuation, for `len` metres.
-- reverse: walking against the traffic (the part behind the player), so one-way links are followed backwards.
-- Returns list of { node, pos, lanes, speed, branches } in travel order.
local function walk(m, a, b, len, reverse)
  local out = {}
  local prev, cur = a, b
  local dist = 0
  local pa = nodePos(m, a)
  out[1] = { node = a, pos = pa }
  local guard = 0
  while dist < len and guard < 20000 do
    guard = guard + 1
    local pc = nodePos(m, cur)
    if not pc then break end
    local pp = nodePos(m, prev)
    local dx, dy = pc.x - pp.x, pc.y - pp.y
    local dl = math.sqrt(dx * dx + dy * dy)
    dist = dist + dl
    local link = getLink(m, prev, cur) or {}
    local lanes, back = linkLanes(link, prev, m.nodes[cur].radius)
    local e = { node = cur, pos = pc, lanes = lanes, back = back, oneWay = link.oneWay,
      speed = (link.speedLimit and link.speedLimit > 0) and link.speedLimit * 3.6 or nil, branches = {} }
    out[#out + 1] = e
    -- choose the next node
    local best, bestDot = nil, 0.7
    local hx, hy = dx / math.max(dl, 1e-6), dy / math.max(dl, 1e-6)
    for nb, l in pairs(neighbours(m, cur)) do
      if nb ~= prev then
        local pn = nodePos(m, nb)
        local ex, ey = pn.x - pc.x, pn.y - pc.y
        local el = math.sqrt(ex * ex + ey * ey)
        local dot = (ex * hx + ey * hy) / math.max(el, 1e-6)
        -- inbound: a one-way link whose traffic flows into cur. Walking with the traffic it is no way on; walking
        -- backwards (reverse) only inbound one-way links are
        local inbound = l.oneWay and l.inNode and l.inNode ~= cur
        local against = l.oneWay and l.inNode and (reverse and not inbound or not reverse and inbound)
        local cand = { node = nb, dot = dot, oneWay = l.oneWay, inbound = inbound, drivability = l.drivability }
        e.branches[#e.branches + 1] = cand
        if not against and dot > bestDot and (l.drivability or 1) >= 0.25 then best, bestDot = nb, dot end
      end
    end
    if not best then break end
    prev, cur = cur, best
  end
  return out
end

local function toSpec(id, name, nodes, rampsFromBranches)
  local pts, lanes, speeds, ramps = {}, {}, {}, {}
  local s = 0
  for i, e in ipairs(nodes) do
    if i > 1 then
      local p0 = nodes[i - 1].pos
      s = s + math.sqrt((e.pos.x - p0.x) ^ 2 + (e.pos.y - p0.y) ^ 2)
    end
    pts[#pts + 1] = { e.pos.x, e.pos.y, e.pos.z }
    lanes[#pts] = e.lanes or (nodes[i + 1] and nodes[i + 1].lanes) or 2
    speeds[#pts] = e.speed or (nodes[i + 1] and nodes[i + 1].speed) or 100
    if rampsFromBranches and e.branches then
      for _, b in ipairs(e.branches) do
        local isNext = nodes[i + 1] and b.node == nodes[i + 1].node
        -- an on-ramp joins from behind (one-way link into this node); an off-ramp leaves ahead (one-way out)
        if not isNext and b.inbound and b.dot < 0 then
          ramps[#ramps + 1] = { s_m = s, kind = 'on', lanes = 1, length_m = 250, name = tostring(b.node) }
        elseif not isNext and b.oneWay and not b.inbound and b.dot > 0.3 then
          ramps[#ramps + 1] = { s_m = s, kind = 'off', lanes = 1, length_m = 250, name = tostring(b.node), split = 0.08 }
        end
      end
    end
  end
  -- the walk adds lanes per vertex for the edge ending there; perPoint() in corridor uses segment index
  local segLanes, segSpeed = {}, {}
  for i = 1, #pts - 1 do segLanes[i] = lanes[i + 1]; segSpeed[i] = speeds[i + 1] end
  return { id = id, name = name, points = pts, lanes = segLanes, speed_kmh = segSpeed, ramps = ramps,
    demand = { tier = 4 } }
end

-- Volume for a map road with no data: the world fallback model (worldflow.lua) from BeamNG.Earth's position, lanes
-- and whether the road is divided. Off Earth, or without the file, the demand stays tier 4 (flowdefaults).
local wfInit = false
local function worldDemand(spec, divided)
  if not wfInit then
    worldflow.init(function(path) return world.readJson(path) end)
    wfInit = true
  end
  if not world.earthReady() then return end
  local p = world.pose()
  if not p or not p.lat or not p.lon then return end
  local ls = {}
  for i, l in ipairs(spec.lanes) do ls[i] = l end
  table.sort(ls)
  local lanes = ls[math.floor((#ls + 1) / 2)] or 2
  local aadt = worldflow.twoWay(p.lat, p.lon, lanes, divided)
  if not aadt then return end
  spec.demand = { tier = 4, aadt = math.floor(aadt / 100 + 0.5) * 100, roadClass = divided and 'motorway' or 'trunk',
    provenance = string.format('no data: world model from position, %d lanes per direction%s', lanes,
      divided and ', divided' or '') }
end
M.worldDemand = worldDemand

-- Build a corridor from the road under the player: `ahead` m forward, `behind` m back, plus the opposite direction
-- (the other side of a two-way road, or a parallel one-way road within 45 m to the left).
function M.buildHere(ahead, behind)
  ahead, behind = ahead or 8000, behind or 3000
  local m = mapData()
  if not m then return nil, 'no road graph (map.getMap() is empty)' end
  local veh = world.playerVehicle()
  if not veh then return nil, 'no player vehicle' end
  local p, _, d = world.vehPose(veh)
  local okR, n1, n2 = pcall(map.findClosestRoad, p)
  if not okR or not n1 or not n2 then return nil, 'no road near the player' end
  local p1, p2 = nodePos(m, n1), nodePos(m, n2)
  if (p2.x - p1.x) * d.x + (p2.y - p1.y) * d.y < 0 then n1, n2 = n2, n1 end
  local fwd = walk(m, n1, n2, ahead)
  local back = walk(m, n2, n1, behind, true)
  -- join: reversed back walk (without its first node, n2) then forward walk
  local nodes = {}
  for i = #back, 2, -1 do
    -- branches were seen while walking backwards: flip their direction so ramps read the right way
    for _, b in ipairs(back[i].branches or {}) do b.dot = -b.dot end
    nodes[#nodes + 1] = back[i]
  end
  for i = 1, #fwd do nodes[#nodes + 1] = fwd[i] end
  -- per-edge lanes along the backward part were computed for the reverse direction: recompute from the link
  for i = 2, #nodes do
    local a, b = nodes[i - 1].node, nodes[i].node
    local l = getLink(m, a, b)
    if l then nodes[i].lanes, nodes[i].back = linkLanes(l, a, m.nodes[b].radius); nodes[i].oneWay = l.oneWay end
  end
  if #nodes < 2 then return nil, 'road too short' end
  local cor = corridor.new('here', 'map')
  local oneWay = nodes[#nodes].oneWay
  local specA = toSpec('A', 'this way', nodes, true)
  local specB
  if not oneWay then
    -- two-way road: each direction's reference line is its own half of the road
    local function shifted(spec, sign)
      local line = geo.polyline(spec.points)
      local pts = {}
      for i = 1, line.n do
        local s = line.ss[i]
        local lanes = spec.lanes[math.max(1, math.min(#spec.lanes, i))] or 1
        local x, y, z = geo.sample(line, s, sign * lanes * config.v.laneWidth_m / 2)
        pts[i] = { x, y, z }
      end
      return pts
    end
    local rev = {}
    for i = #nodes, 1, -1 do rev[#rev + 1] = nodes[i] end
    for i = 2, #rev do rev[i].lanes = rev[i].back or rev[i].lanes end
    specB = toSpec('B', 'other way', rev, false)
    specA.points = shifted(specA, 1)
    specB.points = shifted(specB, 1)
  else
    -- divided road: look for a one-way road going the other way within 45 m to the left
    local left = vec3(-d.y, d.x, 0):normalized()
    for _, off in ipairs({ 14, 20, 26, 34, 44 }) do
      local q = p + left * off
      local ok2, m1, m2 = pcall(map.findClosestRoad, q)
      if ok2 and m1 and m2 and m1 ~= n1 and m1 ~= n2 then
        local q1, q2 = nodePos(m, m1), nodePos(m, m2)
        local dot = ((q2.x - q1.x) * d.x + (q2.y - q1.y) * d.y) / math.max(1e-6, (q2 - q1):length())
        if dot < -0.8 or dot > 0.8 then
          if dot > 0 then m1, m2 = m2, m1 end
          local f2 = walk(m, m1, m2, behind + 500)
          local b2 = walk(m, m2, m1, ahead + 500, true)
          local nodes2 = {}
          for i = #b2, 2, -1 do nodes2[#nodes2 + 1] = b2[i] end
          for i = 1, #f2 do nodes2[#nodes2 + 1] = f2[i] end
          for i = 2, #nodes2 do
            local a, b = nodes2[i - 1].node, nodes2[i].node
            local l = getLink(m, a, b)
            if l then nodes2[i].lanes = linkLanes(l, a, m.nodes[b].radius) end
          end
          if #nodes2 >= 2 then specB = toSpec('B', 'other way', nodes2, true) end
          break
        end
      end
    end
  end
  worldDemand(specA, oneWay)
  if specB then worldDemand(specB, oneWay) end
  local cwA, errA = corridor.buildCarriageway(specA)
  if not cwA then return nil, errA end
  if specB then
    cwA.opposite = 'B'
    local cwB = corridor.buildCarriageway(specB)
    if cwB then cwB.opposite = 'A'; corridor.add(cor, cwA); corridor.add(cor, cwB)
    else corridor.add(cor, cwA) end
  else
    corridor.add(cor, cwA)
  end
  cor.meta = { built = os.date('%Y-%m-%d %H:%M'), from = 'map graph', nodes = #nodes }
  diag.log('I', 'corridor', 'built from the road graph: %d carriageways, %.1f km, %d ramps', #cor.order,
    cwA.line.length / 1000, #cwA.ramps)
  return cor
end

return M
