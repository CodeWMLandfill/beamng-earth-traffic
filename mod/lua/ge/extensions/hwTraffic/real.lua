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
local ground = require('hwTraffic/ground')

local M = {}

M.pool = {}          -- array of entries
M.byVid = {}         -- vid -> entry
M.taken = false
M.swaps = {}         -- recent swap records for the debug window (ring of 50)
M.onBound = nil      -- function(car, entry): set by main (tiers.onPromoted, puppet release)
M.onBindFailed = nil -- function(car, err)
M.onSwapFailed = nil -- function(car, entry): a swapped-in car kept slewing off the road; main demotes it
M.stats = { binds = 0, slowBinds = 0, releases = 0, failed = 0, routeCalls = 0, speedCalls = 0, lost = 0, blocked = 0,
  reparked = 0, lateTakeovers = 0, poolRemoved = 0, badNodes = 0 }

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
  -- the game's vehicle pooling switches inactive traffic cars back on and respawns them with traffic AI (v1 test:
  -- "unused AI cars spawn with logic and ruin things"): take the car out of any vehicle pool as well
  local okP = pcall(function()
    local pool
    if gt and gt.getTrafficPool then pool = gt.getTrafficPool() end
    local vpm = rawget(_G, 'core_vehiclePoolingManager')
    if not pool and vpm and vpm.getPoolOfVeh then pool = vpm.getPoolOfVeh(id) end
    if pool and pool.removeVeh then pool:removeVeh(id); M.stats.poolRemoved = M.stats.poolRemoved + 1 end
  end)
  if not okP then diag.log('T', 'real', 'no vehicle pool for %d', id) end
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
  -- out of sight: 2 km to the side of the player and 600 m up (v1 used 400 m straight above the player, where
  -- standby cars could be seen in the sky), spread so standby cars never touch each other
  local pv = world.playerVehicle()
  local p = pv and pv:getPosition() or vec3(0, 0, 0)
  local i = 0
  for k, x in ipairs(M.pool) do if x == e then i = k end end
  return vec3(p.x + 2000 + (i % 5) * 15, p.y + 2000 + math.floor(i / 5) * 15, p.z + 600)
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
    veh:queueLuaCommand('ai.setMode("disabled")')
    local g = graveyard(e)
    M.teleVel(veh, g, veh:getDirectionVector(), 0, 0)
    e.parkPos = nil     -- the watchdog records where the car really is once the teleport has landed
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
  if veh then
    M.teleVel(veh, graveyard(e), veh:getDirectionVector(), 0, 0)
    if not e.aiOff then veh:queueLuaCommand('ai.setMode("disabled")'); e.aiOff = true end
  end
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

-- Is the spot (centre x, y, heading dx, dy) too close to the player or a bound real car? Returns who, or nil.
-- Clearance in the target's frame: realSpacing_m along the road, realSideGap_m across (cars in the next lane at
-- 3.65 m are fine).
function M.blockedAt(x, y, dx, dy, len, width, self)
  local v = config.v
  local function test(veh, l, w)
    local c = world.vehCentre(veh)
    local rx, ry = c.x - x, c.y - y
    if rx * rx + ry * ry > 900 then return false end
    local along = rx * dx + ry * dy
    local across = -rx * dy + ry * dx
    return math.abs(along) < (len + l) / 2 + v.realSpacing_m and math.abs(across) < (width + w) / 2 + v.realSideGap_m
  end
  local pv = world.playerVehicle()
  if pv and test(pv, world.vehLength(pv), 2.0) then return 'player' end
  for _, o in ipairs(M.pool) do
    if o ~= self and o.state == 'bound' then
      local veh = world.getObj(o.vid)
      if veh and test(veh, o.len or 4.6, 2.0) then return 'real ' .. o.vid end
    end
  end
  return nil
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

