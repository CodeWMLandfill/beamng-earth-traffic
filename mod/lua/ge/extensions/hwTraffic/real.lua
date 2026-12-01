-- hwTraffic real: the real (physics) cars. Takes over the game's traffic vehicles, keeps them parked (inactive) or on
-- standby (active, reset, held out of sight), binds them to model cars (the swap: teleport + velocity in one call,
-- primed so they do not spin out) and releases them (park). While bound, the car drives itself with the game AI on
-- a fixed route along our corridor (ai.driveUsingPath, never random traffic mode) and its speed is capped by our
-- model's car-following, so it also respects puppets ahead that the AI cannot see.
-- Engine calls used (from the swap probe; marked UNVERIFIED where the probe pack checks them):
--   veh:setClusterPosRelRot(-1, x,y,z, qx,qy,qz,qw)  veh:applyClusterVelocityScaleAdd(-1, 0, vx,vy,vz)
--   veh:setActive(0|1)  obj:requestReset(RESET_PHYSICS) (vehicle Lua)  gameplay_traffic.removeTraffic / insertTraffic
--   ai.driveUsingPath{wpTargetList=...}, ai.setSpeed, ai.setSpeedMode
local config = require('hwTraffic/config')
local diag = require('hwTraffic/diag')
local world = require('hwTraffic/world')
local micro = require('hwTraffic/micro')
local geo = require('hwTraffic/geo')

local M = {}

M.pool = {}          -- array of entries
M.byVid = {}         -- vid -> entry
M.taken = false
M.swaps = {}         -- recent swap records for the debug window (ring of 50)
M.onBound = nil      -- function(car, entry): set by main (tiers.onPromoted, puppet release)
M.onBindFailed = nil -- function(car, err)
M.stats = { binds = 0, slowBinds = 0, releases = 0, failed = 0, routeCalls = 0, speedCalls = 0, lost = 0 }

local function now() return world.now() end

