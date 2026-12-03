-- Paint probe: what the game exposes for factory paints and live recolouring, and what a recolour costs.
-- Run as one chunk through the dev harness (`lua {code}`), on any level with at least one vehicle. Returns a table.
-- It recolours up to two vehicles N times each, alternating two paints, then puts each vehicle's own paint back:
-- one of the game's own traffic vehicles (the simplified traffic models when that game option is on: the ones that
-- matter) and one parked hwTraffic pool car. Falls back to the player's car only when neither exists.
-- Nothing else is changed.
local N = 100
local out = { version = rawget(_G, 'beamng_versionb') or rawget(_G, 'beamng_version') }

-- 1) the API
local vm = rawget(_G, 'core_vehicle_manager')
local cv = rawget(_G, 'core_vehicles')
out.api = {
  liveUpdateVehicleColors = vm and type(vm.liveUpdateVehicleColors) or 'missing',
  getVehicleData = vm and type(vm.getVehicleData) or 'missing',
  createVehiclePaint = type(rawget(_G, 'createVehiclePaint')),
  getModel = cv and type(cv.getModel) or 'missing',
}

-- 2) factory paints per model, the way the mod reads them (paints.lua: model.paints and configs[*].paints)
local function paintKeys(m)
  local ks = {}
  for k in pairs(m or {}) do if tostring(k):lower():find('paint') then ks[#ks + 1] = tostring(k) end end
  table.sort(ks)
  return ks
end
local function sample(tbl)
  for name, p in pairs(tbl or {}) do
    if type(p) == 'table' then
      local f = {}
      for k, v in pairs(p) do f[tostring(k)] = type(v) == 'table' and table.concat((function()
        local t = {}; for i = 1, 4 do t[i] = tostring(v[i]) end; return t end)(), ' ') or tostring(v) end
      return { name = tostring(name), fields = f }
    end
  end
end
-- the game's traffic vehicles first (their model names show whether they are the simplified traffic models)
local names, seen = {}, {}
out.trafficModels = {}
pcall(function()
  local gt = rawget(_G, 'gameplay_traffic')
  for _, id in ipairs(gt and gt.getTrafficList and gt.getTrafficList() or {}) do
    local o = be:getObjectByID(id)
    local j = o and o:getJBeamFilename()
    if j then
      out.trafficModels[j] = (out.trafficModels[j] or 0) + 1
      if not seen[j] then seen[j] = true; names[#names + 1] = j end
    end
  end
end)
for _, j in ipairs({ 'bastion', 'midsize', 'pessima', 'fullsize', 'covet', 'etk800', 'roamer', 'hopper', 'pickup',
  'van', 'lansdale', 'us_semi' }) do
  if not seen[j] then seen[j] = true; names[#names + 1] = j end
end
out.models = {}
for _, name in ipairs(names) do
  local r = {}
  local ok, err = pcall(function()
    local md = cv.getModel(name)
    local m = md and md.model
    if not m then r.missing = true; return end
    r.modelPaintKeys = paintKeys(m)
    local n = 0
    for _ in pairs(type(m.paints) == 'table' and m.paints or {}) do n = n + 1 end
    r.modelPaints = n
    r.sample = sample(m.paints)
    local nc, ncp = 0, 0
    for _, c in pairs(md.configs or {}) do
      nc = nc + 1
      if type(c) == 'table' and type(c.paints) == 'table' then ncp = ncp + 1 end
      if nc == 1 and type(c) == 'table' then r.configPaintKeys = paintKeys(c) end
    end
    r.configs, r.configsWithPaints = nc, ncp
  end)
  if not ok then r.err = tostring(err) end
  out.models[name] = r
end

-- 3) the vehicles to recolour
local targets = {}
pcall(function()
  local gt = rawget(_G, 'gameplay_traffic')
  local id = gt and gt.getTrafficList and gt.getTrafficList()[1]
  if id then targets[#targets + 1] = { why = 'game traffic vehicle', veh = be:getObjectByID(id) } end
end)
pcall(function()
  local real = package.loaded['hwTraffic/real']
  for _, e in ipairs(real and real.pool or {}) do
    if e.state == 'parked' then targets[#targets + 1] = { why = 'parked hwTraffic pool car', veh = be:getObjectByID(e.vid) }; break end
  end
end)
if #targets == 0 then targets[1] = { why = 'player vehicle (no traffic, no pool)', veh = be:getPlayerVehicle(0) } end
if not (vm and vm.liveUpdateVehicleColors) then out.err = 'liveUpdateVehicleColors missing'; return out end

local A = { baseColor = { 0.55, 0.04, 0.04, 1 }, metallic = 0.8, roughness = 0.35, clearcoat = 1, clearcoatRoughness = 0.05 }
local B = { baseColor = { 0.10, 0.28, 0.60, 1 }, metallic = 0.0, roughness = 0.5, clearcoat = 1, clearcoatRoughness = 0.05 }
local function fresh(p)
  return { baseColor = { p.baseColor[1], p.baseColor[2], p.baseColor[3], 1 }, metallic = p.metallic,
    roughness = p.roughness, clearcoat = p.clearcoat, clearcoatRoughness = p.clearcoatRoughness }
end

out.targets = {}
for _, tg in ipairs(targets) do
  local veh = tg.veh
  local r = { why = tg.why }
  out.targets[#out.targets + 1] = r
  if not veh then r.err = 'no vehicle' else
    local vid = veh:getID()
    r.vid, r.model = vid, veh:getJBeamFilename()
    pcall(function() r.partConfig = tostring(veh.partConfig) end)
    local function colorField() local ok, c = pcall(function() return tostring(veh:getField('color', '0')) end); return ok and c or nil end
    local orig
    pcall(function()
      local vd = vm.getVehicleData(vid)
      local p = vd and vd.config and vd.config.paints
      r.configPaintSlots = type(p) == 'table' and #p or nil
      if type(p) == 'table' and type(p[1]) == 'table' then
        local q = {}; for k, v in pairs(p[1]) do q[k] = type(v) == 'table' and { v[1], v[2], v[3], v[4] } or v end
        orig = q
      end
    end)
    r.colorBefore = colorField()
    -- timing: N recolours, alternating red metallic and blue solid, hptimer per call
    local ms, fails, firstErr = {}, 0, nil
    for i = 1, N do
      local t = hptimer()
      local ok, err = pcall(vm.liveUpdateVehicleColors, vid, veh, 1, fresh((i % 2 == 1) and A or B))
      ms[#ms + 1] = t:stop()
      if not ok then fails = fails + 1; firstErr = firstErr or tostring(err) end
      if i == 1 then r.colorAfterFirst = colorField() end   -- expect red 0.55 0.04 0.04
    end
    table.sort(ms)
    local sum = 0; for _, x in ipairs(ms) do sum = sum + x end
    r.timing = { n = N, fails = fails, firstErr = firstErr, meanMs = sum / N, p50Ms = ms[math.floor(N * 0.5)],
      p95Ms = ms[math.floor(N * 0.95)], maxMs = ms[N], minMs = ms[1] }
    r.colorAfterLast = colorField()   -- N even: the last paint was blue 0.10 0.28 0.60
    -- put the vehicle's own paint back
    if orig then
      local ok, err = pcall(vm.liveUpdateVehicleColors, vid, veh, 1, orig)
      r.restored = ok
      r.restoreErr = not ok and tostring(err) or nil
    end
    r.colorEnd = colorField()
  end
end
return out
