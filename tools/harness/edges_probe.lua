-- Diagnostic (2026-12-04, lanes on I-80 SLC): every game road-graph edge near our line on carriageway CW between S0 and
-- S1, every STEP m: its lanes string, radii, one-way, how it runs against our line (cos), where its centre lies (m right
-- of our line) and its height against our road; plus what map.findClosestRoad returns at our centre line.
local CW, S0, S1, STEP, NEAR = '%s', %d, %d, %d, 120
local main = rawget(_G, 'hwTraffic_main')
local geo = package.loaded['hwTraffic/geo']
local ground = package.loaded['hwTraffic/ground']
if not (main and main.S and main.S.cor and geo) then return { err = 'mod not loaded' } end
local cw = main.S.cor.cways[CW]
if not cw then return { err = 'no cw ' .. CW } end
local m = map.getMap()
local out = {}
local seen = {}
for s = S0, S1, STEP do
  local x, y, z, dx, dy = geo.sample(cw.line, s, 0)
  local zr = ground and ground.at and ground.at(cw, s) or z
  local row = { s = s, z = zr and math.floor(zr * 10) / 10, edges = {} }
  for id, nd in pairs(m.nodes) do
    for id2, e in pairs(nd.links or {}) do
      local key = id < id2 and id .. '|' .. id2 or id2 .. '|' .. id
      local inN = e.inNode or id
      local outN = inN == id and id2 or id
      local A, B = m.nodes[inN], m.nodes[outN]
      if A and B then
        local pa, pb = e.inPos or A.pos, e.outPos or B.pos
        local ex, ey = pb.x - pa.x, pb.y - pa.y
        local l2 = ex * ex + ey * ey
        if l2 > 0.25 then
          local t = ((x - pa.x) * ex + (y - pa.y) * ey) / l2
          if t >= -0.05 and t <= 1.05 then
            local tc = math.max(0, math.min(1, t))
            local cx, cy = pa.x + ex * tc, pa.y + ey * tc
            local d = math.sqrt((cx - x) ^ 2 + (cy - y) ^ 2)
            if d < NEAR then
              local l = math.sqrt(l2)
              local cz = pa.z + (pb.z - pa.z) * tc
              row.edges[#row.edges + 1] = string.format('%%s lanes=%%s r=%%.1f/%%.1f ow=%%s cos=%%.2f off=%%.1f dz=%%.1f len=%%.0f',
                key, tostring(e.lanes), e.inRadius or A.radius or -1, e.outRadius or B.radius or -1, tostring(e.oneWay),
                (ex * dx + ey * dy) / l, (cx - x) * dy - (cy - y) * dx, cz - (zr or cz), l)
            end
          end
        end
      end
    end
  end
  table.sort(row.edges)
  -- de-dup (each edge is listed from both nodes)
  local u, last = {}, nil
  for _, e in ipairs(row.edges) do if e ~= last then u[#u + 1] = e end last = e end
  row.edges = u
  local lf = package.loaded['hwTraffic/lanefix']
  local g = lf and lf.state[CW]
  local smp = g and g.k[math.floor(s / lf.STEP + 0.5)]
  if smp then
    local cs = {}
    for i = 1, #(smp.cands or {}), 2 do cs[#cs + 1] = string.format('%%.2f', smp.cands[i]) end
    row.fix = string.format('ok=%%s a=%%s b=%%s ta=%%s free=%%s why=%%s cands=%%s', tostring(smp.ok),
      smp.a and string.format('%%.2f', smp.a) or '-', smp.b and string.format('%%.3f', smp.b) or '-',
      smp.ta and string.format('%%.2f', smp.ta) or '-', smp.free and string.format('%%.2f', smp.free) or '-',
      tostring(smp.why), table.concat(cs, ','))
  end
  local micro = package.loaded['hwTraffic/micro']
  row.n = micro and micro.lanesSmooth and micro.lanesSmooth(cw, s)
  local ok, n1, n2 = pcall(map.findClosestRoad, vec3(x, y, (zr or z) + 1))
  row.closest = ok and tostring(n1) .. '|' .. tostring(n2) or 'err'
  out[#out + 1] = row
end
local nN = 0
for _ in pairs(m.nodes) do nN = nN + 1 end
local pp = be:getPlayerVehicle(0):getPosition()
return { rows = out, nodes = nN, player = { math.floor(pp.x), math.floor(pp.y), math.floor(pp.z) } }
