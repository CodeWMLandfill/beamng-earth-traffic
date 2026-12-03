-- hwTraffic corridor: the road the traffic model runs on. One or more carriageways (one-way polylines with lanes,
-- ramps and demand), cut into fixed cells for the macro model and fixed links for loading. Built from a corridor
-- pack (tools/build_corridor.py output, lat/lon) or, for testing on any map, from points in game coordinates.
local geo = require('hwTraffic/geo')
local config = require('hwTraffic/config')
local flowdefaults = require('hwTraffic/flowdefaults')

local M = {}

M.DAYTYPES = { 'weekday', 'saturday', 'sunday' }

-- Default hourly shares (fraction of daily volume per hour) for an urban interstate, by day type. These are the
-- tier 4 fallback when a pack gives no profile; shape from the Freeway Traffic Lab's PeMS weekday/weekend fits.
M.DEFAULT_PROFILE = {
  weekday = { .010, .007, .006, .006, .010, .025, .052, .068, .066, .056, .051, .052,
              .054, .055, .059, .066, .072, .073, .061, .047, .039, .034, .025, .016 },
  saturday = { .018, .012, .009, .008, .009, .014, .022, .032, .043, .053, .060, .064,
               .066, .066, .065, .064, .063, .061, .056, .050, .044, .039, .033, .025 },
  sunday = { .021, .015, .011, .008, .008, .010, .015, .022, .031, .044, .055, .062,
             .066, .068, .068, .068, .067, .065, .060, .053, .046, .038, .028, .020 },
}
-- Tier 4 (no data): two-way AADT from flowdefaults (HPMS medians by lanes and setting). DEFAULT_AADT_PER_LANE is the
-- old rule, kept for packs and tools that still name it.
M.DEFAULT_AADT_PER_LANE = { urban = 22000, rural = 8000 }

local function clamp(x, a, b) if x < a then return a elseif x > b then return b end return x end

-- Hourly volume (veh/h) from a 24-value profile at a fractional hour (linear between hour centres).
function M.profileAt(profile, hour, daily)
  hour = hour % 24
  local h0 = math.floor(hour - 0.5) % 24
  local t = (hour - 0.5) - math.floor(hour - 0.5)
  local a, b = profile[h0 + 1], profile[(h0 + 1) % 24 + 1]
  local share = a + (b - a) * t
  return share * (daily or 1)
end

function M.dayType(weekday, holiday)
  if holiday then return 'sunday' end
  if weekday == 7 then return 'saturday' end   -- os.date('*t').wday: 1 = Sunday, 7 = Saturday
  if weekday == 1 then return 'sunday' end
  return 'weekday'
end

