-- LOD 1 from LOD 0 + fades, in-game check (0.9.1-test): one chunk for the harness `lua {code}` command, run after the
-- pool is ready, the LOD 0 models are built and the LOD 1 models made from them (suite `lod1`). Returns a table;
-- changes nothing (the fade hold and the field probe put everything back).
-- PASS when all hold (checks 1-4):
--   1 build: lod1Stats.failed == 0, built + cached == the number of LOD 0 models (nearbuild.done that are not false)
--   1b built > 0 (the suite deletes the cache first, so the builder really ran this time; cached > 0 would mean the
--      delete failed and the old files were judged)
--   2 every measured LOD 1 shape ok (shapes[...].ok), size within 8 cm of its LOD 0 box (0.9.1 keeps the box's faces
--     in the edge collapse and fits the rest; run 20261203 had up to -23 cm) and origin
--     within 5 cm (dCx, dCy, dMinZ: an offset frame is exactly what pops at the swap, since LOD 1 is placed with
--     LOD 0's box). Rows with measured = false (no object made yet) are "not measured", not failures.
--   3 tiers: the suite samples this check several times; max farShown > 0 over the samples, no module errors;
--     farClose == 0 (0.9.2: no LOD 1 made from LOD 0 within lod1MinDist_m x 0.85 = 34 m of the camera)
--   4 standIns empty (no grey stand-in .json the game wrote next to our files: the LOD 1 files use the game's own
--     materials by name, like LOD 0)
--   5 placement: each shown LOD 1 object's world box centre within 0.5 m of its car, bottom within +-0.3 m of the road
--   6 fades: fade.stats.errors == 0. Run 20261203_042623_lod1 showed TSStatic ignores alphaFade (a dynamic field
--     only), so 0.9.1 defaults to fadeStatic 'off' (statics never fade, never doubled: a static replaced by another
--     static goes the same frame; one leaving for a soft body / impostor stays solid under it for fade_s). The suite
--     tries fadeStatic 'instance' (instanceColor alpha) for the fade_full (hold 1) / fade_low (hold 0.1) pair at one
--     camera: cars nearly gone in fade_low = it works and can become the default; only the paint fading = partial
--     (keep 'off'); no change = ignored (keep 'off'). lod1_check_held reports instanceColor of a held object.
--     The pop pair (7) runs with fadeStatic 'off', the default.
--   7 look / pop: screenshots pop_before / pop_after at one fixed camera, before and 1 s after nearCap = 0 sends
--     the near LOD 0 cars to LOD 1: the cars must keep their outline, glass, lights and paint (no holes, spikes,
--     shift, or backwards cars). lod1_a / lod1_b are general views.
--   8 frame time (preset as perf-parked, Medium + nearTier): `ours` mean in lod1_on and lod1_on_b within 0.1 ms
--     of the perf-parked baseline; frame p50 / p95 of lod1_off within the lod1_on vs lod1_on_b spread (catches GPU
--     cost of the 2500-triangle meshes that `ours` does not see); same for fades_off vs fades_on / fades_on_b.
--     The builder must be idle (build.busy == false) before the perf phases, else its slices are in the numbers.
local out = {}
local function try(name, f) local ok, r = pcall(f); out[name] = ok and r or ('ERROR: ' .. tostring(r)) end
local nb = package.loaded['hwTraffic/nearbuild']
local nm = package.loaded['hwTraffic/nearmodels']
local fade = package.loaded['hwTraffic/fade']
local meshlod = package.loaded['hwTraffic/meshlod']
local main = rawget(_G, 'hwTraffic_main')
local S = main and main.S
out.loaded = { nearbuild = nb ~= nil, fade = fade ~= nil, meshlod = meshlod ~= nil,
  version = (package.loaded['hwTraffic/config'] or {}).VERSION }
-- 1) the builds
try('build', function()
  local lod0 = 0
  for _, d in pairs(nb.done) do if d then lod0 = lod0 + 1 end end
  local per = {}
  for cfg, l in pairs(nb.lod1) do
    per[cfg] = l and { shape = l.shape, tris0 = l.prof and l.prof.tris0, tris1 = l.prof and l.prof.tris1,
      len = l.prof and l.prof.len, cabLen = l.prof and l.prof.cabLen } or ('failed: ' .. tostring(nb.lod1Why[cfg]))
  end
  return { lod0 = lod0, stats = nb.lod1Stats, busy = nb.busy(), per = per, refused = meshlod and meshlod.stats }
end)
-- 2) LOD 1 boxes against LOD 0 boxes
try('shapes', function()
  local rows = {}
  for cfg, l in pairs(nb.lod1) do
    if l then
      local s1, s0 = nm.shapes[l.shape], nm.shapes[nb.done[cfg] or '']
      local function d(k) return s1 and s0 and s1[k] and s0[k] and (s1[k] - s0[k]) end
      local measured = s1 ~= nil and s0 ~= nil and s1.ok ~= nil and s0.ok ~= nil
      local dl, dw, dh, dx, dy, dz = d('len'), d('width'), d('height'), d('cx'), d('cy'), d('minZ')
      local pass = nil
      if measured and s1.ok and dl then
        pass = math.abs(dl) <= 0.08 and math.abs(dw) <= 0.08 and math.abs(dh) <= 0.08
          and math.abs(dx) <= 0.05 and math.abs(dy) <= 0.05 and math.abs(dz) <= 0.05
      elseif measured then pass = false end
      rows[cfg] = { measured = measured, pass = pass, ok = s1 and s1.ok, err = s1 and s1.err,
        dCx = dx, dCy = dy, dMinZ = dz,
        dLen = dl, dWidth = dw, dHeight = dh,
        objects = nm.pool[l.shape] and #nm.pool[l.shape] or 0 }
    end
  end
  return rows
end)
-- 3) tiers now
try('tiers', function()
  local n = { real = 0, near = 0, puppet = 0, micro = 0 }
  for _, id in ipairs(S.W.cor.order) do
    for _, c in ipairs(S.W.mic[id].cars) do if n[c.tier] then n[c.tier] = n[c.tier] + 1 end end
  end
  local far, lookalike = 0, 0
  local farClose, nearestFar = 0, nil
  for c in pairs(S.farSet or {}) do
    far = far + 1
    if c.camD and c.camD < 34 then farClose = farClose + 1 end
    if c.camD and (not nearestFar or c.camD < nearestFar) then nearestFar = c.camD end
  end
  n.farClose, n.nearestFar = farClose, nearestFar
  for _ in pairs(S.lod1Set or {}) do lookalike = lookalike + 1 end
  n.lod1FromNear, n.lod1Lookalike = far, lookalike
  n.farShown, n.nearShown = nm.stats.farShown, nm.stats.shown
  return n
end)
-- 4) stand-ins
try('standIns', function() return FS:findFiles('/settings/hwTraffic/near/', '*.json', 0, false, false) end)
try('files', function()
  return { lod1 = #(FS:findFiles('/settings/hwTraffic/near/', '*_l1v*.dae', 0, false, false) or {}),
    profiles = #(FS:findFiles('/settings/hwTraffic/lod1/', '*.json', 0, false, false) or {}) }
end)
-- 5) placement of the shown LOD 1 objects
try('placement', function()
  local rows = {}
  for car, it in pairs(nm.far.byCar) do
    local o = scenetree.findObjectById(it.id)
    if o and not it.hidden and #rows < 20 then
      local b = o:getWorldBox()
      local c = b:getCenter()
      local x, y = main.poseOf(car)
      local ex = b:getExtents()
      rows[#rows + 1] = { car = car.id, cfg = car.near and car.near.config, dxy = x and math.sqrt((c.x - x) ^ 2 + (c.y - y) ^ 2),
        bottomMinusRoad = b.minExtents.z - (car.zDraw or 0), extents = { ex.x, ex.y, ex.z }, carLen = car.len, alpha = it.a }
    end
  end
  return rows
end)
-- 6) fades: counters, and whether TSStatic really has the fade fields (several ways to list an object's fields)
try('fade', function() return { stats = fade.stats, lastError = fade.lastError, on = fade.on(), vehicles = fade.vehicles } end)
try('fieldProbe', function()
  local _, it = next(nm.far.byCar)
  if not it then _, it = next(nm.byCar) end
  local held = fade.hold
  local o = it and scenetree.findObjectById(it.id)
  if not o then return 'no LOD 0 / LOD 1 object shown' end
  local r = { class = o.getClassName and o:getClassName() or '?', hold = held, itFaded = it.faded,
    fadeStatic = (package.loaded['hwTraffic/config'] or { t = {} }).t.fadeStatic, ia = it.ia }
  pcall(function() r.instanceColor = o:getField('instanceColor', 0) end)
  for _, fn in ipairs({ 'getFields', 'getFieldList', 'getStaticFields', 'getDynamicFields' }) do
    local ok, t = pcall(function() return o[fn](o) end)
    if ok and type(t) == 'table' then
      local has, n = {}, 0
      for k, v in pairs(t) do
        n = n + 1
        local name = type(k) == 'string' and k or (type(v) == 'string' and v) or (type(v) == 'table' and (v.name or v[1]))
        if type(name) == 'string' and name:lower():find('fade', 1, true) then has[#has + 1] = name end
      end
      r[fn] = { n = n, fadeFields = has }
    else
      r[fn] = ok and type(t) or ('ERROR ' .. tostring(t))
    end
  end
  local ok, v = pcall(function() return o:getField('alphaFadeEnable', 0) end)
  r.alphaFadeEnable = ok and v or ('ERROR ' .. tostring(v))
  -- the verdict: a real (static) field is honoured by the engine; one only among the dynamic fields is not
  local st = type(r.getStaticFields) == 'table' and r.getStaticFields.fadeFields or {}
  local dy = type(r.getDynamicFields) == 'table' and r.getDynamicFields.fadeFields or {}
  local inStatic, inDynamic = false, false
  for _, n in ipairs(st) do if n:lower() == 'alphafadeenable' then inStatic = true end end
  for _, n in ipairs(dy) do if n:lower() == 'alphafadeenable' then inDynamic = true end end
  r.verdict = inStatic and 'static field (engine should honour it)'
    or (inDynamic and 'dynamic only (engine ignores distance fade)') or 'not listed (judge by the screenshots)'
  return r
end)
-- 7) errors and the near log lines
try('log', function()
  local d = package.loaded['hwTraffic/diag']
  local t = {}
  for _, l in ipairs(d.recentLog(300)) do
    if l and (l.mod == 'near' or l.lvl == 'E') then t[#t + 1] = l.lvl .. ' ' .. l.mod .. ': ' .. l.msg end
  end
  local errs = {}
  for name, tm in pairs(d.timers) do if (tm.errors or 0) > 0 then errs[name] = tm.errors end end
  return { lines = t, moduleErrors = errs }
end)
out.frameMs = S and S.frameMs
return out
