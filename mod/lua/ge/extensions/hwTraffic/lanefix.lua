-- hwTraffic lanefix: our lanes onto the game's painted lanes (owner 2026-12-04: "cars not lined up in the lanes";
-- models drove half a lane off the paint). Our carriageway line comes from the US data, BeamNG.Earth draws its road
-- from its own road graph; the two lie up to ~1.5 m apart, varying along the road (lane probe, UT I-80 2026-12-04:
-- mean -0.2 m, samples -1.5 .. +1.0 m). Every STEP m round the player the game road's centre is found under our line
-- (map.findClosestRoad, an edge running along it, within MAX_M in plan), and the offset (m right of travel) is kept;
-- M.at(cw, s) interpolates it, fading to 0 where nothing is known. Drawn cars, swap-ins and the pinned cars (player
-- and soft bodies) all use it, so the model's lanes are the painted ones. M.ON = false turns it off.
local geo = require('hwTraffic/geo')

local M = {}

M.ON = true
M.STEP = 25
M.RANGE_M = 300
M.MAX_M = 2.5          -- an offset larger than this is another road or a bad sample: not used
M.state = {}           -- cwId -> { line, off = { [i] = m | false } }
M.stats = { checks = 0, used = 0 }

local floor, abs = math.floor, math.abs

function M.reset() M.state = {} end

local function st(cw)
  local g = M.state[cw.id]
  if not g or g.line ~= cw.line then g = { line = cw.line, off = {} }; M.state[cw.id] = g end
  return g
end

-- the signed plan offset (m right of travel) of the game road's centre from our line at s, or false
local function measure(cw, s, zAt)
  local mp = rawget(_G, 'map')
  if not (mp and mp.findClosestRoad and mp.getMap) then return false end
  local x, y, z, dx, dy = geo.sample(cw.line, s, 0)
  local ok, n1, n2 = pcall(mp.findClosestRoad, vec3(x, y, (zAt and zAt(cw, s) or z) + 1))
  if not (ok and n1 and n2) then return false end
  local okm, m = pcall(mp.getMap)
  local a, b = okm and m and m.nodes and m.nodes[n1], okm and m and m.nodes and m.nodes[n2]
  if not (a and b and a.pos and b.pos) then return false end
  local ex, ey = b.pos.x - a.pos.x, b.pos.y - a.pos.y
  local l2 = ex * ex + ey * ey
  if l2 < 1 then return false end
  if abs((ex * dx + ey * dy) / math.sqrt(l2)) < 0.95 then return false end      -- a ramp or a crossing road
  local t = math.max(0, math.min(1, ((x - a.pos.x) * ex + (y - a.pos.y) * ey) / l2))
  local cx, cy = a.pos.x + ex * t, a.pos.y + ey * t
  local off = (cx - x) * dy - (cy - y) * dx
  if abs(off) > M.MAX_M then return false end
  return off
end

-- check up to `budget` unknown samples nearest sCentre first
function M.update(cw, sCentre, budget, zAt)
  if not M.ON then return 0 end
  local g = st(cw)
  local i0 = floor(sCentre / M.STEP + 0.5)
  local n = floor(cw.line.length / M.STEP)
  local used = 0
  for k = 0, floor(M.RANGE_M / M.STEP) do
    for _, i in ipairs(k == 0 and { i0 } or { i0 + k, i0 - k }) do
      if i >= 0 and i <= n and g.off[i] == nil then
        if used >= budget then return used end
        used = used + 1
        M.stats.checks = M.stats.checks + 1
        g.off[i] = measure(cw, i * M.STEP, zAt)
      end
    end
  end
  return used
end

-- the offset at s: interpolated between known samples; an unknown or bad sample counts as 0
function M.at(cw, s)
  if not M.ON or not cw or s ~= s then return 0 end
  local g = M.state[cw.id]
  if not g or g.line ~= cw.line then return 0 end
  local u = s / M.STEP
  local i = floor(u)
  local a, b = g.off[i] or 0, g.off[i + 1] or 0
  return a + (b - a) * (u - i)
end

return M