-- Build one carriageway from game-coordinate points.
-- spec = { id, name, points = {{x,y,z},...}, lanes = {per point} or number, speed_kmh = {per point} or number,
--          ramps = {{s_m, kind='on'|'off', lanes, length_m, name, flow = {weekday={24}...} or nil, split = 0..1}},
--          demand = { aadt, profile = {weekday=..}, tier, tiers = {...}, provenance }, opposite = id }
function M.buildCarriageway(spec)
  local line = geo.polyline(spec.points)
  if not line then return nil, 'fewer than 2 points' end
  local v = config.v
  local cw = { id = spec.id, name = spec.name or spec.id, line = line, opposite = spec.opposite,
    ramps = {}, demand = spec.demand or {}, spec = spec }
  -- per-vertex lanes / speeds to per-cell
  local function perPoint(field, default)
    local f = spec[field]
    if type(f) == 'number' then return function() return f end end
    if type(f) ~= 'table' or #f == 0 then return function() return default end end
    return function(s)
      local i = geo.seg(line, s)
      return f[i] or f[#f] or default
    end
  end
  local lanesAt, speedAt = perPoint('lanes', 3), perPoint('speed_kmh', v.vf_kmh)
  local nCells = math.max(1, math.floor(line.length / v.cell_m + 0.5))
  local cl = line.length / nCells
  cw.cells = { n = nCells, len = cl, lanes = {}, vf = {}, cap = {}, kj = {}, w = {}, s0 = {}, bneck = {} }
  local c = cw.cells
  for i = 1, nCells do
    local s0, s1 = (i - 1) * cl, i * cl
    -- the narrowest lane count over the cell sets its capacity (a lane drop is a bottleneck)
    local lmin = math.huge
    for k = 0, 4 do lmin = math.min(lmin, lanesAt(s0 + (s1 - s0) * k / 4)) end
    c.lanes[i] = math.max(1, lmin)
    c.vf[i] = math.min(speedAt((s0 + s1) / 2) * 1.1, v.vf_kmh * 1.15) / 3.6   -- m/s; drivers run ~10% over posted
    c.cap[i] = v.capacity_vhl / 3600                                                -- veh/s/lane
    c.kj[i] = v.jamDensity_vkl / 1000                                               -- veh/m/lane
    c.w[i] = v.waveSpeed_kmh / 3.6
    c.s0[i] = s0
    c.bneck[i] = 1.0
  end
  for _, r in ipairs(spec.ramps or {}) do
    local ramp = { s = clamp(r.s_m or 0, 0, line.length), kind = r.kind, lanes = r.lanes or 1,
      length = r.length_m or 250, name = r.name, flow = r.flow, split = r.split, aadt = r.aadt,
      share = r.share, fromData = r.fromData }
    ramp.cell = clamp(math.floor(ramp.s / cl) + 1, 1, nCells)
    cw.ramps[#cw.ramps + 1] = ramp
  end
  table.sort(cw.ramps, function(a, b) return a.s < b.s end)
  -- weaving / merge capacity adjustment (HCM style, simplified): merge cells lose 5%, a lane drop's cell 10%
  for _, r in ipairs(cw.ramps) do
    if r.kind == 'on' then c.bneck[r.cell] = math.min(c.bneck[r.cell], 0.95) end
  end
  for i = 2, nCells do
    if c.lanes[i] < c.lanes[i - 1] then c.bneck[i] = math.min(c.bneck[i], 0.90) end
  end
  for _, b in ipairs(spec.bottlenecks or {}) do
    local i = clamp(math.floor((b.s_m or 0) / cl) + 1, 1, nCells)
    c.bneck[i] = math.min(c.bneck[i], b.factor or 0.9)
  end
  -- links: fixed chunks of link_m for loading and the data tier
  cw.links = {}
  local nl = math.max(1, math.ceil(line.length / v.link_m))
  for k = 1, nl do
    local s0, s1 = (k - 1) * v.link_m, math.min(line.length, k * v.link_m)
    cw.links[k] = { id = string.format('%s:%d', cw.id, k), s0 = s0, s1 = s1,
      c0 = clamp(math.floor(s0 / cl) + 1, 1, nCells), c1 = clamp(math.ceil(s1 / cl), 1, nCells),
      tier = (spec.linkTiers and spec.linkTiers[k]) or cw.demand.tier or 4, loaded = true }
  end
  -- unmatched cells (pack points that could not be placed in game) are flagged by the engine side
  cw.unmatched = {}
  return cw
end

-- Demand: entry flow (veh/s, all lanes) at the carriageway's upstream end at a fractional hour.
function M.entryFlow(cw, hour, dayType, forceTier)
  local d = cw.demand or {}
  local tier = forceTier and forceTier > 0 and forceTier or (d.tier or 4)
  local src = d.tiers and d.tiers[tier] or d.tiers and d.tiers[tostring(tier)] or d
  local prof = (src.profile and (src.profile[dayType] or src.profile.weekday)) or M.DEFAULT_PROFILE[dayType]
  local aadt = src.aadt
  if not aadt then
    local lanes = cw.cells.lanes[1] or 3
    aadt = flowdefaults.twoWay(lanes, d.roadClass, d.setting)
  end
  -- AADT counts both directions on many sources; packs store one-direction AADT (dirAadt) when they know it
  local daily = src.dirAadt or aadt * (src.directionalSplit or 0.5)
  return M.profileAt(prof, hour, daily) / 3600, tier
end

function M.rampFlow(cw, ramp, hour, dayType, mainFlow)
  if ramp.kind == 'on' then
    if ramp.flow then
      local prof = ramp.flow[dayType] or ramp.flow.weekday
      if prof then return M.profileAt(prof, hour, 1) / 3600 end
    end
    -- default: an on-ramp carries ~8% of the mainline's flow
    return (mainFlow or 0) * (ramp.share or 0.08)
  end
  return 0
end

function M.offSplit(ramp) return ramp.split or 0.08 end

-- A corridor: carriageways by id.
function M.new(name, source)
  return { name = name, source = source, cways = {}, order = {}, meta = {} }
end

function M.add(cor, cw)
  cor.cways[cw.id] = cw
  cor.order[#cor.order + 1] = cw.id
end

-- Turn a decoded pack into carriageway specs in game coordinates. toGame(lat, lon, h) -> x, y, z (BeamNG.Earth api).
-- zOf(x, y, packZ) can replace the z (ground snapping); without it the pack's elevation is used.
function M.fromPack(pack, toGame, zOf)
  if type(pack) ~= 'table' or type(pack.carriageways) ~= 'table' then return nil, 'not a corridor pack' end
  local cor = M.new(pack.name or 'pack', 'pack')
  cor.meta = { version = pack.version, created = pack.created, provenance = pack.provenance, sources = pack.sources }
  for _, c in ipairs(pack.carriageways) do
    local pts = {}
    for i, p in ipairs(c.points or {}) do
      local x, y, z = toGame(p[1], p[2], p[3] or 0)
      if x then
        if zOf then z = zOf(x, y, z) or z end
        pts[#pts + 1] = { x, y, z }
      end
    end
    local spec = { id = c.id, name = c.name, points = pts, lanes = c.lanes, speed_kmh = c.speed_kmh,
      ramps = c.ramps, demand = c.demand, opposite = c.opposite, bottlenecks = c.bottlenecks,
      linkTiers = c.linkTiers, ll = c.points, data = c.data, chain = c.chain }
    local cw, err = M.buildCarriageway(spec)
    if cw then M.add(cor, cw) else return nil, 'carriageway ' .. tostring(c.id) .. ': ' .. tostring(err) end
  end
  if #cor.order == 0 then return nil, 'pack has no usable carriageway' end
  return cor
end

-- Lane centre offset (m right of the carriageway's reference line) for lane index (0 = rightmost) of n lanes.
-- The reference line is the OSM way, drawn at the carriageway's centre.
function M.laneOffset(lane, n)
  return ((n - 1) / 2 - lane) * config.v.laneWidth_m
end

function M.lanesAt(cw, s)
  local c = cw.cells
  local i = clamp(math.floor(s / c.len) + 1, 1, c.n)
  return c.lanes[i], i
end

-- World pose of a model car: x, y, z, dx, dy
function M.pose(cw, s, lane, latShift)
  local n = M.lanesAt(cw, s)
  local off = M.laneOffset(lane, n) + (latShift or 0)
  return geo.sample(cw.line, s, off)
end

return M
