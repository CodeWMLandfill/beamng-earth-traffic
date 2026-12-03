-- LOD 0 in-game check (0.8.0-test): one chunk for the harness `lua {code}` command, run after the pool is ready and
-- traffic has flowed past the parked player for a while. Returns a table; changes nothing. Suite: `lod0` (WCUSA).
-- PASS when all hold (checks 1 and 2):
--   1 pool: >= 12 items with model simple_traffic and no err
--   2 build.stats.failed == 0, built + cached >= 6
--   3 every shapes entry ok = true, len 3.5-6.5, width 1.5-2.7 (mirrors count), height 1.2-2.4
--   4 standIns empty (no grey stand-in .json the game wrote next to our files)
--   5 tiers.near > 0 and <= cap
--   6 placement: dxy < 0.5 m, bottomMinusRoad within +-0.3 m, the extents' long axis along the heading
--   7 log.moduleErrors empty
--   8 screenshots lod0_a/b: near cars are whole cars (body, wheels, paint colour), no doubled bumpers / wheels, facing
--     their direction of travel
--   9 frameMs with LOD 0 on at most 2 ms above the off phase (lod0_check_off)
-- Informational: swaps.sameConfig / swaps.fromNear (expect >= 0.6; a parked player sees few swaps).
-- Reading a failure: a zero box in (3) or nothing in (8) = the built .dae does not load as a TSStatic (send the near
-- log lines); cars facing backwards = config.t.nearFlip (note it, no rerun needed).
local out = {}
local function try(name, f) local ok, r = pcall(f); out[name] = ok and r or ('ERROR: ' .. tostring(r)) end
local nb = package.loaded['hwTraffic/nearbuild']
local nm = package.loaded['hwTraffic/nearmodels']
local real = package.loaded['hwTraffic/real']
local fleet = package.loaded['hwTraffic/fleet']
local main = rawget(_G, 'hwTraffic_main')
local S = main and main.S
out.loaded = { nearbuild = nb ~= nil, nearmodels = nm ~= nil, version = (package.loaded['hwTraffic/config'] or {}).VERSION }
-- 1) the pool: simplified traffic configs spawned?
try('pool', function()
  local t = {}
  for _, it in ipairs(fleet.items) do t[#t + 1] = { variant = it.variant, model = it.model, config = it.config, err = it.err } end
  return t
end)
try('catalogueBodies', function()
  local n, b = 0, {}
  for body, l in pairs(fleet.catalogue or {}) do n = n + 1; b[body] = #l end
  return { n = n, bodies = b }
end)
-- 2) the model files built from the game's files
try('build', function() return { stats = nb.stats, done = nb.done, why = nb.why } end)
try('shapes', function() return nm.summary() end)
try('near', function() return { materialsOk = nm.materialsOk, stats = nm.stats } end)
-- grey stand-in materials the game writes next to a .dae whose materials it cannot find (would mean the vehicle's
-- materials were not registered): must be none
try('standIns', function() return FS:findFiles('/settings/hwTraffic/near/', '*.json', 0, false, false) end)
try('builtFiles', function()
  local t = {}
  for _, f in ipairs(FS:findFiles('/settings/hwTraffic/near/', '*', 0, false, false) or {}) do t[#t + 1] = f end
  return t
end)
-- 3) tiers now
try('tiers', function()
  local n = { real = 0, near = 0, puppet = 0, micro = 0 }
  for _, id in ipairs(S.W.cor.order) do
    for _, c in ipairs(S.W.mic[id].cars) do if n[c.tier] then n[c.tier] = n[c.tier] + 1 end end
  end
  n.nearFarthest, n.nearRange, n.cap = S.T.nearFarthest, S.T.nearRange, require('hwTraffic/config').nearBudget()
  return n
end)
-- 4) placement: each shown LOD 0 object's world box against the car it draws
try('placement', function()
  local rows = {}
  for car, it in pairs(nm.byCar) do
    local o = scenetree.findObjectById(it.id)
    if o and not it.hidden and #rows < 20 then
      local b = o:getWorldBox()
      local c = b:getCenter()
      local x, y = main.poseOf(car)
      local ex = b:getExtents()
      rows[#rows + 1] = { car = car.id, cfg = car.near and car.near.config, dxy = x and math.sqrt((c.x - x) ^ 2 + (c.y - y) ^ 2),
        bottomMinusRoad = b.minExtents.z - (car.zDraw or 0), extents = { ex.x, ex.y, ex.z }, carLen = car.len,
        heading = { it.dx, it.dy } }
    end
  end
  return rows
end)
-- 5) swaps from LOD 0: same config?
try('swaps', function()
  local n, fromNear, same, fromLod1 = 0, 0, 0, 0
  for _, r in ipairs(real.swaps) do
    if r.dir == 'in' then
      n = n + 1
      if r.tier == 'near' then fromNear = fromNear + 1; if r.nearCfg == r.cfg then same = same + 1 end
      elseif r.tier == 'puppet' then fromLod1 = fromLod1 + 1 end
    end
  end
  return { swapsIn = n, fromNear = fromNear, sameConfig = same, fromLod1 = fromLod1 }
end)
-- 6) errors and the near log lines
try('log', function()
  local d = package.loaded['hwTraffic/diag']
  local t = {}
  for _, l in ipairs(d.recentLog(300)) do
    if l and (l.mod == 'near' or l.lvl == 'E' or (l.mod == 'fleet' and l.lvl ~= 'T')) then t[#t + 1] = l.lvl .. ' ' .. l.mod .. ': ' .. l.msg end
  end
  local errs = {}
  for name, tm in pairs(d.timers) do if (tm.errors or 0) > 0 then errs[name] = tm.errors end end
  return { lines = t, moduleErrors = errs }
end)
out.frameMs = S and S.frameMs
return out
