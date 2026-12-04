-- Our lanes against the game's road (owner 2026-12-04: "cars not lined up in the lanes", models follow the pack's
-- lane lines, not BeamNG.Earth's painted ones). Every 50 m within 1 km of the player on each carriageway: the game
-- road edge found under our line (map.findClosestRoad), its width (2 x node radius) against ours (lanes x
-- laneWidth_m), and how far its centre lies right of our line. Changes nothing.
local out = { cws = {} }
local main = rawget(_G, 'hwTraffic_main')
local S = main and main.S
local P = function(n) return package.loaded['hwTraffic/' .. n] end
local geo, world, ground, micro, config, lanefix = P('geo'), P('world'), P('ground'), P('micro'), P('config'), P('lanefix')
if not (S and S.W and S.cor) then return require('hwTraffic/diag').json({ err = 'no corridor' }) end
local pp = world.playerVehicle():getPosition()
local m = map.getMap()
local function r2(x) return x and math.floor(x * 100 + 0.5) / 100 or nil end
for _, id in ipairs(S.cor.order) do
  local cw = S.cor.cways[id]
  local sP = geo.project(cw.line, pp.x, pp.y) or 0
  local rows, sumW, sumOff, n, sumR = {}, 0, 0, 0, 0
  for s = math.max(0, sP - 1000), math.min(cw.line.length, sP + 1000), 50 do
    local x, y, zl, dx, dy = geo.sample(cw.line, s, 0)
    local zp = ground.at(cw, s) or zl
    local ok, n1, n2 = pcall(map.findClosestRoad, vec3(x, y, zp + 1))
    local a, b = ok and m.nodes[n1], ok and m.nodes[n2]
    if a and b then
      local ex, ey = b.pos.x - a.pos.x, b.pos.y - a.pos.y
      local l2 = ex * ex + ey * ey
      local t = l2 > 0 and math.max(0, math.min(1, ((x - a.pos.x) * ex + (y - a.pos.y) * ey) / l2)) or 0
      local cx, cy = a.pos.x + ex * t, a.pos.y + ey * t
      local rr = (a.radius or 0) + ((b.radius or 0) - (a.radius or 0)) * t
      local along = l2 > 0 and math.abs((ex * dx + ey * dy) / math.sqrt(l2)) or 0
      local off = (cx - x) * dy - (cy - y) * dx           -- + = right of travel
      local lanes = micro.lanesSmooth and micro.lanesSmooth(cw, s) or 0
      if along > 0.9 and math.abs(off) < 15 then
        n = n + 1; sumW = sumW + 2 * rr; sumOff = sumOff + off; sumR = sumR + 2 * rr / math.max(1, lanes)
        if #rows < 12 then
          rows[#rows + 1] = { s = math.floor(s), lanes = r2(lanes), ourW = r2(lanes * config.v.laneWidth_m), gameW = r2(2 * rr),
            off = r2(off), fix = lanefix and r2(lanefix.at(cw, s)) or nil, oneWay = a.oneWay or nil }
        end
      end
    end
  end
  out.cws[#out.cws + 1] = { id = id, name = cw.name, sPlayer = math.floor(sP), samples = n,
    meanGameW = n > 0 and r2(sumW / n) or nil, meanOff = n > 0 and r2(sumOff / n) or nil,
    meanGameLaneW = n > 0 and r2(sumR / n) or nil, rows = rows }
end
return require('hwTraffic/diag').json(out)
