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
local soft, semis = 0, 0
for _, e in ipairs(real and real.pool or {}) do
  if e.state == 'bound' then soft = soft + 1; if e.trailer then semis = semis + 1 end end
end
out.soft, out.semis, out.couple = soft, semis, real and real.stats.couple
out.coupled, out.decoupled, out.wrecks = real and real.stats.coupled, real and real.stats.decoupled, real and real.stats.wrecks
return out
