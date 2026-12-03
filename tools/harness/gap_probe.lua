-- Road-graph gaps and far heights along the loaded corridor (I-90 drive 2026-12-03: the game's road 50-126 m from
-- our line at s 5470-5620 and 6490-6650 on I 90 eastbound, a soft-body car crashed and the test car left the road
-- there; far-ray heights 420 m under the road 2 km out). Changes nothing.
--   gaps: every 25 m within 4 km of the player, the distance to the nearest game road (map.findClosestRoad) and
--         that road's height against ours; runs over 8 m listed with the nearest road's nodes
--   far:  every 250 m out to 4 km, a ray from 800 m up against the near profile / line, and a ray from 2 m over it
local out = { gaps = {}, far = {} }
local main = rawget(_G, 'hwTraffic_main')
local S = main and main.S
local P = function(n) return package.loaded['hwTraffic/' .. n] end
local geo, world, ground = P('geo'), P('world'), P('ground')
if not (S and S.W and S.cor) then return require('hwTraffic/diag').json({ err = 'no corridor' }) end
local pp = world.playerVehicle():getPosition()
local m = map.getMap()
local function r1(x) return x and math.floor(x * 10 + 0.5) / 10 or nil end
for _, id in ipairs(S.cor.order) do
  local cw = S.cor.cways[id]
  local sP = geo.project(cw.line, pp.x, pp.y) or 0
  local runs, cur = {}, nil
  local n, nBad = 0, 0
  for s = math.max(0, sP - 4000), math.min(cw.line.length, sP + 4000), 25 do
    local x, y, zl = geo.sample(cw.line, s, 0)
    local zp = ground.at(cw, s) or zl
    local ok, n1, n2, d = pcall(map.findClosestRoad, vec3(x, y, zp + 1))
    n = n + 1
    if ok and n1 and d and d > 8 then
      nBad = nBad + 1
      local a = m.nodes[n1]
      if not cur then cur = { s0 = math.floor(s), dMax = 0, n1 = n1, n2 = n2, za = a and r1(a.pos.z), zp = r1(zp), x = r1(x), y = r1(y) }; runs[#runs + 1] = cur end
      cur.s1, cur.dMax = math.floor(s), math.max(cur.dMax, r1(d))
    else
      cur = nil
    end
  end
  out.gaps[#out.gaps + 1] = { id = id, sPlayer = r1(sP), samples = n, over8m = nBad, runs = runs }
  local far = {}
  for d = 0, 4000, 250 do
    for _, sg in ipairs({ 1, -1 }) do
      local s = sP + sg * d
      if s >= 0 and s <= cw.line.length and (d > 0 or sg == 1) then
        local x, y, zl = geo.sample(cw.line, s, 0)
        local zp = ground.at(cw, s)
        local zr = zp or zl
        far[#far + 1] = { s = math.floor(s), d = sg * d, zLine = r1(zl), zProf = r1(zp), zFar = r1(ground.farAt(cw, s)),
          top = r1(world.groundZ(x, y, zr + 796)), near = r1(world.groundZ(x, y, zr - 2)) }
      end
    end
  end
  out.far[#out.far + 1] = { id = id, rows = far }
end
out.player = { x = r1(pp.x), y = r1(pp.y), z = r1(pp.z) }
return require('hwTraffic/diag').json(out)
