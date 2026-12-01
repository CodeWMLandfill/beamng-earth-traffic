-- hwTraffic geo: polylines measured by distance along them (s, metres), lateral offsets, and projection
-- of a world point onto a polyline. Pure Lua: no engine calls, so it runs in the offline tests.
-- Convention: lane offsets are metres to the RIGHT of the direction of travel.
local M = {}

local sqrt, floor, max, min, huge = math.sqrt, math.floor, math.max, math.min, math.huge

M.BUCKET_M = 50

-- pts: array of {x, y, z}. Returns a polyline or nil (fewer than 2 distinct points).
function M.polyline(pts)
  local p = { xs = {}, ys = {}, zs = {}, ss = {}, n = 0, length = 0 }
  for _, v in ipairs(pts) do
    local x, y, z = v[1] or v.x, v[2] or v.y, v[3] or v.z or 0
    local n = p.n
    local d = n > 0 and sqrt((x - p.xs[n]) ^ 2 + (y - p.ys[n]) ^ 2) or 0
    if n == 0 or d > 0.05 then
      n = n + 1
      p.n = n
      p.xs[n], p.ys[n], p.zs[n] = x, y, z
      p.length = p.length + d
      p.ss[n] = p.length
    end
  end
  if p.n < 2 then return nil end
  M.index(p)
  return p
end

-- Spatial buckets of segments for fast projection.
function M.index(p)
  local b, B = {}, M.BUCKET_M
  for i = 1, p.n - 1 do
    local x0, x1 = min(p.xs[i], p.xs[i + 1]), max(p.xs[i], p.xs[i + 1])
    local y0, y1 = min(p.ys[i], p.ys[i + 1]), max(p.ys[i], p.ys[i + 1])
    for gx = floor(x0 / B), floor(x1 / B) do
      for gy = floor(y0 / B), floor(y1 / B) do
        local k = gx * 1000003 + gy
        local t = b[k]
        if not t then t = {}; b[k] = t end
        t[#t + 1] = i
      end
    end
  end
  p.buckets = b
end

-- Segment index containing s (binary search), clamped.
local function seg(p, s)
  if s <= 0 then return 1 end
  if s >= p.length then return p.n - 1 end
  local lo, hi = 1, p.n
  while hi - lo > 1 do
    local mid = floor((lo + hi) / 2)
    if p.ss[mid] <= s then lo = mid else hi = mid end
  end
  return lo
end
M.seg = seg

-- Position and unit direction at s, shifted `off` metres to the right. Returns x, y, z, dx, dy.
-- Corners are mitred over CORNER_M so offset lanes do not jump at a vertex.
function M.sample(p, s, off)
  local i = seg(p, s)
  local x0, y0, x1, y1 = p.xs[i], p.ys[i], p.xs[i + 1], p.ys[i + 1]
  local L = p.ss[i + 1] - p.ss[i]
  local t = L > 0 and (s - p.ss[i]) / L or 0
  if t < 0 then t = 0 elseif t > 1 then t = 1 end
  local dx, dy = (x1 - x0) / L, (y1 - y0) / L
  local x, y = x0 + (x1 - x0) * t, y0 + (y1 - y0) * t
  local z = p.zs[i] + (p.zs[i + 1] - p.zs[i]) * t
  if off and off ~= 0 then
    -- right of travel in a Z-up frame: (dy, -dx)
    x, y = x + dy * off, y - dx * off
  end
  return x, y, z, dx, dy
end

-- Project (x, y) onto p. Returns s, lateral (metres right of travel, signed), squared distance.
-- `hint` (an s) limits the search to nearby segments when given; falls back to the buckets, then all.
function M.project(p, x, y, hint, radius)
  local best, bs, blat = huge, nil, nil
  local function try(i)
    local x0, y0 = p.xs[i], p.ys[i]
    local ex, ey = p.xs[i + 1] - x0, p.ys[i + 1] - y0
    local L2 = ex * ex + ey * ey
    if L2 <= 0 then return end
    local t = ((x - x0) * ex + (y - y0) * ey) / L2
    if t < 0 then t = 0 elseif t > 1 then t = 1 end
    local px, py = x0 + ex * t, y0 + ey * t
    local d2 = (x - px) ^ 2 + (y - py) ^ 2
    if d2 < best then
      local L = sqrt(L2)
      best = d2
      bs = p.ss[i] + t * L
      -- right of travel is (ey, -ex)/L
      blat = ((x - px) * ey - (y - py) * ex) / L
    end
  end
  if hint then
    local r = radius or 200
    local a, b = seg(p, hint - r), seg(p, hint + r)
    for i = a, b do try(i) end
    if bs then return bs, blat, best end
  end
  local B = M.BUCKET_M
  local gx, gy = floor(x / B), floor(y / B)
  local seen = {}
  for ring = 0, 3 do
    for ix = gx - ring, gx + ring do
      for iy = gy - ring, gy + ring do
        if ring == 0 or ix == gx - ring or ix == gx + ring or iy == gy - ring or iy == gy + ring then
          local t = p.buckets and p.buckets[ix * 1000003 + iy]
          if t then for _, i in ipairs(t) do if not seen[i] then seen[i] = true; try(i) end end end
        end
      end
    end
    if bs and best <= ((ring + 0.5) * B) ^ 2 then return bs, blat, best end
  end
  if not bs then for i = 1, p.n - 1 do try(i) end end
  return bs, blat, best
end

-- Heading (radians, atan2 of the travel direction) at s.
function M.heading(p, s)
  local _, _, _, dx, dy = M.sample(p, s, 0)
  return math.atan2(dy, dx)
end

-- Curvature-free length check helper: cut a polyline into a new one between s0 and s1.
function M.slice(p, s0, s1)
  local pts = {}
  local x, y, z = M.sample(p, s0, 0)
  pts[1] = { x, y, z }
  for i = 1, p.n do
    if p.ss[i] > s0 and p.ss[i] < s1 then pts[#pts + 1] = { p.xs[i], p.ys[i], p.zs[i] } end
  end
  x, y, z = M.sample(p, s1, 0)
  pts[#pts + 1] = { x, y, z }
  return M.polyline(pts)
end

-- Equirectangular lat/lon -> local metres (only for offline tools and tests; in game BeamNG.Earth's toGame is used).
function M.llToLocal(lat, lon, lat0, lon0)
  local R = 6378137
  local x = math.rad(lon - lon0) * R * math.cos(math.rad(lat0))
  local y = math.rad(lat - lat0) * R
  return x, y
end

return M
