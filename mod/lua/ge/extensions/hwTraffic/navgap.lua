-- hwTraffic navgap: where the game's road graph has no road along our carriageway.
-- I-90 drive 2026-12-03 (Vantage): BeamNG.Earth's road graph leaves out 75-150 m stretches of I-90 (bridges over
-- ravines); there the nearest game road is 100+ m away. A soft-body car routed across such a gap (ai.driveUsingPath
-- with waypoints on both sides) was sent round by another road or straight off the freeway: one crashed, and the
-- player's own test car left the road there (owner: "cars driving off the road near I-90 by the Columbia river").
-- Every STEP m round the player each carriageway is checked once with map.findClosestRoad (a few a frame); a sample
-- farther than GAP_M from any game road is a gap. real.lua plans no route across one, tiers.lua keeps cars about to
-- cross one on the model (LOD 0 / LOD 1, which follow our line and need no road graph).
local M = {}

M.STEP = 25
M.GAP_M = 8
-- Only round the player: the game's road graph is there only about 450 m round the player, so a sample checked
-- farther out found no road and was marked a gap for good (I-405 drive 2026-12-03: every car ahead was kept off
-- soft-body physics, none was bound in 8 minutes). Was 1500. A sample first checked near the edge of that and
-- found bad is checked once more when the player is within RECHECK_M of it (the graph there may have been filling).
M.RANGE_M = 250
M.RECHECK_M = 120
M.state = {}          -- cwId -> { line, bad = { [i] = true | false } }
M.stats = { checks = 0, gaps = 0 }

local floor = math.floor

local function st(cw)
  local g = M.state[cw.id]
  if not g or g.line ~= cw.line then g = { line = cw.line, bad = {}, sure = {} }; M.state[cw.id] = g end
  return g
end

function M.reset() M.state = {} end

-- check up to `budget` unknown samples nearest sCentre first; returns the number used
function M.update(cw, sCentre, budget, closest)
  local g = st(cw)
  local geo = require('hwTraffic/geo')
  closest = closest or function(x, y, z)
    local mp = rawget(_G, 'map')
    if not (mp and mp.findClosestRoad) then return nil end
    local ok, n1, n2, d = pcall(mp.findClosestRoad, vec3(x, y, z))
    if not (ok and n1) then return nil end
    -- 2026-12-04 drive (I-80 UT: a "road graph gap" every ~5 s, close cars dropped to the model 1.5 m from the player):
    -- the distance is 3D, and the height asked at (the profile) can be metres off the graph's. A gap is about the
    -- plan: the distance in plan to the edge found
    local okm, m = pcall(mp.getMap)
    local nodes = okm and m and m.nodes
    local a, b = nodes and n1 and nodes[n1], nodes and n2 and nodes[n2]
    if a and b and a.pos and b.pos then
      local ax, ay, ex, ey = a.pos.x, a.pos.y, b.pos.x - a.pos.x, b.pos.y - a.pos.y
      local l2 = ex * ex + ey * ey
      local t = l2 > 0 and math.max(0, math.min(1, ((x - ax) * ex + (y - ay) * ey) / l2)) or 0
      local px, py = ax + ex * t - x, ay + ey * t - y
      return math.sqrt(px * px + py * py)
    end
    return d
  end
  local i0 = floor(sCentre / M.STEP + 0.5)
  local n = floor(cw.line.length / M.STEP)
  local used = 0
  for k = 0, floor(M.RANGE_M / M.STEP) do
    for _, i in ipairs(k == 0 and { i0 } or { i0 + k, i0 - k }) do
      local again = g.bad[i] and not g.sure[i] and math.abs(i * M.STEP - sCentre) < M.RECHECK_M
      if again then g.sure[i] = true; g.bad[i] = nil; M.stats.gaps = M.stats.gaps - 1 end
      if i >= 0 and i <= n and g.bad[i] == nil then
        if used >= budget then return used end
        used = used + 1
        local x, y, z = geo.sample(cw.line, i * M.STEP, 0)
        local zr = require('hwTraffic/ground').at(cw, i * M.STEP) or z
        local d = closest(x, y, zr + 1)
        M.stats.checks = M.stats.checks + 1
        if math.abs(i * M.STEP - sCentre) < M.RECHECK_M then g.sure[i] = true end
        if d == nil then
          g.bad[i] = false                 -- no road graph at all (a stock map without one): not a gap
        else
          g.bad[i] = d > M.GAP_M
          if g.bad[i] then M.stats.gaps = M.stats.gaps + 1 end
        end
      end
    end
  end
  return used
end

-- the first gap sample in [s0, s1] (its s), or nil; unchecked samples count as road
function M.first(cw, s0, s1)
  local g = M.state[cw.id]
  if not g or g.line ~= cw.line then return nil end
  for i = floor(s0 / M.STEP), floor(s1 / M.STEP) + 1 do
    if g.bad[i] then return i * M.STEP end
  end
  return nil
end

return M