-- parking brake off, a gear that suits the speed (never gear 1 at motorway speed), wheels spun up (hwTrafficVE)
function M.prime(veh, speed)
  local tg = config.t
  veh:queueLuaCommand(string.format('if hwTrafficVE then hwTrafficVE.prime(%.3f, %s, %s, %s, %s) end', speed,
    tg.swapGearMatch and '"match"' or 'nil', tg.swapFlipSpin and 'true' or 'false', tg.swapSpinUp and 'true' or 'false',
    tg.swapBrakeRelease and 'true' or 'false'))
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
  -- land on the lane centre, heading along the road (a car caught mid lane change landed diagonally between lanes)
  if cw and cw.line then
    local sC = car.s - car.len / 2
    local lat = micro.laneLat(cw, math.max(0, car.lane), sC)
    if car.lane == -1 then lat = car.lat end
    x, y, z, dx, dy = geo.sample(cw.line, sC, lat)
    car.lat, car.latPrev, car.lcT = lat, lat, nil
  end
  -- road height from the profile, refined by a short ray (never a long ray that can land on an overpass)
  local zp = cw and ground.at(cw, car.s - car.len / 2)
  local g = zp and (ground.probe(x, y, zp, 1.5, 1.5) or zp) or world.groundZ(x, y, z + 2) or z
  -- clear space: never teleport into another real car or the player
  local blocker = M.blockedAt(x, y, dx, dy, car.len, car.width or 1.9, e)
  if blocker then
    M.stats.blocked = M.stats.blocked + 1
    e.state, e.since, e.heldAt = 'standby', now(), nil
    hold(e)
    if M.onBindFailed then M.onBindFailed(car, 'blocked by ' .. blocker) end
    return false, 'blocked'
  end
  e.aiOff = nil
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
  M.prime(veh, speed)
  e.state, e.car, e.since, e.routeT, e.lastSpeed = 'bound', car, now(), -1e9, nil
  e.w, e.trafficOn, e.routeKey = nil, nil, nil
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
  -- re-plan only when the path is running out (350 m left of 750 m): every new plan restarts the AI's path logic
  if not force and (t - e.routeT < 3 or (e.wpEnd and car.s < e.wpEnd - 400)) then return end
  local m = mapNodes()
  if not m then e.routeErr = 'no road graph'; return end
  local wps, last = {}, nil
  local firstS, lastS
  local wpPos = {}
  -- waypoints every 150 m on the carriageway centreline. A node is used only if it lies on our carriageway (within
  -- the road width of the line, near the sampled distance): v1 sometimes picked a ramp or the other carriageway,
  -- and the AI then crossed lanes to reach it (seen as weaving).
  local halfW = (micro.lanesSmooth(cw, car.s) * config.v.laneWidth_m) / 2 + 2.5
  for _, d in ipairs({ 150, 300, 450, 600, 750 }) do
    local s = math.min(cw.line.length - 5, car.s + d)
    local x, y, z = geo.sample(cw.line, s, 0)
    local zRoad = ground.at(cw, s) or z
    local ok, n1, n2 = pcall(map.findClosestRoad, vec3(x, y, zRoad + 1))
    if ok and n1 and n2 then
      local n = aheadNode(m, cw.line, n1, n2, s)
      local node = m.nodes[n]
      local good, why = false, 'no node'
      if node and node.pos then
        local ns, nlat = geo.project(cw.line, node.pos.x, node.pos.y, s, 200)
        good = ns and math.abs(nlat) <= halfW and math.abs(ns - s) < 120 and ns > car.s + 30
        why = 'off our road'
        -- a crossing road on an overpass lies right above our line in plan view: v1 took its nodes, and the AI
        -- turned 90 degrees to reach them. Reject nodes at another height and edges not running along our road.
        if good and math.abs(node.pos.z - zRoad) > 4 then good, why = false, 'other level' end
        local a, b = m.nodes[n1], m.nodes[n2]
        if good and a and b and a.pos and b.pos then
          local ex, ey = b.pos.x - a.pos.x, b.pos.y - a.pos.y
          local el = math.sqrt(ex * ex + ey * ey)
          local _, _, _, dx, dy = geo.sample(cw.line, s, 0)
          if el > 1 and math.abs((ex * dx + ey * dy) / el) < 0.85 then good, why = false, 'crossing road' end
        end
      end
      if not good then
        M.stats.badNodes = M.stats.badNodes + 1
        M.badWhy = M.badWhy or {}
        M.badWhy[why] = (M.badWhy[why] or 0) + 1
      elseif n ~= last then
        wps[#wps + 1] = n; last = n; firstS = firstS or s; lastS = s
        local np = m.nodes[n].pos
        wpPos[#wpPos + 1] = { math.floor(np.x), math.floor(np.y), math.floor(np.z), math.floor(s) }
      end
    end
  end
  if #wps == 0 then e.routeErr = 'no road under the corridor ahead'; return end
  local key = table.concat(wps, '|')
  e.routeT = t
  if key == e.routeKey and not force then return end
  e.routeKey, e.wpS, e.wpEnd, e.routeErr = key, firstS, lastS, nil
  e.wpPos = wpPos
  local names = {}
  for i, n in ipairs(wps) do names[i] = string.format('%q', n) end
  local v0 = (car.v0f or 1) * cw.cells.vf[math.max(1, math.min(cw.cells.n, math.floor(car.s / cw.cells.len) + 1))] / 1.1
  local mode = config.t.realDrive or 'path'
  e.driveMode = mode
  if mode == 'traffic' then
    -- the game's own traffic driving: lane keeping and lane changes; no route of ours
    if e.trafficOn then return end
    e.trafficOn = true
    veh:queueLuaCommand(string.format('ai.setMode("traffic"); ai.driveInLane("on"); ai.setAvoidCars("on"); '
      .. 'ai.setAggression(%.2f); ai.setSpeedMode("limit"); ai.setSpeed(%.2f)', config.v.aiAggression, v0))
  else
    e.trafficOn = nil
    veh:queueLuaCommand(string.format(
      'ai.driveUsingPath({wpTargetList = {%s}, driveInLane = "on", avoidCars = "%s", routeSpeed = %.2f, '
        .. 'routeSpeedMode = "limit", aggression = %.2f})',
      table.concat(names, ','), mode == 'pathNoAvoid' and 'off' or 'on', v0, config.v.aiAggression))
  end
  M.stats.routeCalls = M.stats.routeCalls + 1
  diag.event('route', { vid = e.vid, wps = wps, v0 = v0 })
end

-- Lane wander meter (real cars weaving, 0.4): distance from the nearest lane centre, lane changes per minute, and
-- "wander" episodes (off centre by more than wanderLimit_m for wanderTime_s). Shown in the Tiers tab, logged as
-- 'wander' events with the drive mode, speed and the AI's route state, so a log shows when and how cars weave.
function M.wander(e, cw, car, s, lat)
  local v = config.v
  local t = now()
  local w = e.w
  if not w then w = { lc = {}, maxErr = 0, episodes = 0, since = t }; e.w = w end
  local lane = math.max(0, car.lane or 0)
  local err = lat - micro.laneLat(cw, lane, s)
  w.err = err
  w.maxErr = math.max(w.maxErr * 0.995, math.abs(err))       -- decaying max (about 3 s at 60 fps)
  if w.lane and car.lane ~= w.lane then
    w.lc[#w.lc + 1] = t
    diag.event('realLane', { vid = e.vid, from = w.lane, to = car.lane, s = s, mode = e.driveMode, v = car.v })
  end
  w.lane = car.lane
  while w.lc[1] and t - w.lc[1] > 60 do table.remove(w.lc, 1) end
  if math.abs(err) > v.wanderLimit_m then
    w.offSince = w.offSince or t
    if not w.inEpisode and t - w.offSince > v.wanderTime_s then
      w.inEpisode = true
      w.episodes = w.episodes + 1
      M.stats.wander = (M.stats.wander or 0) + 1
      diag.event('wander', { vid = e.vid, err = err, lane = car.lane, s = s, v = car.v, mode = e.driveMode,
        sinceBind = t - e.since, route = e.routeErr or 'ok' })
    end
  else
    w.offSince, w.inEpisode = nil, nil
  end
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
  M.wander(e, cw, car, s, lat)
  -- sharp turn: heading more than turnLimit_deg off the road (Aidan: some cars turn 90 degrees). Log the car, place
  -- and its route nodes, then re-plan the route once a second while it lasts.
  local hd = veh:getDirectionVector()
  local hn = math.sqrt(hd.x * hd.x + hd.y * hd.y)
  if hn > 0.1 and not e.check and car.v > 3 then
    local cosA = (hd.x * dx + hd.y * dy) / hn
    local ang = math.deg(math.acos(math.max(-1, math.min(1, cosA))))
    if ang > config.v.turnLimit_deg then
      local t = now()
      if not e.turnAt or t - e.turnAt > 1.0 then
        e.turnAt = t
        e.turns = (e.turns or 0) + 1
        M.stats.turns = (M.stats.turns or 0) + 1
        local okN, n1, n2 = pcall(map.findClosestRoad, veh:getPosition())
        diag.log('W', 'real', 'car %d turned %.0f deg off the road at s %.0f (lane %s, %.0f km/h, mode %s)', e.vid, ang, s,
          tostring(car.lane), car.v * 3.6, tostring(e.driveMode))
        diag.event('turn', { vid = e.vid, deg = ang, s = s, lat = lat, x = c.x, y = c.y, z = c.z, v = car.v,
          mode = e.driveMode, sinceBind = t - e.since, wps = e.routeKey, wpPos = e.wpPos,
          nearRoad = okN and { tostring(n1), tostring(n2) } or nil, badWhy = M.badWhy })
        e.routeKey = nil
        M.route(e, cw, true)
      end
    end
  end
  -- swap settle check (first 2 s): speed and lateral error vs the intended pose
  local ck = e.check
  if ck then
    ck.frames = ck.frames + 1
    local hdx, hdy = veh:getDirectionVector().x, veh:getDirectionVector().y
    local headErr = math.deg(math.acos(math.max(-1, math.min(1, (hdx * ck.dx + hdy * ck.dy) / math.max(1e-6, math.sqrt(hdx * hdx + hdy * hdy))))))
    ck.maxHeadErr = math.max(ck.maxHeadErr or 0, headErr)
    -- swap yaw guard (0.4.1): a car that slews more than swapYawLimit_deg off the road in its first 2 s (Aidan's
    -- video: cars swung round 90 degrees right after the swap) is put back on its lane centre, heading along the
    -- road at the model speed, and primed again. At most swapYawRetries times; then it goes back to a puppet.
    local roadErr = math.deg(math.acos(math.max(-1, math.min(1, (hdx * dx + hdy * dy) / math.max(1e-6, math.sqrt(hdx * hdx + hdy * hdy))))))
    if roadErr > config.v.swapYawLimit_deg and ck.frames > 1 then
      ck.rescues = (ck.rescues or 0) + 1
      M.stats.swapYaw = (M.stats.swapYaw or 0) + 1
      diag.log('W', 'real', 'car %d slewed %.0f deg off the road %.2f s after the swap (rescue %d)', e.vid, roadErr,
        now() - ck.t0, ck.rescues)
      diag.event('swapYaw', { vid = e.vid, deg = roadErr, t = now() - ck.t0, s = s, lat = lat, v = car.v,
        rescue = ck.rescues })
      if ck.rescues > config.v.swapYawRetries then
        e.check = nil
        if M.onSwapFailed then M.onSwapFailed(car, e) end
        return true
      end
      local laneLat = micro.laneLat(cw, math.max(0, car.lane or 0), s)
      local x, y, _, tdx, tdy = geo.sample(cw.line, s, laneLat)
      local zp = ground.at(cw, s)
      local g = zp and (ground.probe(x, y, zp, 1.5, 1.5) or zp) or c.z
      local okT = pcall(M.teleVel, veh, vec3(x, y, g), vec3(tdx, tdy, 0):normalized(), car.v, e.clear)
      if okT then
        M.prime(veh, car.v)
        ck.dx, ck.dy, ck.t0, ck.settled, ck.frames = tdx, tdy, now(), nil, 0
        e.routeKey = nil
        M.route(e, cw, true)
      end
    end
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

-- Parked cars must stay parked: if anything (the game's traffic or vehicle pooling) switched one back on or moved
-- it, park it again. Traffic cars the game spawned after the takeover are taken over too. Every 1 s.
local function watchdog(t)
  if t - (M.watchT or -1e9) < 1.0 then return end
  M.watchT = t
  for _, e in ipairs(M.pool) do
    if e.state == 'parked' then
      local veh = world.getObj(e.vid)
      if veh then
        local okA, active = pcall(function() return veh:getActive() end)
        local p = veh:getPosition()
        -- v0.4 compared against the graveyard spot it asked for, but an inactive car may not take that teleport,
        -- so three cars were "moved" and re-parked every second (Aidan's beamng.log). Now the reference is where
        -- the car actually sits half a second after parking.
        if not e.parkPos and t - (e.since or t) > 0.5 then e.parkPos = vec3(p.x, p.y, p.z) end
        local moved = e.parkPos and ((p.x - e.parkPos.x) ^ 2 + (p.y - e.parkPos.y) ^ 2) > 50 * 50
        if (okA and active) or moved then
          M.stats.reparked = M.stats.reparked + 1
          diag.log('W', 'real', 'parked car %d was %s by the game; parked it again', e.vid, moved and 'moved' or 'switched on')
          M.park(e)
        end
      end
    end
  end
  local gt = rawget(_G, 'gameplay_traffic')
  if M.taken and gt and gt.getTrafficList then
    local me = be:getPlayerVehicleID(0)
    for _, id in ipairs(gt.getTrafficList() or {}) do
      if id ~= me and not M.byVid[id] then take(id); M.stats.lateTakeovers = M.stats.lateTakeovers + 1 end
    end
  end
end

-- per frame housekeeping: arming timeouts, standby holds, keep `standby` cars ready
function M.update(wantStandby)
  local t = now()
  watchdog(t)
  local standby = 0
  for _, e in ipairs(M.pool) do
    if e.state == 'arming' and t - e.since > 1.5 then e.state, e.since = 'standby', t; hold(e) end
    if e.state == 'binding' and t - e.since > 1.0 and e.pendingCar then M.finishBind(e) end
    if e.state == 'standby' then
      standby = standby + 1
      if t - (e.heldAt or 0) > 0.5 then hold(e) end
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
