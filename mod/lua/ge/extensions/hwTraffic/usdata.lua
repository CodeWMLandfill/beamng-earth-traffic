-- hwTraffic usdata: the all-US highway data (tools/build_us.py output) and a corridor cut from it where the player is.
--   us/index.json         states with bounding boxes          us/profiles.json   TMAS hourly profiles
--   us/<ST>/index.json    the state's chains (one-way carriageways)   us/<ST>/<id>.json   one chain
-- Every chain carries data runs: [s0, s1, info], info = { res, src, year, dirAadt, grade, score, prof, ... }, so the
-- debug window can say where the numbers on any metre of road come from and how good they are.
-- Pure Lua: file reading is injected (M.init(reader)), so the offline tests run it too.
local flowdefaults = require('hwTraffic/flowdefaults')

local M = {}

M.DIRS = { '/hwTraffic/us/', '/settings/hwTraffic/us/' }   -- later wins (the user folder overrides the mod)
M.TIER = { detector = 1, aadt = 2, transfer = 3, model = 3, default = 4 }
M.RES_LABEL = { detector = 'hourly detector counts', aadt = 'AADT + typical profile',
  transfer = 'AADT borrowed from a nearby road + profile', model = 'AADT predicted by the flow model + profile',
  default = 'OSM default (lanes x typical volume)' }
M.PROF_LABEL = { own = 'measured here', state = 'state TMAS group', national = 'national TMAS class', default = 'built-in typical' }
-- mirror of tools/usdata/quality.py
M.RES_POINTS = { detector = 50, aadt = 35, transfer = 20, model = 15, default = 5 }
M.PROF_POINTS = { own = 25, state = 20, national = 12, default = 5 }
M.GRADE_COLOUR = { A = { 0.15, 0.85, 0.3 }, B = { 0.55, 0.9, 0.2 }, C = { 1, 0.85, 0.15 }, D = { 1, 0.5, 0.1 },
  E = { 0.95, 0.2, 0.2 } }

local R = 6378137
local read                  -- function(path) -> table or nil
local cache = { states = nil, stateIdx = {}, chains = {}, profiles = nil }

function M.init(reader)
  read = reader
  cache = { states = nil, stateIdx = {}, chains = {}, profiles = nil }
end

local function clamp(x, a, b) if x < a then return a elseif x > b then return b end return x end

-- ------------------------------------------------------------------ quality grade
function M.agePoints(year, nowYear)
  if not year then return 3 end
  local d = nowYear - year
  return d <= 2 and 25 or d <= 5 and 15 or d <= 10 and 8 or 3
end

function M.gradeOf(score)
  return score >= 85 and 'A' or score >= 70 and 'B' or score >= 55 and 'C' or score >= 35 and 'D' or 'E'
end

function M.score(res, profKind, year, nowYear)
  local s = (M.RES_POINTS[res] or 5) + (M.PROF_POINTS[profKind] or 5) + M.agePoints(year, nowYear)
  return s, M.gradeOf(s)
end

-- Info for a carriageway without data runs (a build_corridor.py pack or a corridor built from the road graph).
function M.infoFromDemand(cw, nowYear)
  local d = cw.demand or {}
  local tier = d.tier or 4
  local res = ({ 'detector', 'aadt', 'aadt', 'default' })[tier] or 'default'
  local src = d.tiers and (d.tiers[tier] or d.tiers[tostring(tier)]) or {}
  local profKind = src.profile and (tier == 1 and 'own' or 'state') or 'default'
  local year = tonumber(tostring(cw.spec and cw.spec.dataYear or ''):match('%d%d%d%d'))
  local s, g = M.score(res, profKind, year, nowYear)
  local lanes = cw.cells and cw.cells.lanes[1] or 3
  local dirAadt = src.dirAadt or (src.aadt and src.aadt * (src.directionalSplit or 0.5))
    or flowdefaults.twoWay(lanes, d.roadClass, d.setting) * 0.5
  return { res = res, profKind = profKind, year = year, score = s, grade = g, dirAadt = dirAadt,
    src = d.provenance or (tier == 4 and 'no data: typical volume for its lanes (HPMS medians)' or ('data tier ' .. tier)),
    profSrc = profKind == 'default' and 'built-in typical profile' or nil, fromTier = true }