local function recordSwap(rec)
  rec.t = rec.t or now()
  M.swaps[#M.swaps + 1] = rec
  if #M.swaps > 50 then table.remove(M.swaps, 1) end
  diag.event('swap', rec)
end

-- ------------------------------------------------------------------ takeover
local function ensureVE(veh)
  veh:queueLuaCommand('extensions.load("hwTrafficVE")')
end

local function take(id)
  if M.byVid[id] then return end
  local veh = world.getObj(id)
  if not veh then return end
  local gt = rawget(_G, 'gameplay_traffic')
  local mode = config.t.takeoverMode or 'remove'
  local ok, err = pcall(function()
    if mode == 'remove' then
      gt.removeTraffic(id, true)
    else
      gt.protectNonReservedVehicle(id, 'hwTraffic')
      local d = gt.getTrafficData()[id]
      if d then d.enableRespawn, d.enableAutoPooling, d.ignoreForceTeleport = false, false, true end
    end
  end)
  if not ok then diag.log('W', 'real', 'takeover of %d (%s) failed: %s', id, mode, tostring(err)) end
  local p = veh:getPosition()
  local g = world.groundZ(p.x, p.y, p.z)
  local e = { vid = id, state = 'new', since = now(), clear = (g and math.max(0.2, math.min(1.2, p.z - g))) or 0.5,
    len = world.vehLength(veh) }
  local okM, mdl = pcall(function() return veh:getJBeamFilename() end)
  e.model = okM and mdl or '?'
  M.pool[#M.pool + 1] = e
  M.byVid[id] = e
  ensureVE(veh)
  M.park(e)
end

-- Take every traffic vehicle the game has spawned (the player's own car is never taken).
function M.takeover()
  local gt = rawget(_G, 'gameplay_traffic')
  if not gt or not gt.getTrafficList then
    diag.log('W', 'real', 'gameplay_traffic is not loaded: start traffic in the game first (it spawns the cars we use)')
    return 0
  end
  local me = be:getPlayerVehicleID(0)
  local list = {}
  for _, id in ipairs(gt.getTrafficList() or {}) do list[#list + 1] = id end
  local n = 0
  for _, id in ipairs(list) do
    if id ~= me and not M.byVid[id] then take(id); n = n + 1 end
  end
  M.taken = #M.pool > 0
  diag.log('I', 'real', 'took over %d traffic vehicles (pool %d, mode %s)', n, #M.pool, config.t.takeoverMode or 'remove')
  diag.event('takeover', { n = n, pool = #M.pool })
  return n
end

-- Give every vehicle back to the game's traffic.
function M.release()
  local gt = rawget(_G, 'gameplay_traffic')
  for _, e in ipairs(M.pool) do
    local veh = world.getObj(e.vid)
    if veh then
      pcall(function() veh:setActive(1) end)
      pcall(function()
        if (config.t.takeoverMode or 'remove') == 'remove' then gt.insertTraffic(e.vid)
        else gt.unprotectNonReservedVehicle(e.vid) end
      end)
      veh:queueLuaCommand('ai.setMode("traffic")')
    end
    if e.car then e.car.vid = nil end
  end
  M.pool, M.byVid, M.taken = {}, {}, false
  diag.log('I', 'real', 'released all vehicles to the game traffic')
end

-- ------------------------------------------------------------------ moving vehicles
local function graveyard(e)
  -- out of sight: high above the player, spread so standby cars never touch each other
  local pv = world.playerVehicle()
  local p = pv and pv:getPosition() or vec3(0, 0, 0)
  local i = 0
  for k, x in ipairs(M.pool) do if x == e then i = k end end
  return vec3(p.x + (i % 5) * 12, p.y + math.floor(i / 5) * 12, p.z + 400)
end

-- teleport keeping the physics state + set the velocity (the swap fast path)
function M.teleVel(veh, pos, dir, speed, clear)
  local up = vec3(0, 0, 1)
  local curRot = quatFromDir(veh:getDirectionVector(), veh:getDirectionVectorUp())
  local tgtRot = quatFromDir(dir, up)
  local d
  if config.t.quatOrder == 2 then d = tgtRot * curRot:inversed() else d = curRot:inversed() * tgtRot end
  veh:setClusterPosRelRot(-1, pos.x, pos.y, pos.z + (clear or 0.5), d.x, d.y, d.z, d.w)
  local v = dir * speed
  veh:applyClusterVelocityScaleAdd(-1, 0, v.x, v.y, v.z)
end

function M.park(e)
  local veh = world.getObj(e.vid)
  if not veh then e.state = 'lost'; return end
  pcall(function()
    veh:queueLuaCommand('ai.setMode("stop")')
    M.teleVel(veh, graveyard(e), veh:getDirectionVector(), 0, 0)
    veh:setActive(0)
  end)
  e.state, e.since, e.car = 'parked', now(), nil
end

-- activate + physics reset; the car becomes 'standby' when the reset arrives (or after a timeout)
function M.arm(e)
  local veh = world.getObj(e.vid)
  if not veh then e.state = 'lost'; return end
  e.state, e.since = 'arming', now()
  veh:setActive(1)
  veh:queueLuaCommand('obj:requestReset(RESET_PHYSICS)')
  ensureVE(veh)
end

local function hold(e)
  local veh = world.getObj(e.vid)
  if veh then M.teleVel(veh, graveyard(e), veh:getDirectionVector(), 0, 0) end
  e.heldAt = now()
end

function M.onVehicleResetted(vid)
  local e = M.byVid[vid]
  if not e then return end
  if e.state == 'arming' then
    e.state, e.since = 'standby', now()
    hold(e)
  elseif e.state == 'binding' and e.pendingCar then
    M.finishBind(e)
  end
end

-- counts for the tier logic
function M.free()
  local standby, parked = 0, 0
  for _, e in ipairs(M.pool) do
    if e.state == 'standby' then standby = standby + 1 elseif e.state == 'parked' then parked = parked + 1 end
  end
  return standby, parked
end

-- ------------------------------------------------------------------ binding (puppet -> real)
-- poseOf(car) -> x, y, z, dx, dy at the car's render pose (centre); cw for routing
function M.bind(car, cw, poseOf)
  local pick
  for _, e in ipairs(M.pool) do if e.state == 'standby' then pick = e; break end end
  local slow = false
  if not pick then
    for _, e in ipairs(M.pool) do if e.state == 'parked' then pick = e; break end end
    slow = true
  end
  if not pick then return false, 'no free vehicle' end
  pick.pendingCar, pick.cw, pick.poseOf, pick.t0 = car, cw, poseOf, now()
  if slow then
    -- activate + reset now, teleport when the reset lands (1-3 frames, car stays a puppet meanwhile)
    pick.state, pick.since = 'binding', now()
    local veh = world.getObj(pick.vid)
    if not veh then pick.state = 'lost'; return false, 'vehicle gone' end
    veh:setActive(1)
    veh:queueLuaCommand('obj:requestReset(RESET_PHYSICS)')
    M.stats.slowBinds = M.stats.slowBinds + 1
    return true, 'pending'
  end
  return M.finishBind(pick)
end

function M.finishBind(e)
  local car, cw = e.pendingCar, e.cw
  e.pendingCar = nil
  local veh = world.getObj(e.vid)
  if not veh or not car or car.removed then
    M.park(e)
    if car and M.onBindFailed then M.onBindFailed(car, 'car or vehicle gone') end
    return false, 'car or vehicle gone'
  end
  local t = hptimer and hptimer()
  local x, y, z, dx, dy = e.poseOf(car)
  local g = world.groundZ(x, y, z + 2) or z
  local dir = vec3(dx, dy, 0):normalized()
  local speed = car.v
  local ok, err = pcall(M.teleVel, veh, vec3(x, y, g), dir, speed, e.clear)
  if not ok then
    M.stats.failed = M.stats.failed + 1
    diag.log('E', 'real', 'teleport failed: %s', tostring(err))
    M.park(e)
    if M.onBindFailed then M.onBindFailed(car, err) end
    return false, err
  end
  -- prime in the same frame: parking brake off, gear, wheels spun up to rolling speed (hwTrafficVE)
  local tg = config.t
  veh:queueLuaCommand(string.format('if hwTrafficVE then hwTrafficVE.prime(%.3f, %s, %s, %s, %s) end', speed,
    tg.swapGearMatch and '1' or 'nil', tg.swapFlipSpin and 'true' or 'false', tg.swapSpinUp and 'true' or 'false',
    tg.swapBrakeRelease and 'true' or 'false'))
  e.state, e.car, e.since, e.routeT, e.lastSpeed = 'bound', car, now(), -1e9, nil
  e.bindMs = t and t:stop() or nil
  car.vid = e.vid
  M.stats.binds = M.stats.binds + 1
  e.check = { t0 = now(), v = speed, x = x, y = y, dx = dx, dy = dy, frames = 0 }
  M.route(e, cw, true)
  recordSwap({ dir = 'in', vid = e.vid, car = car.id, v = speed, s = car.s, lane = car.lane, ms = e.bindMs, x = x, y = y, z = g,
    wait = now() - (e.t0 or now()), slow = e.t0 and now() - e.t0 > 0.02 or false })
  if M.onBound then M.onBound(car, e) end
  return true
end

-- demote: the model car takes over from the vehicle's current state (already pinned), the vehicle parks
function M.unbind(car)
  local e = car.vid and M.byVid[car.vid]
  if not e then return end
  local veh = world.getObj(e.vid)
  local p = veh and veh:getPosition()
  recordSwap({ dir = 'out', vid = e.vid, car = car.id, v = car.v, s = car.s, lane = car.lane, resident = now() - e.since,
    x = p and p.x, y = p and p.y, z = p and p.z })
  M.park(e)
  M.stats.releases = M.stats.releases + 1
  car.vid = nil
end

-- ------------------------------------------------------------------ routes and speed
local function mapNodes()
  local ok, m = pcall(function() return map.getMap() end)
  return ok and m and m.nodes and m or nil
end

-- the node of edge (n1, n2) that is farther along our line
local function aheadNode(m, line, n1, n2, sHint)
  local a, b = m.nodes[n1], m.nodes[n2]
  if not a or not b then return n1 or n2 end
  local sa = geo.project(line, a.pos.x, a.pos.y, sHint, 400)
  local sb = geo.project(line, b.pos.x, b.pos.y, sHint, 400)
  if (sa or 0) >= (sb or 0) then return n1 end
  return n2
end

function M.route(e, cw, force)
  if config.t.freezeRoutes and not force then return end
  local car = e.car
  local veh = world.getObj(e.vid)
  if not veh or not car then return end
  local t = now()
  if not force and t - e.routeT < 3 and (not e.wpS or car.s < e.wpS - 120) then return end
  local m = mapNodes()
  if not m then e.routeErr = 'no road graph'; return end
  local wps, last = {}, nil
  local firstS
  for _, d in ipairs({ 220, 600 }) do
    local s = math.min(cw.line.length - 5, car.s + d)
    local x, y, z = geo.sample(cw.line, s, micro.laneLat(cw, math.max(0, car.lane), s))
    local ok, n1, n2 = pcall(map.findClosestRoad, vec3(x, y, z))
    if ok and n1 and n2 then
      local n = aheadNode(m, cw.line, n1, n2, s)
      if n ~= last then wps[#wps + 1] = n; last = n; firstS = firstS or s end
    end
  end
  if #wps == 0 then e.routeErr = 'no road under the corridor ahead'; return end
  local key = table.concat(wps, '|')
  e.routeT = t
  if key == e.routeKey and not force then return end
  e.routeKey, e.wpS, e.routeErr = key, firstS, nil
  local names = {}
  for i, n in ipairs(wps) do names[i] = string.format('%q', n) end
  local v0 = (car.v0f or 1) * cw.cells.vf[math.max(1, math.min(cw.cells.n, math.floor(car.s / cw.cells.len) + 1))] / 1.1
  veh:queueLuaCommand(string.format(
    'ai.driveUsingPath({wpTargetList = {%s}, driveInLane = "on", avoidCars = "on", routeSpeed = %.2f, routeSpeedMode = "limit", aggression = 0.3})',
    table.concat(names, ','), v0))
  M.stats.routeCalls = M.stats.routeCalls + 1
  diag.event('route', { vid = e.vid, wps = wps, v0 = v0 })
end

-- per frame for bound cars: pin the model car to the vehicle, steer speed, refresh the route
-- ms = micro state of the car's carriageway
function M.updateBound(e, ms, by, steerNow)
  local car = e.car
  local veh = world.getObj(e.vid)
  if not veh then e.state = 'lost'; M.stats.lost = M.stats.lost + 1; return false end
  local cw = ms.cw
  local c = world.vehCentre(veh)
  local vel = veh:getVelocity()
  local s, lat = geo.project(cw.line, c.x, c.y, car.s - car.len / 2, 120)
  if not s then return true end
  local _, _, _, dx, dy = geo.sample(cw.line, s, 0)
  local vAlong = vel.x * dx + vel.y * dy
  micro.pin(ms, car, s + car.len / 2, lat, vAlong, 0)
  -- swap settle check (first 2 s): speed and lateral error vs the intended pose
  local ck = e.check
  if ck then
    ck.frames = ck.frames + 1
    local hdx, hdy = veh:getDirectionVector().x, veh:getDirectionVector().y
    local headErr = math.deg(math.acos(math.max(-1, math.min(1, (hdx * ck.dx + hdy * ck.dy) / math.max(1e-6, math.sqrt(hdx * hdx + hdy * hdy))))))
    ck.maxHeadErr = math.max(ck.maxHeadErr or 0, headErr)
    if not ck.settled and math.abs(vAlong - ck.v) < 0.7 then ck.settled = now() - ck.t0 end
    if now() - ck.t0 > 2 then
      local rec = M.swaps[#M.swaps]
      if rec and rec.vid == e.vid and rec.dir == 'in' then
        rec.settle_s, rec.maxHeadErrDeg, rec.spun = ck.settled, ck.maxHeadErr, (ck.maxHeadErr or 0) > 30
      end
      e.check = nil
    end
  end
  if steerNow then
    -- speed cap from our car-following (the AI does not see puppets): IDM 1 s ahead
    local a = micro.accIn(ms, car, car.lane, car.s, car.v, by)
    local v0 = (car.v0f or 1) * cw.cells.vf[math.max(1, math.min(cw.cells.n, math.floor(car.s / cw.cells.len) + 1))] / 1.1
    local target = math.max(0, math.min(v0, car.v + a * 1.0))
    if not e.lastSpeed or math.abs(target - e.lastSpeed) > 0.5 then
      veh:queueLuaCommand(string.format('ai.setSpeedMode("limit"); ai.setSpeed(%.2f)', target))
      e.lastSpeed = target
      M.stats.speedCalls = M.stats.speedCalls + 1
    end
    M.route(e, cw, false)
  end
  return true
end

-- per frame housekeeping: arming timeouts, standby holds, keep `standby` cars ready
function M.update(wantStandby)
  local t = now()
  local standby = 0
  for _, e in ipairs(M.pool) do
    if e.state == 'arming' and t - e.since > 1.5 then e.state, e.since = 'standby', t; hold(e) end
    if e.state == 'binding' and t - e.since > 1.0 and e.pendingCar then M.finishBind(e) end
    if e.state == 'standby' then
      standby = standby + 1
      if t - (e.heldAt or 0) > 1.0 then hold(e) end
    end
  end
  if standby < wantStandby then
    for _, e in ipairs(M.pool) do
      if e.state == 'parked' then M.arm(e); break end
    end
  elseif standby > wantStandby then
    for _, e in ipairs(M.pool) do
      if e.state == 'standby' then M.park(e); break end
    end
  end
end

-- the vehicle-side extension reports here (see hwTrafficVE.lua)
function M.onPrimeReport(vid, msg)
  for i = #M.swaps, 1, -1 do
    local r = M.swaps[i]
    if r.vid == vid and r.dir == 'in' then r.prime = msg; break end
  end
end

function M.vehicleDestroyed(vid)
  local e = M.byVid[vid]
  if not e then return end
  e.state = 'lost'
  if e.car then e.car.vid = nil end
  M.byVid[vid] = nil
  for i, x in ipairs(M.pool) do if x == e then table.remove(M.pool, i); break end end
end

return M
