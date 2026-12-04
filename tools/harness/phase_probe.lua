-- Phase probe (Aidan, 2026-12-03: "if I fly into oncoming at high speed i phase through cars", "I can drive into LOD
-- cars and they dont swap out"). One chunk for the harness `lua {code}` command, with MODE set by the suite:
--   install  wraps fade.update with a per-frame check: the player's box against every model car's box (micro.pose).
--            A model car (no soft body) overlapping the player is a PHASE (the player drives through it); a soft body
--            overlapping is a real contact.
--   launch   puts the player on the other carriageway's lane LANE, facing against its traffic, at SPEED m/s
--   summary  counts
local MODE, LANE, SPEED, PAD = '%s', %d, %f, %f
local P = function(n) return package.loaded['hwTraffic/' .. n] end
local fade, micro, tiers, geo, ground, real = P('fade'), P('micro'), P('tiers'), P('geo'), P('ground'), P('real')
local main = rawget(_G, 'hwTraffic_main')
if not (fade and micro and main and main.S) then return { err = 'mod not loaded' } end
local S = main.S
if MODE == 'install' then
  local T = { frames = 0, phaseFrames = 0, phaseCars = {}, nPhaseCars = 0, contactCars = {}, nContact = 0, worst = {},
    gaveCars = {}, nGave = 0 }
  rawset(_G, '__hwtPhase', T)
  local function sample()
    if not (S.W and S.cor) then return end
    local pv = be:getPlayerVehicle(0)
    if not pv then return end
    T.frames = T.frames + 1
    local ok, bb = pcall(function() return pv:getSpawnWorldOOBB() end)
    local c = ok and bb and bb:getCenter() or pv:getPosition()
    local d = pv:getDirectionVector()
    local n = math.sqrt(d.x * d.x + d.y * d.y); if n < 1e-3 then return end
    local pb = { x = c.x, y = c.y, dx = d.x / n, dy = d.y / n, len = 4.4, width = 1.8 }
    local vel = pv:getVelocity()
    local spd = math.sqrt(vel.x * vel.x + vel.y * vel.y)
    local any = false
    for _, id in ipairs(S.cor.order) do
      local ms = S.W.mic[id]
      for _, car in ipairs(ms and ms.cars or {}) do
        -- a car that gave way (tiers, last resort) is hidden: counted on its own, not as a phase car
        if car.gaveWay and not T.gaveCars[car] then T.gaveCars[car] = true; T.nGave = T.nGave + 1 end
        if car ~= S.player and not car.gaveWay then
          local x, y, _, dx, dy = micro.pose(ms, car, S.W.alpha)
          if x and (x - c.x) ^ 2 + (y - c.y) ^ 2 < 400 then
            local cb = { x = x, y = y, dx = dx, dy = dy, len = car.len or 4.6, width = car.width or 1.9 }
            if tiers.overlap(pb, cb, PAD) then
              if car.vid then
                if not T.contactCars[car] then T.contactCars[car] = true; T.nContact = T.nContact + 1 end
              else
                any = true
                if not T.phaseCars[car] then
                  T.phaseCars[car] = true; T.nPhaseCars = T.nPhaseCars + 1
                  if #T.worst < 15 then
                    T.worst[#T.worst + 1] = { id = car.id, tier = car.tier, cw = id, playerCw = S.playerCw,
                      kmh = math.floor(spd * 3.6), carKmh = math.floor((car.v or 0) * 3.6), bubble = car.bubble or false,
                      reach = car.reachT and math.floor(car.reachT * 100) / 100 or nil, promoting = car.promoting or false,
                      offRoad = S.player.offRoad or false, shoulder = S.player.shoulder or false,
                      gap = car.gap and math.floor(car.gap * 10) / 10 or nil, retry = car.retryAt and true or nil,
                      noMatch = car.noMatch, lastFail = car.lastBindFail, nReal = S.T and S.T.nReal,
                      lane = car.lane, pLane = S.player.lane, guard = car.guardUntil and true or nil }
                  end
                end
              end
            end
          end
        end
      end
    end
    if any then T.phaseFrames = T.phaseFrames + 1 end
  end
  if not rawget(_G, '__hwtPhaseOrig') then rawset(_G, '__hwtPhaseOrig', fade.update) end
  local orig = rawget(_G, '__hwtPhaseOrig')
  fade.update = function(dt, ...)
    local r = orig(dt, ...)
    local ok2, err = pcall(sample)
    if not ok2 then T.err = tostring(err) end
    return r
  end
  return { installed = true }
elseif MODE == 'launch' then
  local cw = S.cor and S.playerCw and S.cor.cways[S.playerCw]
  local opp = cw and cw.opposite and S.cor.cways[cw.opposite]
  if not opp then for _, id in ipairs(S.cor.order) do if id ~= S.playerCw then opp = S.cor.cways[id] end end end
  if not opp then return { err = 'no other carriageway', cw = S.playerCw } end
  local pv = be:getPlayerVehicle(0)
  local pp = pv:getPosition()
  local s0 = geo.project(opp.line, pp.x, pp.y)
  if not s0 then return { err = 'not near the other carriageway' } end
  local lat = micro.laneLat(opp, LANE, s0)
  local x, y, z, dx, dy = geo.sample(opp.line, s0, lat)
  local g = ground.at(opp, s0) or z
  real.teleVel(pv, vec3(x, y, g), vec3(-dx, -dy, 0), SPEED, 0.7)
  return { launched = true, cw = opp.id, s = math.floor(s0), lat = lat, g = g }
else
  local T = rawget(_G, '__hwtPhase')
  if not T then return { err = 'not installed' } end
  return { frames = T.frames, phaseFrames = T.phaseFrames, phaseCars = T.nPhaseCars, contacts = T.nContact, gaveWay = T.nGave,
    worst = T.worst, err = T.err,
    tiers = S.T and S.T.stats and { bubble = S.T.stats.bubble, bubbleWait = S.T.stats.bubbleWait, guard = S.T.stats.guard,
      misses = S.T.stats.misses, displaced = S.T.stats.demDisplaced, nReal = S.T.nReal } or nil,
    real = real.stats and { blocked = real.stats.blocked, failed = real.stats.failed, binds = real.stats.binds } or nil }
end
