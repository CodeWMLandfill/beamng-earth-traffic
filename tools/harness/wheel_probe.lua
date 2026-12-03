-- LOD 0 wheels probe (Aidan 2026-12-03: "near player LOD 0 models often have few or no wheels"). The built .dae
-- files hold one tire per config (seen in the user folder): what does the game's vehicle data list? For the first
-- pool cars: every flexbody / prop whose mesh says tire, wheel, hub, the wheels table (hub node positions), and what
-- nearbuild.partsOf makes of it. Also a semi's coupler info as the mod has measured it. Changes nothing.
local out = {}
local real = package.loaded['hwTraffic/real']
local nb = package.loaded['hwTraffic/nearbuild']
local vm = rawget(_G, 'core_vehicle_manager')
local function v3(p)
  if p == nil then return nil end
  local ok, r = pcall(function() return string.format('%.3f %.3f %.3f', p.x or p[1] or 0, p.y or p[2] or 0, p.z or p[3] or 0) end)
  return ok and r or tostring(p)
end
local function key(m) return type(m) == 'string' and (m:find('tire') or m:find('wheel') or m:find('hub') or m:find('rim')) end
local n = 0
for _, e in ipairs(real and real.pool or {}) do
  if n >= 4 then break end
  local ok, d = pcall(vm.getVehicleData, e.vid)
  d = ok and d and (d.vdata or d)
  if type(d) == 'table' and d.flexbodies then
    n = n + 1
    local r = { vid = e.vid, model = e.model, flex = {}, props = {}, wheels = {}, nFlex = 0, flexKeyType = nil }
    for k, f in pairs(d.flexbodies) do
      r.nFlex = r.nFlex + 1
      r.flexKeyType = type(k)
      if type(f) == 'table' and key(f.mesh) and #r.flex < 12 then
        r.flex[#r.flex + 1] = { k = tostring(k), mesh = f.mesh, pos = v3(f.pos), rot = v3(f.rot), nodeOffset = v3(f.nodeOffset), keys = (function() local t = {} for kk in pairs(f) do t[#t + 1] = tostring(kk) end return table.concat(t, ',') end)() }
      end
    end
    for _, p in pairs(d.props or {}) do
      if type(p) == 'table' and key(p.mesh) and #r.props < 8 then r.props[#r.props + 1] = { mesh = p.mesh, idRef = p.idRef, func = p.func } end
    end
    for i, w in pairs(d.wheels or {}) do
      if type(w) == 'table' and #r.wheels < 6 then
        r.wheels[#r.wheels + 1] = { i = i, name = w.name, node1 = w.node1, node2 = w.node2, radius = w.radius,
          keys = (function() local t = {} for kk in pairs(w) do t[#t + 1] = tostring(kk) end return table.concat(t, ',') end)() }
      end
    end
    if nb then
      local okP, parts = pcall(nb.partsOf, d)
      if okP then
        r.parts = {}
        for _, p in ipairs(parts) do if key(p.mesh) then r.parts[#r.parts + 1] = p.mesh .. ' @ ' .. string.format('%.2f %.2f %.2f', p.matrix[4], p.matrix[8], p.matrix[12]) end end
      end
    end
    out[#out + 1] = r
  end
end
local semis = {}
for _, e in ipairs(real and real.pool or {}) do
  if e.trailer then semis[#semis + 1] = { vid = e.vid, fifth = e.fifth, kingpin = e.trailer.kingpin, len = e.len, tractorLen = e.tractorLen, trailerLen = e.trailer.len } end
end
for _, sm in ipairs(semis) do
  sm.fifth = sm.fifth and string.format('%.3f %s', sm.fifth.along, tostring(sm.fifth.up)) or nil
  sm.kingpin = sm.kingpin and string.format('%.3f %s', sm.kingpin.along, tostring(sm.kingpin.up)) or nil
end
return require('hwTraffic/diag').json({ cars = out, semis = semis })
