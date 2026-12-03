-- hwTraffic worldtraffic: the game's own traffic (gameplay_traffic) on every road that is not one of our highways
-- (Aidan 2026-12-03: "add standard beam traffic outside of the highways when enabled ... more seamless").
--
-- Who owns what:
--   * our highways (the loaded corridor's carriageways) belong to the mod: model cars, puppets, our soft bodies.
--   * every other road belongs to the game's traffic, which spawns, drives and respawns its own cars.
--   * a vehicle is either ours (real.byVid / real.byTrailer) or the game's, never both: if the game's traffic ever
--     lists one of ours, it is taken out of its list again; the game's cars are never taken over while this is on.
--
-- The physics budget (Aidan: physics cars always capped at 10): our bound soft bodies + the game's ACTIVE traffic
-- cars <= config.v.physicsCap. On or beside a highway the mod comes first: the game's traffic gets what our wanted
-- soft bodies leave, and at most worldNearHighway; away from highways it gets worldMax. The game's vehicle pooling
-- switches its extra cars off (setActiveAmount), so its cars far away are parked, not deleted. Our soft-body slots
-- are what the game's active cars leave (M.ourCap), so the two never add up past the cap.
--
-- Keeping the game's cars off our highways: a game car that drives onto one of our carriageways (an on-ramp, a
-- respawn onto a motorway) is sent elsewhere by the game's own respawn (forceTeleport) at a hidden moment. Until
-- then (in view and close) it is pinned into our model like the player, so model cars and puppets follow it and
-- never drive through it.
--
-- Engine calls (UNVERIFIED, all pcall'd, the names from lua/ge/extensions/gameplay/traffic.lua):
--   gameplay_traffic.getState() -> 'off'|'loading'|'spawning'|'on'   getTrafficList()   getTrafficData()
--   setupTraffic(amount, policeRatio, options)   setActiveAmount(n)   forceTeleport(id)   removeTraffic(id, stopAi)
--   deactivate(stopAi)   deleteVehicles()   veh:getActive()
local config = require('hwTraffic/config')
local diag = require('hwTraffic/diag')
local world = require('hwTraffic/world')
local geo = require('hwTraffic/geo')
local micro = require('hwTraffic/micro')
local cars = require('hwTraffic/cars')

local M = {}

M.state = 'idle'        -- 'idle' | 'starting' | 'on' | 'failed'
M.ours = false          -- true when this module started the game's traffic (stop() then removes it again)
M.target = nil          -- the active amount last asked of the game
M.active = 0            -- the game's active traffic cars (not ours, not the player), measured
M.total = 0
M.guests = {}           -- vid -> { car = pinned model car, cwId, ms }
M.watch = {}            -- vid -> { since = first seen on a highway, tried = last respawn try }
M.parked = {}           -- vid -> true: switched off by us (only when the game has no setActiveAmount)
M.stats = { started = 0, respawned = 0, pinned = 0, unlisted = 0, setAmount = 0, apiMissing = 0 }
M.lastErr = nil

local function gt() return rawget(_G, 'gameplay_traffic') end
local function now() return world.now() end

local function call(name, ...)
  local g = gt()
  local f = g and g[name]
  if type(f) ~= 'function' then M.stats.apiMissing = M.stats.apiMissing + 1; return false, 'missing' end
  local ok, r = pcall(f, ...)
  if not ok then M.lastErr = name .. ': ' .. tostring(r); diag.log('W', 'world', '%s', M.lastErr) end
  return ok, r
end

-- ------------------------------------------------------------------ the budget (pure, tested)
-- How many of the game's traffic cars may be active. ourNeed = our soft bodies bound or wanted now.
function M.worldTarget(v, onHighway, ourNeed)
  local cap = v.physicsCap or 10
  local most = onHighway and math.min(v.worldMax, v.worldNearHighway) or v.worldMax
  return math.max(0, math.min(most, cap - (ourNeed or 0)))
end

-- How many soft bodies the mod may have bound: what the game's active cars leave of the cap, at most realSlots.
function M.ourCap(v, worldActive)
  return math.max(0, math.min(v.realSlots, (v.physicsCap or 10) - (worldActive or 0)))
end

-- ------------------------------------------------------------------ is a car on our highway (pure, tested)
-- cor: the loaded corridor. Returns cwId, s, lat when (x, y) is inside a carriageway's lanes (+ margin) and the
-- heading (hx, hy, unit) runs along it; nil otherwise (side roads, frontage roads, bridges across).
function M.onHighway(cor, x, y, hx, hy, hint)
  if not cor then return nil end
  local v = config.v
  local best, bs, blat
  for _, id in ipairs(cor.order) do
    local cw = cor.cways[id]
    local s, lat = geo.project(cw.line, x, y, hint and hint[id], 300)
    if s and s > 1 and s < cw.line.length - 1 then           -- past either end: not on the loaded stretch
      local n = cw.cells.lanes[math.max(1, math.min(cw.cells.n, math.floor(s / cw.cells.len) + 1))]
      local half = n * v.laneWidth_m / 2 + v.worldLaneMargin_m
      if math.abs(lat) < half then
        local _, _, _, dx, dy = geo.sample(cw.line, s, 0)
        if math.abs(dx * hx + dy * hy) > v.worldAlongCos and (not blat or math.abs(lat) < math.abs(blat)) then
          best, bs, blat = id, s, lat
        end
      end
    end
  end
  return best, bs, blat
end

local function inView(cam, x, y, z)
  local dx, dy, dz = x - cam.x, y - cam.y, z - cam.z
  local d = math.sqrt(dx * dx + dy * dy + dz * dz)
  if d < 1e-3 then return true, d end
  return (dx * cam.fx + dy * cam.fy + dz * cam.fz) / d > (cam.cosHalfFov or 0.5), d
end

local function vehActive(veh, id)
  local ok, a = pcall(function() return veh:getActive() end)
  if ok and a ~= nil then return a and true or false end
  ok, a = pcall(function() return be:getObjectActive(id) end)
  if ok and a ~= nil then return a and true or false end
  return true
end

-- ------------------------------------------------------------------ guests: game cars pinned into our model
local function unpin(vid)
  local g = M.guests[vid]
  if not g then return end
  if g.ms then micro.removeCar(g.ms, g.car) end
  M.guests[vid] = nil
end

local function pin(W, vid, veh, cwId, s, lat, vAlong)
  local ms = W.mic[cwId]
  if not ms then return end
  local g = M.guests[vid]
  if g and g.ms ~= ms then unpin(vid); g = nil end
  if not g then
    -- tier 'player': never drawn, never promoted, followed and yielded to like the player
    local car = cars.newPinned('player', world.vehLength(veh))
    car.guest = vid
    car.s, car.sPrev, car.lat, car.latPrev = s + car.len / 2, s + car.len / 2, lat, lat
    g = { car = car, cwId = cwId, ms = ms }
    M.guests[vid] = g
    micro.addPinned(ms, car)
    M.stats.pinned = M.stats.pinned + 1
  end
  micro.pin(ms, g.car, s + g.car.len / 2, lat, vAlong, 0)
end

-- a new model (corridor loaded, moved, reloaded): guests carried into it by stream.lua are dropped from every
-- carriageway, they are pinned again from scratch
local function scrub(W)
  for vid in pairs(M.guests) do M.guests[vid] = nil end
  if not W then return end
  for _, id in ipairs(W.cor.order) do
    local ms = W.mic[id]
    local keep = {}
    for _, c in ipairs(ms.cars) do if not c.guest then keep[#keep + 1] = c end end
    ms.cars = keep
  end
end

-- ------------------------------------------------------------------ start / stop
function M.start()
  local g = gt()
  if not g then M.state, M.failT, M.lastErr = 'failed', now(), 'gameplay_traffic is not loaded'; return false end
  local okS, st = pcall(function() return g.getState and g.getState() end)
  st = okS and st or nil
  if st == 'on' or st == 'spawning' or st == 'loading' then
    -- the player started the game's traffic himself: use it as it is (stop() leaves it running)
    M.state, M.ours = 'on', false
    diag.log('I', 'world', 'game traffic already running (%s): sharing roads with it', tostring(st))
    return true
  end
  local v = config.v
  local ok = call('setupTraffic', v.worldMax, 0, { simpleVehs = true })
  if not ok then M.state, M.failT = 'failed', now(); return false end
  M.state, M.ours, M.target = 'starting', true, nil
  M.stats.started = M.stats.started + 1
  diag.log('I', 'world', 'started the game traffic off the highways (%d cars)', v.worldMax)
  diag.event('worldTraffic', { on = true, n = v.worldMax })
  return true
end

-- Off (switch off, mod off, level unloaded): unpin every guest; the game's traffic we started is removed.
function M.stop(W)
  for vid in pairs(M.guests) do unpin(vid) end
  if W then scrub(W) end
  M.watch = {}
  for id in pairs(M.parked) do local veh = world.getObj(id); if veh then pcall(function() veh:setActive(1) end) end end
  M.parked = {}
  if M.ours then
    call('deactivate', true)
    call('deleteVehicles')
    diag.log('I', 'world', 'removed the game traffic we started')
    diag.event('worldTraffic', { on = false })
  elseif M.state == 'on' and M.target then
    call('setActiveAmount', config.v.worldMax)    -- the player's own traffic: give back what we held off
  end
  M.state, M.ours, M.target, M.active, M.total, M.W = 'idle', false, nil, 0, 0, nil
end

-- ------------------------------------------------------------------ per update (5 Hz from main)
-- ctx = { W (model or nil), cor, onHighway, ourNeed, ownVid = function(vid) -> true if ours, playerVid, cam }
function M.update(ctx)
  local g = gt()
  if not g then return end
  if M.state == 'idle' then
    if not ctx.canStart then return end
    if not M.start() then return end
  end
  if M.state == 'failed' then
    -- the game's traffic may load later (or a level change fixed it): try again every 10 s
    if now() - (M.failT or 0) > 10 then M.state = 'idle' end
    return
  end
  if M.state == 'starting' then
    local okS, st = pcall(function() return g.getState and g.getState() end)
    if okS and st ~= 'on' then return end
    M.state = 'on'
  end
  if ctx.W ~= M.W then scrub(ctx.W); M.W = ctx.W end
  local v = config.v
  local t = now()
  local okL, list = pcall(function() return g.getTrafficList() end)
  if not okL or type(list) ~= 'table' then return end
  local ids = {}
  for _, id in ipairs(list) do ids[#ids + 1] = id end
  local active, total = 0, 0
  local seen = {}
  local cam = ctx.cam
  local actives = {}       -- { id, veh, d, hidden } of the game's active cars (the setActiveAmount fallback)
  for _, id in ipairs(ids) do
    if ctx.ownVid and ctx.ownVid(id) then
      -- one of ours ended up in the game's list (its spawner, its pooling): out again, AI left as it is
      call('removeTraffic', id, false)
      M.stats.unlisted = M.stats.unlisted + 1
    elseif id ~= ctx.playerVid then
      local veh = world.getObj(id)
      if veh then
        total = total + 1
        local on = vehActive(veh, id)
        if on then
          active = active + 1
          if cam then
            local p = veh:getPosition()
            local vis, d = inView(cam, p.x, p.y, p.z)
            actives[#actives + 1] = { id = id, veh = veh, d = d, hidden = (not vis) or d > v.worldRespawnDist_m }
          end
        end
        local cwId, s, lat
        if on and ctx.cor then
          local c = world.vehCentre(veh)
          local _, vel, dir = world.vehPose(veh)
          cwId, s, lat = M.onHighway(ctx.cor, c.x, c.y, dir.x, dir.y)
          if cwId then
            seen[id] = true
            local w = M.watch[id]
            if not w then w = { since = t }; M.watch[id] = w end
            local x, y, z = c.x, c.y, c.z
            local vis, d = true, 0
            if cam then vis, d = inView(cam, x, y, z) end
            local hidden = (not vis and d > v.hiddenDist_m) or d > v.worldRespawnDist_m
            if t - w.since >= v.worldOnHighway_s and hidden and t - (w.tried or -math.huge) > v.worldRespawnCool_s then
              w.tried = t
              local ok = call('forceTeleport', id)
              if ok then
                M.stats.respawned = M.stats.respawned + 1
                diag.event('worldRespawn', { vid = id, cw = cwId, s = s, d = d })
              end
              unpin(id)
            elseif ctx.W and d < v.worldPinRange_m then
              local _, _, _, dx, dy = geo.sample(ctx.cor.cways[cwId].line, s, 0)
              pin(ctx.W, id, veh, cwId, s, lat, vel.x * dx + vel.y * dy)
            else
              unpin(id)
            end
          end
        end
      end
    end
  end
  for id in pairs(M.watch) do if not seen[id] then M.watch[id] = nil; unpin(id) end end
  for id in pairs(M.guests) do if not seen[id] then unpin(id) end end
  M.active, M.total = active, total
  -- the budget: ask the game for its share only when it changes
  local want = M.worldTarget(v, ctx.onHighway, ctx.ourNeed)
  if type(g.setActiveAmount) ~= 'function' then
    M.target = want
    M.fallbackPool(actives, want, ids)
  elseif want ~= M.target then
    local ok = call('setActiveAmount', want)
    if ok then
      M.target = want
      M.stats.setAmount = M.stats.setAmount + 1
      diag.event('worldBudget', { target = want, onHighway = ctx.onHighway and true or false, ours = ctx.ourNeed })
    end
  end
end

-- No setActiveAmount in this game version: switch the farthest hidden extra cars off ourselves (one per update) and
-- back on when the share grows again. A car switched off here and later gone from the list is forgotten.
function M.fallbackPool(actives, want, ids)
  local listed = {}
  for _, id in ipairs(ids) do listed[id] = true end
  for id in pairs(M.parked) do if not listed[id] then M.parked[id] = nil end end
  local n = #actives
  if n > want then
    table.sort(actives, function(a, b) return a.d > b.d end)
    for _, a in ipairs(actives) do
      if a.hidden then
        if pcall(function() a.veh:setActive(0) end) then M.parked[a.id] = true; M.active = M.active - 1 end
        return
      end
    end
  elseif n < want then
    for id in pairs(M.parked) do
      local veh = world.getObj(id)
      M.parked[id] = nil
      if veh and pcall(function() veh:setActive(1) end) then M.active = M.active + 1; return end
    end
  end
end

function M.summary()
  local n = 0
  for _ in pairs(M.guests) do n = n + 1 end
  return { state = M.state, ours = M.ours, active = M.active, total = M.total, target = M.target, guests = n,
    respawned = M.stats.respawned, err = M.lastErr }
end

return M