end

-- ------------------------------------------------------------------ files
function M.states()
  if cache.states then return cache.states end
  local out = {}
  if read then
    for _, dir in ipairs(M.DIRS) do
      local idx = read(dir .. 'index.json')
      if type(idx) == 'table' and type(idx.states) == 'table' then
        for st, e in pairs(idx.states) do
          if type(e) == 'table' and e.bbox then e.dir = dir; e.code = st; out[st] = e end
        end
      end
    end
  end
  cache.states = out
  return out
end

function M.available()
  local n = 0
  for _ in pairs(M.states()) do n = n + 1 end
  return n > 0, n
end

function M.profiles()
  if cache.profiles then return cache.profiles end
  local out = {}
  if read then
    for _, dir in ipairs(M.DIRS) do
      local p = read(dir .. 'profiles.json')
      if type(p) == 'table' and type(p.groups) == 'table' then
        for k, g in pairs(p.groups) do out[k] = g end
      end
    end
  end
  cache.profiles = out
  return out
end

local function inBox(bb, lat, lon, pad)
  return lat >= bb[1] - pad and lat <= bb[3] + pad and lon >= bb[2] - pad and lon <= bb[4] + pad
end

function M.statesAt(lat, lon, pad)
  local out = {}
  for st, e in pairs(M.states()) do
    if inBox(e.bbox, lat, lon, pad or 0.05) then out[#out + 1] = st end
  end
  table.sort(out)
  return out
end

function M.stateIndex(st)
  if cache.stateIdx[st] ~= nil then return cache.stateIdx[st] or nil end
  local e = M.states()[st]
  local idx = e and read and read(e.dir .. (e.file or (st .. '/index.json')))
  cache.stateIdx[st] = (type(idx) == 'table' and idx.chains) and idx or false
  return cache.stateIdx[st] or nil
end

-- chain entries (from the state indexes) whose box is within pad degrees of the point
function M.chainsNear(lat, lon, pad)
  local out = {}
  for _, st in ipairs(M.statesAt(lat, lon, 0.05)) do
    local idx = M.stateIndex(st)
    for _, c in ipairs(idx and idx.chains or {}) do
      if inBox(c.bbox, lat, lon, pad or 0.003) then out[#out + 1] = { st = st, e = c } end
    end
  end
  return out
end

function M.chain(st, e)
  local key = st .. '/' .. e.file
  if cache.chains[key] ~= nil then return cache.chains[key] or nil end
  local s = M.states()[st]
  local ch = s and read and read(s.dir .. st .. '/' .. e.file)
  if type(ch) ~= 'table' or type(ch.points) ~= 'table' or #ch.points < 2 then cache.chains[key] = false; return nil end
  if type(ch.s) ~= 'table' or #ch.s ~= #ch.points then
    ch.s = { 0 }
    for i = 2, #ch.points do ch.s[i] = ch.s[i - 1] + M.dist(ch.points[i - 1], ch.points[i]) end
  end
  ch.state = ch.state or st
  -- keep at most 40 chains in memory (a long drive crosses many): drop the oldest loaded
  cache.order = cache.order or {}
  cache.order[#cache.order + 1] = key
  if #cache.order > 40 then cache.chains[table.remove(cache.order, 1)] = nil end
  cache.chains[key] = ch
  return ch
end

-- ------------------------------------------------------------------ geometry (local metres)
function M.dist(a, b)
  local lat0 = math.rad((a[1] + b[1]) / 2)
  local dx = math.rad(b[2] - a[2]) * R * math.cos(lat0)
  local dy = math.rad(b[1] - a[1]) * R
  return math.sqrt(dx * dx + dy * dy)
end

local function bearing(a, b)
  local lat0 = math.rad((a[1] + b[1]) / 2)
  local dx = math.rad(b[2] - a[2]) * math.cos(lat0)
  local dy = math.rad(b[1] - a[1])
  return math.deg(math.atan2(dx, dy)) % 360
end
M.bearing = bearing

local function angleDiff(a, b) return math.abs((a - b + 180) % 360 - 180) end
M.angleDiff = angleDiff

-- Nearest point of a chain to lat/lon: s, distance m, bearing of the road there.
function M.project(ch, lat, lon)
  local coslat = math.cos(math.rad(lat))
  local bestD, bestS, bestI
  local pts, ss = ch.points, ch.s
  for i = 1, #pts - 1 do
    local a, b = pts[i], pts[i + 1]
    if math.min(a[1], b[1]) < lat + 0.05 and math.max(a[1], b[1]) > lat - 0.05 then
      local ax, ay = math.rad(a[2] - lon) * R * coslat, math.rad(a[1] - lat) * R
      local bx, by = math.rad(b[2] - lon) * R * coslat, math.rad(b[1] - lat) * R
      local dx, dy = bx - ax, by - ay
      local l2 = dx * dx + dy * dy
      local t = l2 > 1e-9 and clamp(-(ax * dx + ay * dy) / l2, 0, 1) or 0
      local qx, qy = ax + dx * t, ay + dy * t
      local d = math.sqrt(qx * qx + qy * qy)
      if not bestD or d < bestD then bestD, bestS, bestI = d, ss[i] + (ss[i + 1] - ss[i]) * t, i end
    end
  end
  if not bestD then return nil end
  return bestS, bestD, bearing(pts[bestI], pts[bestI + 1])
end

local function segAt(ss, s)
  local lo, hi = 1, #ss
  while hi - lo > 1 do
    local mid = math.floor((lo + hi) / 2)
    if ss[mid] <= s then lo = mid else hi = mid end
  end
  return lo
end

function M.pointAt(ch, s)
  local i = segAt(ch.s, s)
  local a, b = ch.points[i], ch.points[math.min(#ch.points, i + 1)]
  local l = (ch.s[i + 1] or ch.s[i]) - ch.s[i]
  local t = l > 1e-9 and clamp((s - ch.s[i]) / l, 0, 1) or 0
  return { a[1] + (b[1] - a[1]) * t, a[2] + (b[2] - a[2]) * t }
end

-- ------------------------------------------------------------------ data runs
local function runAt(data, s)
  if not data or not data.runs then return nil end
  for _, r in ipairs(data.runs) do
    if s >= r[1] and s <= r[2] then return r end
  end
  local last = data.runs[#data.runs]
  return last
end

function M.infoAtData(data, s)
  local r = runAt(data, s)
  return r and data.infos[r[3] + 1] or nil   -- run indexes are 0-based (written by Python)
end

-- The data on carriageway cw at s (from its runs, else from the pack's data tier).
function M.infoAt(cw, s, nowYear)
  local data = cw.spec and cw.spec.data
  if data and data.runs and #data.runs > 0 then return M.infoAtData(data, s) end
  return M.infoFromDemand(cw, nowYear or tonumber(os.date('%Y')))
end

-- Data runs with ramp sections taken out. The WA build (2026-12-02) matched HPMS ramp and collector-distributor
-- sections (route 405S101905i, 405R..., 405CD...) onto the mainline: 200-1400 m pieces of I-405 at 2-7 thousand
-- vehicles a day between 84-90 thousand. A window starting on one fed its carriageway 400 veh/h at 17:00 (the
-- I-405 drive 2026-12-03: southbound near empty), and the volume steps across them made 50 % on-ramps and 60 %
-- off-ramps (northbound jammed solid). A run under OUTLIER x the largest volume within OUTLIER_M on both sides,
-- with a run of at least 0.6 x that volume on each side, takes the data of its nearest such neighbour.
M.OUTLIER, M.OUTLIER_M = 0.3, 2500
function M.cleanRuns(ch)
  local runs = ch.data and ch.data.runs
  if not runs then return nil end
  if ch.cleanRuns then return ch.cleanRuns end
  local infos = ch.data.infos or {}
  local function vol(r) local i = infos[r[3] + 1]; return i and i.dirAadt end
  local out, fixed = {}, 0
  for k, r in ipairs(runs) do
    local v = vol(r)
    local nr = r
    if v then
      local mid = (r[1] + r[2]) / 2
      local top = 0
      for j = math.max(1, k - 60), math.min(#runs, k + 60) do
        local rj = runs[j]
        if math.abs((rj[1] + rj[2]) / 2 - mid) < M.OUTLIER_M then top = math.max(top, vol(rj) or 0) end
      end
      if v < M.OUTLIER * top then
        local before, after
        for j = k - 1, math.max(1, k - 60), -1 do
          local vj = vol(runs[j])
          if mid - runs[j][2] > M.OUTLIER_M then break end
          if vj and vj >= 0.6 * top then before = runs[j]; break end
        end
        for j = k + 1, math.min(#runs, k + 60) do
          local vj = vol(runs[j])
          if runs[j][1] - mid > M.OUTLIER_M then break end
          if vj and vj >= 0.6 * top then after = runs[j]; break end
        end
        if before and after then
          local near = (mid - before[2] <= after[1] - mid) and before or after
          nr = { r[1], r[2], near[3] }
          fixed = fixed + 1
        end
      end
    end
    out[k] = nr
  end
  ch.cleanRuns = out
  ch.cleanFixed = fixed
  return out
end

-- ------------------------------------------------------------------ a window of a chain as a pack carriageway
-- Cuts [s0, s1] out of chain ch: points (with interpolated ends), per-segment lanes and speeds, the ramps and data
-- runs inside (shifted to start at 0), and the demand at the upstream end.
function M.cut(ch, s0, s1, id, h)
  s0, s1 = clamp(s0, 0, ch.s[#ch.s]), clamp(s1, 0, ch.s[#ch.s])
  if s1 - s0 < 200 then return nil, 'window too short' end
  local i0, i1 = segAt(ch.s, s0), segAt(ch.s, s1)
  local pts, lanes, speeds = {}, {}, {}
  local p0 = M.pointAt(ch, s0)
  pts[1] = { p0[1], p0[2], h or 0 }
  for i = i0 + 1, i1 do
    if ch.s[i] > s0 + 0.5 and ch.s[i] < s1 - 0.5 then
      lanes[#pts] = ch.lanes[i - 1] or ch.lanes[#ch.lanes]
      speeds[#pts] = ch.speed_kmh and ch.speed_kmh[i - 1] or nil
      pts[#pts + 1] = { ch.points[i][1], ch.points[i][2], h or 0 }
    end
  end
  lanes[#pts] = ch.lanes[i1] or ch.lanes[#ch.lanes]
  speeds[#pts] = ch.speed_kmh and ch.speed_kmh[i1] or nil
  local p1 = M.pointAt(ch, s1)
  pts[#pts + 1] = { p1[1], p1[2], h or 0 }
  -- the first segment's attributes belong to the segment s0 lies in
  lanes[1] = ch.lanes[i0] or lanes[1]
  if ch.speed_kmh then speeds[1] = ch.speed_kmh[i0] or speeds[1] end
  local ramps = {}
  for _, r in ipairs(ch.ramps or {}) do
    if r.s_m > s0 + 50 and r.s_m < s1 - 50 then
      local c = {}
      for k, v in pairs(r) do c[k] = v end
      c.s_m = r.s_m - s0
      ramps[#ramps + 1] = c
    end
  end
  local data = { runs = {}, infos = ch.data and ch.data.infos or {} }
  for _, r in ipairs(M.cleanRuns(ch) or {}) do
    if r[2] > s0 and r[1] < s1 then
      data.runs[#data.runs + 1] = { math.max(r[1], s0) - s0, math.min(r[2], s1) - s0, r[3] }
    end
  end
  local spec = { id = id, name = string.format('%s %s', ch.ref ~= '' and ch.ref or (ch.name or 'motorway'), ch.direction or ''),
    points = pts, lanes = lanes, speed_kmh = (ch.speed_kmh and #speeds > 0) and speeds or nil, ramps = ramps,
    data = data, chain = { id = ch.id, state = ch.state, s0 = s0, s1 = s1, length = ch.s[#ch.s], built = ch.built } }
  spec.demand = M.demand(spec, M.profiles())
  M.rampShares(spec)
  return spec
end

-- Demand for the macro model: the data at the upstream end (corridor.entryFlow reads tiers[tier]).
function M.demand(spec, profiles)
  local info = M.infoAtData(spec.data, 0)
  if not info then return { tier = 4, provenance = 'no data runs: typical volume for its lanes' } end
  local tier = M.TIER[info.res] or 4
  local prof = info.profile or (info.prof and profiles[info.prof] and profiles[info.prof].profile) or nil
  local src = { dirAadt = info.dirAadt, profile = prof }
  -- share of articulated trucks (the pool's semi) where the data has it: DfT/WebTRIS artic, HPMS combination units
  local semi = tonumber(info.semiPct)
  local truckShare = semi and math.max(0, math.min(0.4, semi / 100)) or nil
  return { tier = tier, setting = info.urban == false and 'rural' or 'urban', tiers = { [tostring(tier)] = src },
    truckShare = truckShare,
    provenance = string.format('%s: %s (%s), grade %s', M.RES_LABEL[info.res] or info.res, info.src or '?',
      info.profSrc or 'built-in profile', info.grade or '?') }
end

-- On- and off-ramp volumes from the change in daily volume across them (the data's sections usually break at
-- interchanges): an on-ramp carries the increase, an off-ramp takes the decrease. Else the model's defaults.
function M.rampShares(spec)
  local entry = M.infoAtData(spec.data, 0)
  local e = entry and entry.dirAadt
  if not e or e <= 0 then return end
  for _, r in ipairs(spec.ramps) do
    local a, b = M.infoAtData(spec.data, r.s_m - 400), M.infoAtData(spec.data, r.s_m + 400)
    local va, vb = a and a.dirAadt, b and b.dirAadt
    if va and vb and a ~= b then
      if r.kind == 'on' and vb > va * 1.01 then
        r.share = clamp((vb - va) / e, 0.005, 0.5)
        r.fromData = string.format('+%d veh/day', math.floor(vb - va + 0.5))
      elseif r.kind == 'off' and vb < va * 0.99 then
        r.split = clamp((va - vb) / va, 0.01, 0.6)
        r.fromData = string.format('-%d veh/day', math.floor(va - vb + 0.5))
      end
    end
  end
end

-- ------------------------------------------------------------------ pick the road at a point and build a pack
-- The chain under (lat, lon) going the way `heading` points (any way when heading is nil): within maxDist m.
function M.pick(lat, lon, heading, maxDist)
  local best, bestD, bestS, bestE
  for _, c in ipairs(M.chainsNear(lat, lon, math.max(0.003, (maxDist or 30) / 70000))) do
    local ch = M.chain(c.st, c.e)
    if ch then
      local s, d, b = M.project(ch, lat, lon)
      if s and d <= (maxDist or 30) and (not heading or angleDiff(b, heading) < 50) and (not bestD or d < bestD) then
        best, bestD, bestS, bestE = ch, d, s, c
      end
    end
  end
  return best, bestS, bestD, bestE
end

-- The other carriageway of the same road beside point p (bearing b): same ref, the opposite way, within OPP_M.
-- 0.8.2 (owner: "I can see an oncoming road with no traffic"): it was 120 m, and on the WA data 18 % of the road
-- has its carriageways farther apart than that (I-90 and I-5 in the hills, US 395): no oncoming traffic was loaded
-- there at all. Same ref and the opposite bearing keep it the same road.
M.OPP_M = 600
-- 2026-12-04 drive (UT): the chain builder joined I-80 westbound onto I-15 northbound north of Salt Lake City (UT0007
-- runs 46 km up I-15 under ref 'I 80'), so I-15 southbound (ref 'I 15') beside it never matched and the corridor
-- loaded one carriageway: only oncoming traffic, the player's own direction ~2 min late. A ref that shares a part
-- ('I 15;I 80') counts as the same road, and with none, any chain the opposite way within OPP_ANY_M does.
M.OPP_ANY_M = 120
local function sameRef(a, b)
  if a == b then return true end
  for pa in tostring(a):gmatch('[^;]+') do
    for pb in tostring(b):gmatch('[^;]+') do
      if pa:gsub('^%s+', ''):gsub('%s+$', '') == pb:gsub('^%s+', ''):gsub('%s+$', '') then return true end
    end
  end
  return false
end
function M.opposite(main, p, b)
  local best, bestD, bestS
  local any, anyD, anyS
  for _, c in ipairs(M.chainsNear(p[1], p[2], 0.008)) do
    local ch = M.chain(c.st, c.e)
    if ch and ch ~= main then
      local same = main.ref == '' or sameRef(ch.ref, main.ref)
      local s, d, b2 = M.project(ch, p[1], p[2])
      if s and angleDiff(b2, (b + 180) % 360) < 40 then
        if same and d < (main.ref == '' and M.OPP_ANY_M or M.OPP_M) and (not bestD or d < bestD) then
          best, bestD, bestS = ch, d, s
        end
        if d < M.OPP_ANY_M and (not anyD or d < anyD) then
          any, anyD, anyS = ch, d, s
        end
      end
    end
  end
  -- a same-ref chain right beside wins; else the nearest chain the opposite way right beside; else the same ref
  -- farther out (carriageways apart in the hills)
  if best and bestD <= M.OPP_ANY_M then return best, bestS end
  if any then return any, anyS end
  return best, bestS
end

-- Windows are snapped to a grid along the chain (config cell_m, 200 m): the start on a multiple of the grid, the
-- length a whole number of grid steps (the last < 200 m of a chain is left out). Then every macro cell is the same
-- 200 m of road in every window, and stream.lua can move the window on by whole cells, carrying the traffic over.
function M.snap(L, s0, s1, grid)
  if not grid or grid <= 0 then return math.max(0, s0), math.min(L, s1) end
  local top = math.floor(L / grid) * grid
  s0 = clamp(math.floor(s0 / grid) * grid, 0, top)
  s1 = clamp(s0 + math.floor((math.min(s1, top) - s0) / grid + 0.5) * grid, s0, top)
  return s0, s1
end

-- A corridor pack for the window [s0, s1] of chain ch, plus the opposite chain opp (or nil) over the same stretch:
-- its window is the projection of ch's window ends, snapped outward to the grid. s: the player's position on ch.
function M.packFor(ch, s0, s1, opp, opts)
  opts = opts or {}
  local L = ch.s[#ch.s]
  local main, err = M.cut(ch, s0, s1, 'A', opts.h)
  if not main then return nil, err end
  local cws = { main }
  if opp then
    local Lo = opp.s[#opp.s]
    local pa, pb = M.pointAt(ch, s0), M.pointAt(ch, s1)
    local so = opts.so or 0
    local oa = M.project(opp, pa[1], pa[2]) or (so + ((opts.s or s0) - s0))
    local ob = M.project(opp, pb[1], pb[2]) or (so - (s1 - (opts.s or s0)))
    local a, b = math.min(oa, ob), math.max(oa, ob)
    if opts.grid then
      local g = opts.grid
      a, b = math.floor(a / g) * g, math.ceil(b / g) * g
      b = math.min(b, math.floor(Lo / g) * g)
      a = math.max(0, math.min(a, b))
    end
    local cwB = M.cut(opp, a, b, 'B', opts.h)
    if cwB then main.opposite, cwB.opposite = 'B', 'A'; cws[2] = cwB end
  end
  local name = string.format('%s %s (%s)', ch.ref ~= '' and ch.ref or 'motorway', ch.direction or '', ch.state or '?')
  return { version = 1, name = name, created = ch.built, us = { chain = ch.id, state = ch.state, s = opts.s, s0 = s0,
    s1 = s1, length = L, opposite = cws[2] and opp.id or nil },
    provenance = { main.demand.provenance, cws[2] and cws[2].demand.provenance or nil },
    sources = ch.attribution or { 'OpenStreetMap contributors (ODbL 1.0)', 'FHWA HPMS', 'FHWA TMAS' },
    carriageways = cws }
end

-- A chain by its id (from the cache, else read again through its state's index).
function M.chainById(id, st)
  if not id then return nil end
  for _, ch in pairs(cache.chains) do
    if ch and ch.id == id then return ch end
  end
  local idx = st and M.stateIndex(st)
  for _, e in ipairs(idx and idx.chains or {}) do
    if e.id == id then return M.chain(st, e) end
  end
  return nil
end

-- A corridor pack (corridor.fromPack format) round the player: `behind` m back and `ahead` m on along the chain the
-- player is on, plus the opposite carriageway over the same stretch. h: the height (m over the ellipsoid) to give
-- the points (the player's: the mod calibrates the height against the ground as it goes). opts.grid: snap the
-- window (see M.snap).
M.NEAR_M = 450
function M.buildPack(lat, lon, heading, opts)
  opts = opts or {}
  local ok = M.available()
  if not ok then return nil, 'no US highway data installed (see docs/US_DATA.md)' end
  local ch, s = M.pick(lat, lon, heading, opts.maxDist)
  -- a car parked or set down facing the other way (BeamNG.Earth's teleport keeps the old heading) is still on this
  -- road: take the nearest carriageway, the other one comes with it (I-90 Vantage, 2026-12-03: no traffic at all)
  if not ch and heading then ch, s = M.pick(lat, lon, nil, opts.maxDist) end
  -- 0.9.3 (owner: "getting on an on ramp, or near a highway but not on it, I can't see any traffic. Data should load
  -- within a players render distance"): no motorway right under the player, so the nearest one within NEAR_M
  if not ch then ch, s = M.pick(lat, lon, heading, M.NEAR_M) end
  if not ch then ch, s = M.pick(lat, lon, nil, M.NEAR_M) end
  if not ch then return nil, 'no motorway in the US data under the player' end
  local L = ch.s[#ch.s]
  local s0, s1 = M.snap(L, s - (opts.behind or 5000), s + (opts.ahead or 15000), opts.grid)
  local pm = M.pointAt(ch, s)
  local opp, so = M.opposite(ch, pm, M.bearing(M.pointAt(ch, math.max(0, s - 20)), M.pointAt(ch, math.min(L, s + 20))))
  return M.packFor(ch, s0, s1, opp, { h = opts.h, s = s, so = so, grid = opts.grid })
end

-- km of road per grade on a carriageway (from its runs)
function M.gradeKm(data)
  local km = {}
  for _, r in ipairs(data and data.runs or {}) do
    local i = data.infos[r[3] + 1]
    if i then km[i.grade] = (km[i.grade] or 0) + (r[2] - r[1]) / 1000 end
  end
  return km
end

return M
