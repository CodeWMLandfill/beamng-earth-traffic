-- Diagnostic (2026-12-04, ramp lanes): for every ramp zone of a loaded carriageway within RANGE_M of the player, every
-- STEP m from ZONE_PAD m before the zone to ZONE_PAD m after it: where our ramp lane (-1) and lane 0 are drawn (lanefix
-- map, m right of our line), and every game road-graph edge within NEAR m of our line there: lanes string, radii,
-- one-way, how it runs against our line (cos), where its centre lies (m right of our line), height against our road.
-- Changes nothing. Output rows are strings to keep the result small.
local RANGE_M, STEP, ZONE_PAD, NEAR = 700, 10, 80, 40
local main = rawget(_G, 'hwTraffic_main')
local geo = package.loaded['hwTraffic/geo']
local micro = package.loaded['hwTraffic/micro']
local lf = package.loaded['hwTraffic/lanefix']
local ground = package.loaded['hwTraffic/ground']
if not (main and main.S and main.S.cor and geo and micro and lf) then return { err = 'mod not loaded' } end
local S = main.S
local m = map.getMap()
local pp = be:getPlayerVehicle(0):getPosition()
local out = {}
local function edgesNear(x, y, z, dx, dy)
  local rows = {}
  for id, nd in pairs(m.nodes) do
    for id2, e in pairs(nd.links or {}) do
      if id < id2 then
        local inN = e.inNode or id
        local outN = inN == id and id2 or id
        local A, B = m.nodes[inN], m.nodes[outN]
        if A and B then
          local pa, pb = e.inPos or A.pos, e.outPos or B.pos
          local ex, ey = pb.x - pa.x, pb.y - pa.y
          local l2 = ex * ex + ey * ey
          if l2 > 0.25 then
            local t = ((x - pa.x) * ex + (y - pa.y) * ey) / l2
            if t >= -0.02 and t <= 1.02 then
              local tc = math.max(0, math.min(1, t))
              local cx, cy = pa.x + ex * tc, pa.y + ey * tc
              local off = (cx - x) * dy - (cy - y) * dx
              if math.abs(off) < NEAR then
                local l = math.sqrt(l2)
                local cz = (pa.z or 0) + ((pb.z or 0) - (pa.z or 0)) * tc
                local ra, rb = e.inRadius or A.radius or -1, e.outRadius or B.radius or -1
                rows[#rows + 1] = string.format('%s lanes=%s r=%.1f ow=%s cos=%.2f off=%.1f dz=%.1f t=%.2f len=%.0f',
                  string.sub(tostring(id), 1, 8) .. '|' .. string.sub(tostring(id2), 1, 8), tostring(e.lanes),
                  ra + (rb - ra) * tc, tostring(e.oneWay), (ex * dx + ey * dy) / l, off, cz - z, t, l)
              end
            end
          end
        end
      end
    end
  end
  table.sort(rows, function(a, b) return tonumber(a:match('off=(%S+)')) < tonumber(b:match('off=(%S+)')) end)
  return rows
end
for _, id in ipairs(S.cor.order or {}) do
  local cw = S.cor.cways[id]
  for j, r in ipairs(cw and cw.ramps or {}) do
    local z0, z1
    if r.kind == 'on' then z0, z1 = r.s, r.s + r.length else z0, z1 = r.s - r.length, r.s + 40 end
    local xm, ym = geo.sample(cw.line, (z0 + z1) / 2, 0)
    if xm and (xm - pp.x) ^ 2 + (ym - pp.y) ^ 2 < RANGE_M * RANGE_M then
      local zone = { cw = id, j = j, kind = r.kind, s = r.s, length = r.length, lanes = r.lanes, name = r.name,
        motorway = r.motorway, rows = {} }
      for s = math.max(0, z0 - ZONE_PAD), math.min(cw.line.length, z1 + ZONE_PAD), STEP do
        local x, y, z, dx, dy = geo.sample(cw.line, s, 0)
        local zr = ground and ground.at and ground.at(cw, s) or z
        local a, b = lf.mapAB(cw, s)
        local l0, lm1 = micro.laneLat(cw, 0, s), micro.laneLat(cw, -1, s)
        local smp = lf.state[id] and lf.state[id].k[math.floor(s / lf.STEP + 0.5)]
        zone.rows[#zone.rows + 1] = {
          s = s, n = micro.lanesSmooth(cw, s), inZone = micro.rampZone(cw, s) ~= nil,
          lane0 = string.format('%.2f', a + b * l0), ramp = string.format('%.2f', a + b * lm1),
          fix = smp and string.format('ok=%s a=%s b=%s why=%s', tostring(smp.ok), smp.a and string.format('%.2f', smp.a)
            or '-', smp.b and string.format('%.3f', smp.b) or '-', tostring(smp.why)) or 'none',
          edges = edgesNear(x, y, zr or z, dx, dy) }
      end
      out[#out + 1] = zone
    end
  end
end
local nN = 0
for _ in pairs(m.nodes) do nN = nN + 1 end
return { zones = out, nodes = nN, player = { math.floor(pp.x), math.floor(pp.y), math.floor(pp.z) } }
