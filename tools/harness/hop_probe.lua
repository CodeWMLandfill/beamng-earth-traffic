-- Teleport / beside-the-road probe (bug-hunt suites G4 teleport-sweep, G5 beside, 2026-12-03). One chunk for the
-- harness `lua {code}` command; changes nothing. What is drawn round the player right now:
--   cor, onC, beside, loading   the corridor, whether the player is on it / beside it, a soft load running
--   near1500                    model cars within 1.5 km of the player (on any carriageway)
--   stale                       model cars more than 5 km from the player (an old corridor still drawn)
--   lod0, lod1, lod2, soft      drawn counts; lod2Max = the farthest LOD 2 car drawn (m)
local main = rawget(_G, 'hwTraffic_main')
local S = main and main.S
local P = function(n) return package.loaded['hwTraffic/' .. n] end
local world, micro, real = P('world'), P('micro'), P('real')
local imp, pup, near = P('impostors'), P('puppets'), P('nearmodels')
local pv = world and world.playerVehicle()
if not (S and pv) then return { err = 'no mod or player' } end
local pp = pv:getPosition()
local out = { t = world.now(), onC = S.onCorridor, beside = S.beside, loading = S.usJob ~= nil,
  cor = S.cor and S.cor.name, pcw = S.playerCw, why = S.usWhy }
local p = world.pose()
if p then out.lat, out.lon = p.lat, p.lon end
local n15, stale, total = 0, 0, 0
if S.W then
  for _, id in ipairs(S.W.cor.order) do
    local ms = S.W.mic[id]
    for _, c in ipairs(ms.cars) do
      if not c.pinned or c.tier == 'real' then
        local x, y = micro.pose(ms, c, S.W.alpha)
        if x then
          total = total + 1
          local d = math.sqrt((x - pp.x) ^ 2 + (y - pp.y) ^ 2)
          if d < 1500 then n15 = n15 + 1 end
          if d > 5000 then stale = stale + 1 end
        end
      end
    end
  end
end
out.near1500, out.stale, out.total = n15, stale, total
out.lod2, out.lod2Max = imp and imp.stats.drawn, imp and imp.stats.maxD and math.floor(imp.stats.maxD)
out.lod1 = pup and pup.stats.shown
out.lod0 = near and near.stats.shown
out.lod1far = near and near.stats.farShown  -- LOD 1 made from a LOD 0 model (nearmodels.updateFar), not in lod1
local soft, semis = 0, 0
for _, e in ipairs(real and real.pool or {}) do
  if e.state == 'bound' then soft = soft + 1; if e.trailer then semis = semis + 1 end end
end
out.soft, out.semis, out.couple = soft, semis, real and real.stats.couple
out.coupled, out.decoupled, out.wrecks = real and real.stats.coupled, real and real.stats.decoupled, real and real.stats.wrecks
-- chaos suite (2026-12-03): errors caught by diag.run per module, pool states, Lua heap
local diag = P('diag')
local errs, perMod = 0, {}
for name, t in pairs(diag and diag.timers or {}) do
  if (t.errors or 0) > 0 then errs = errs + t.errors; perMod[name] = t.errors end
end
out.errors, out.errMods = errs, perMod
local st = {}
for _, e in ipairs(real and real.pool or {}) do st[e.state] = (st[e.state] or 0) + 1 end
out.pool, out.taken = st, real and real.taken
out.kb = math.floor(collectgarbage('count'))
out.objs = (P('puppets') and P('puppets').stats.objects or 0) + (near and near.stats.objects or 0)
local vel = pv:getVelocity()
out.kmh = math.floor(math.sqrt(vel.x ^ 2 + vel.y ^ 2) * 3.6 + 0.5)
out.player = pv:getId()
local sta = rawget(_G, 'simTimeAuthority')
out.paused = sta and sta.getPause and sta.getPause() or nil
out.timeScale = be.getSimulationTimeScale and be:getSimulationTimeScale() or nil
out.frameMs = S.frameMs and math.floor(S.frameMs) or nil
out.vehicles = be:getObjectCount()
local gt = rawget(_G, 'gameplay_traffic')
out.gameTraffic = gt and gt.getTrafficList and #(gt.getTrafficList() or {}) or nil
-- beside-road (2026-12-03): what the LOD 1 / LOD 0 choice saw
local n, minD = 0, nil
for c in pairs(S.puppetSet or {}) do n = n + 1 end
out.pset = n
for _, id in ipairs(S.W and S.W.cor.order or {}) do
  for _, c in ipairs(S.W.mic[id].cars) do
    if c.camD and (not minD or c.camD < minD) then minD = c.camD end
  end
end
out.minCamD = minD and math.floor(minD)
local cam = world.camera and world.camera()
if cam and cam.x then out.camOff = math.floor(math.sqrt((cam.x - pp.x) ^ 2 + (cam.y - pp.y) ^ 2)); out.camFwd = { math.floor(cam.fx * 100) / 100, math.floor(cam.fy * 100) / 100 } end
out.waitGround = S.waitGround
return out
