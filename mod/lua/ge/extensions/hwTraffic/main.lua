-- hwTraffic_main: the one GE extension of the mod. Loads a corridor, runs the traffic model every frame, keeps the
-- tiers (real cars, puppets, impostors) in sync with it, and draws the debug window and overlays.
-- Everything else is a plain module (require('hwTraffic/x')). Per-frame work is wrapped in diag.run, so an error in
-- one part is logged and counted in the debug window instead of stopping the game.
local config = require('hwTraffic/config')
local diag = require('hwTraffic/diag')
local world = require('hwTraffic/world')
local corridorLoad = require('hwTraffic/corridorLoad')
local earthcompat = require('hwTraffic/earthcompat')
local model = require('hwTraffic/model')
local micro = require('hwTraffic/micro')
local cars = require('hwTraffic/cars')
local tiers = require('hwTraffic/tiers')
local real = require('hwTraffic/real')
local puppets = require('hwTraffic/puppets')
local guard = require('hwTraffic/contactguard')
local nearmodels = require('hwTraffic/nearmodels')
local nearbuild = require('hwTraffic/nearbuild')
local fade = require('hwTraffic/fade')
local impostors = require('hwTraffic/impostors')
local recorder = require('hwTraffic/recorder')
local scenarios = require('hwTraffic/scenarios')
local geo = require('hwTraffic/geo')
local ground = require('hwTraffic/ground')
local capture = require('hwTraffic/capture')
local motion = require('hwTraffic/motion')
local fleet = require('hwTraffic/fleet')
local pausetab = require('hwTraffic/pausetab')
local stream = require('hwTraffic/stream')
local navgap = require('hwTraffic/navgap')
local worldtraffic = require('hwTraffic/worldtraffic')
local lanefix = require('hwTraffic/lanefix')
local helper = require('hwTraffic/helper')
local stats = require('hwTraffic/stats')
local report = require('hwTraffic/report')
local welcome = require('hwTraffic/welcome')
local helperinstall = require('hwTraffic/helperinstall')
local scrub = require('hwTraffic/scrub')

local M = {}
M.dependencies = { 'ui_imgui' }

-- shared state (the debug window, overlays and probes read it)
local S = {
  cor = nil, W = nil, T = tiers.new(), player = nil, playerCw = nil, playerLat = 0, onCorridor = false,
  status = 'no corridor loaded', frame = 0, lastFrameT = nil, frameMs = 0, alive = true,
  puppetSet = {}, nearSet = {}, lod1Set = {}, farSet = {}, puppetT = 0, steerAcc = 0, night = false, autoTried = 0, calibT = 0, msgs = {},
  motion = motion.new(), playerMotion = { lat = 0, vs = 0, vl = 0, omega = 0, omegaT = 0, headSign = 1 },
}
M.S = S

local function msg(text)
  S.status = text
  diag.log('I', 'main', '%s', text)
  local api = world.earth()
  if api and api.notify then pcall(api.notify, 'hwTraffic: ' .. text, 4) end
end

-- ------------------------------------------------------------------ corridor
local function onRemove(car, why)
  car.removed = true
  if car.vid then fade.vehicleDone(car.vid); real.unbind(car) end
  puppets.release(car)
  nearmodels.release(car)
  S.nearSet[car], S.farSet[car] = nil, nil
  if S.T.real[car] then tiers.onDemoted(S.T, car, world.now()) end
end

local function newModel(cor)
  return model.new(cor, { hour = world.todHour(), dayType = world.dayType(), seed = config.seed or (os.time() % 100000) })
end

-- W, wm: a model already built and warmed (the soft load below)
local function startModel(cor, W, wm)
  S.cor = cor
  ground.reset()
  navgap.reset(); lanefix.reset()
  S.groundSeed = {}
  local hour = world.todHour()
  S.W = W or newModel(cor)
  wm = wm or model.warmStart(S.W)
  S.T = tiers.new()
  S.player = cars.newPinned('player', 4.6)
  S.streamJob = nil
  S.playerCw = nil
  -- a load while the player drives on in the same area (S.easeNext: off the corridor, a failed move) eases in at
  -- once; any other load (the first, a teleport) fills the windows at once and eases in from 3 s after the model
  -- first runs (update)
  S.easeAfter = S.easeNext and world.now() or nil
  S.easeNext = nil
  recorder.clear()
  local km = 0
  for _, id in ipairs(cor.order) do km = km + cor.cways[id].line.length / 1000 end
  msg(string.format('corridor "%s": %d carriageways, %.1f km, model clock %02d:%02d, warmed %.1f h in %.0f ms',
    cor.name or '?', #cor.order, km, math.floor(hour), math.floor((hour % 1) * 60), wm.hours, wm.ms))
  diag.event('corridor', { name = cor.name, source = cor.source, km = km, carriageways = #cor.order,
    warm_h = wm.hours, warm_ms = wm.ms })
end

function M.loadPack(path)
  local cor, err = corridorLoad.loadPack(path)
  if not cor then msg('cannot load ' .. tostring(path) .. ': ' .. tostring(err)); return false end
  startModel(cor)
  return true
end

-- The motorway under the player from the all-US data (usdata.lua). quiet: no message when there is none (the
-- automatic tries). A corridor already loaded from the same stretch is kept (no restart for nothing).
function M.loadUS(quiet)
  local cor, err = corridorLoad.loadUS()
  S.usWhy = cor and nil or err
  if not cor then
    if not quiet then msg('US data: ' .. tostring(err)) end
    return false
  end
  local cur = S.cor and S.cor.us
  if cur and cur.chain == cor.us.chain and math.abs(cur.s1 - cor.us.s1) < 1000 and math.abs(cur.s0 - cor.us.s0) < 1000 then
    return false
  end
  if S.W then M.unloadCorridor() end
  startModel(cor)
  return true
end

-- Soft load (owner 2026-12-03: "I went up an on ramp and it slowed the game way down for a few seconds while it
-- loaded in the traffic data"). The automatic loads (first load, another motorway, a long jump) read the data files
-- one a frame and warm the new model in slices of usLoadBudget_ms a frame, in a coroutine; the old road keeps
-- running until the new one is ready, then they swap in one frame. M.loadUS stays the at-once load (menus, tests).
local function sameStretch(a, b)
  return a and b and a.chain == b.chain and math.abs(a.s1 - b.s1) < 1000 and math.abs(a.s0 - b.s0) < 1000
end

function M.loadUSSoft()
  if S.usJob then return true end
  local job = { t0 = world.now(), ms = 0, frames = 0 }
  job.co = coroutine.create(function()
    local cor, err = corridorLoad.loadUS()
    if not cor then job.err = err; return end
    if sameStretch(S.cor and S.cor.us, cor.us) then return end
    coroutine.yield()
    local W = newModel(cor)
    coroutine.yield()
    W.warmYield = job.yieldIfLate
    local wm = model.warmStart(W)
    W.warmYield = nil
    job.cor, job.W, job.wm = cor, W, wm
  end)
  S.usJob = job
  return true
end

local function stepUSSoft()
  local job = S.usJob
  if not job then return end
  local t0 = os.clock()
  job.deadline = t0 + config.v.usLoadBudget_ms / 1000
  job.yieldIfLate = job.yieldIfLate or function() if os.clock() > job.deadline then coroutine.yield() end end
  corridorLoad.readYield = coroutine.yield
  local ok, err = coroutine.resume(job.co)
  corridorLoad.readYield = nil
  job.ms, job.frames = job.ms + (os.clock() - t0) * 1000, job.frames + 1
  if ok and coroutine.status(job.co) ~= 'dead' then
    if world.now() - job.t0 < 60 then return end
    err = 'took over 60 s'
  end
  S.usJob = nil
  if not ok or err then
    S.usWhy = tostring(err)
    diag.log('W', 'corridor', 'soft load failed: %s', tostring(err))
    S.easeNext = nil
    return
  end
  S.usWhy = job.err
  if not job.cor then S.easeNext = nil; return end
  if S.W then M.unloadCorridor() end
  startModel(job.cor, job.W, job.wm)
  diag.log('I', 'corridor', 'soft load: %.0f ms over %d frames (%.1f s)', job.ms, job.frames, world.now() - job.t0)
end

-- Moves the corridor on by one chunk (stream.lua) with everything on it carried over. The outside fix-ups for each
-- carriageway: the road height profile, the bound real cars' route bookkeeping (their s), the impostor phases.
local function moveCorridor(job)
  local ncor, npack = corridorLoad.usWindow(S.cor, job.s0, job.s1)
  if not ncor then return false, npack end
  local ok, info = stream.apply(S.cor, S.W, job, ncor, npack, { onRemove = onRemove,
    onMoved = function(id, off, cw, oldLine)
      ground.shift(cw, oldLine, off)
      if S.groundSeed then S.groundSeed[id] = nil end
      for _, e in ipairs(real.pool) do
        if e.car and e.car.cwId == id and e.wpS then
          e.wpS, e.wpEnd = e.wpS - off, e.wpEnd and e.wpEnd - off
          for _, w in ipairs(e.wpPos or {}) do w[4] = w[4] - off end
        end
      end
      local st = S.W.mac[id]
      local ph = impostors.phase[st]
      if ph then
        local dc = math.floor(off / cw.cells.len + 0.5)
        local n2 = {}
        for i, x in pairs(ph) do n2[i - dc] = x end
        impostors.phase[st] = n2
      end
    end })
  if not ok then return false, info end
  diag.event('corridorMove', { s0 = job.s0, s1 = job.s1, ms = info.ms, warm_ms = info.warmMs, carried = info.carried,
    dropped = info.dropped })
  diag.log('I', 'corridor', 'moved on to %.1f-%.1f km of the chain: %d cars carried, %.1f ms (+%.1f ms warming)',
    job.s0 / 1000, job.s1 / 1000, info.carried, info.ms, info.warmMs)
  return true
end

-- Keeps a US-data corridor under the player. Every frame on the corridor: once the player has driven usChunk_m the
-- window moves on by a chunk (the next chunk is warmed over the frames before, usPrewarmLead_m ahead of the move).
-- A jump further than usStreamMax_m, or a move that fails, reloads the whole corridor as before. Off the corridor
-- for 8 s (another motorway): loads the road the player is on.
local function followUS(now)
  stepUSSoft()
  if S.usJob then return end
  if not (config.t.usFollow and S.cor and S.cor.us and S.W) then return end
  local v = config.v
  if S.onCorridor and S.playerCw then
    S.usOffT = nil
    local job = S.streamJob
    if job and not job.done then stream.step(job, v.usPrewarmBudget_ms) end
    if now - (S.usFollowT or 0) < 0.5 or world.rebasing() then return end
    S.usFollowT = now
    local cP, dir = stream.chainPos(S.cor, S.playerCw, S.player.s)
    if not cP then return end
    local s0, s1 = stream.target(S.cor.us, cP, dir)
    if s0 then
      S.streamJob = nil
      if math.abs(s0 - S.cor.us.s0) > v.usStreamMax_m then stream.stats.reloads = stream.stats.reloads + 1; M.loadUSSoft(); return end
      if not (job and job.s0 == s0 and job.s1 == s1) then job = stream.prepare(S.cor, S.W, s0, s1) end
      -- A move due before its warm-up is done (straight after a load or a BeamNG.Earth rebase, when no prewarm ran)
      -- used to finish the warm-up in one frame: 100-220 ms hitches in the harness runs of 2026-12-03. Keep warming
      -- in usPrewarmBudget_ms slices and move once it is done; the window still reaches far ahead, so only when the
      -- player is within usDeferMin_m of its end (and the road goes on) is the rest done at once.
      if job and not job.done then
        local us = S.cor.us
        local atEnd = (dir >= 0 and us.s1 >= (us.length or math.huge) - 1) or (dir < 0 and us.s0 <= 1)
        local left = atEnd and math.huge or (dir >= 0 and us.s1 - cP or cP - us.s0)
        if left > v.usDeferMin_m then
          S.streamJob = job
          stream.stats.deferred = stream.stats.deferred + 1
          return
        end
      end
      local ok, why = false, 'no plan'
      if job then ok, why = moveCorridor(job) end
      if not ok then
        diag.log('W', 'corridor', 'could not move the corridor on (%s): reloading it', tostring(why))
        stream.stats.reloads = stream.stats.reloads + 1
        S.easeNext = true
        M.loadUSSoft()
      end
      return
    end
    -- warm the next chunk while the player drives up to the move
    local n0, n1 = stream.target(S.cor.us, cP + dir * v.usPrewarmLead_m, dir)
    if n0 and math.abs(n0 - S.cor.us.s0) <= v.usStreamMax_m then
      if not (job and job.s0 == n0 and job.s1 == n1) then S.streamJob = stream.prepare(S.cor, S.W, n0, n1) end
    else
      S.streamJob = nil
    end
    -- fallback (a move failed and left the window short): the old reload near the end
    local cw = S.cor.cways[S.playerCw]
    local spec = cw.spec and cw.spec.chain
    if cw.line.length - S.player.s < v.usFollowMargin_m and spec and spec.s1 < spec.length - 200 and spec.id == S.cor.us.chain then
      S.easeNext = true
      M.loadUSSoft()
    end
  else
    S.streamJob = nil
    -- just after a teleport the new place loads within a second or two (harness teleport-sweep 2026-12-03: Seattle to
    -- Albuquerque, nothing drawn for 12 s while the old corridor waited out the 8 s meant for driving off a motorway)
    local jumped = now - (S.jumpT or -math.huge) < 20
    if now - (S.usFollowT or 0) < (jumped and 0.5 or 2) then return end
    S.usFollowT = now
    S.usOffT = S.usOffT or now
    if now - S.usOffT > (jumped and 1 or 8) then
      S.usOffT = now
      S.easeNext = now - (S.jumpT or -math.huge) > 30    -- drove off (a teleport loads the new place at once)
      M.loadUSSoft()
    end
  end
end

function M.buildHere(ahead, behind)
  local cor, err = corridorLoad.buildHere(ahead, behind)
  if not cor then msg('cannot build a corridor here: ' .. tostring(err)); return false end
  startModel(cor)
  return true
end

function M.unloadCorridor()
  if S.W then
    for _, id in ipairs(S.W.cor.order) do
      for _, c in ipairs(S.W.mic[id].cars) do if c.vid then real.unbind(c) end end
    end
  end
  puppets.hideAll()
  nearmodels.hideAll()
  fade.reset()
  S.cor, S.W, S.T, S.player, S.puppetSet, S.nearSet, S.lod1Set, S.farSet = nil, nil, tiers.new(), nil, {}, {}, {}, {}
  msg('corridor unloaded')
end

function M.takeover()
  if fleet.state == 'released' then fleet.reset() end     -- our own pool is spawned again on the next frames
  return real.takeover()
end
function M.releaseTraffic()
  if S.W then
    for _, id in ipairs(S.W.cor.order) do
      for _, c in ipairs(S.W.mic[id].cars) do
        if c.vid then real.unbind(c) end
        if S.T.real[c] then tiers.onDemoted(S.T, c, world.now()) end
      end
    end
  end
  real.release()
  fleet.state = 'released'          -- our own vehicles are deleted; M.takeover (or the mod off and on) brings them back
end

-- ------------------------------------------------------------------ helpers
local function msOf(car) return S.W and car.cwId and S.W.mic[car.cwId] end

local function cwOf(car) local ms = msOf(car); return ms and ms.cw end
M.cwOf = cwOf

local function poseOf(car)
  local ms = msOf(car)
  if not ms then return nil end
  return micro.pose(ms, car, S.W.alpha)
end
M.poseOf = poseOf

-- The player's steering input, polled from the vehicle at 10 Hz (vehicle Lua answers with onPlayerSteer). Used by
-- motion.lua only as a predictor of how the direction of travel is about to change.
local STEER_POLL = [[local s = electrics.values.steering_input or 0
obj:queueGameEngineLua(string.format('if hwTraffic_main then hwTraffic_main.onPlayerSteer(%d, %.3f) end', obj:getId(), s))]]
local function pollSteer(veh, now)
  if now - (S.steerPollT or -1) < 0.1 then return end
  S.steerPollT = now
  pcall(function() veh:queueLuaCommand(STEER_POLL) end)
end

-- which carriageway the player is on, and the player's motion on it. Position decides the carriageway (nearest
-- line within the road width); direction only matters when taking a NEW carriageway, and then it is the direction
-- of travel (velocity; the body only when nearly stopped), either way along the line, so driving against the
-- traffic still counts as being on that carriageway. The current carriageway wins ties (stickLat_m) and is kept for
-- offCorridorGrace_s after the player leaves its width, so a spin onto the shoulder does not hand every real car
-- back and take it again a moment later.
local function locatePlayer()
  local veh = world.playerVehicle()
  if not veh then S.onCorridor = false; return nil end
  local now = world.now()
  local c = world.vehCentre(veh)
  local _, vel, dir = world.vehPose(veh)
  local dt = S.motionT and math.min(0.25, now - S.motionT) or 0
  S.motionT = now
  local steer = S.steerIn and S.steerIn.vid == veh:getID() and now - S.steerIn.t < 0.5 and S.steerIn.val or nil
  motion.update(S.motion, dt, vel.x, vel.y, dir.x, dir.y, steer)
  pollSteer(veh, now)
  local mx, my = S.motion.dirX, S.motion.dirY
  local best, bestScore, bestS, bestLat
  if S.capture then
    -- top-down capture: the (hidden) player car is not traffic; leave it out of the model
    S.playerVeh = veh
    S.onCorridor = false
    if S.playerCw and S.W then micro.removeCar(S.W.mic[S.playerCw], S.player) end
    S.playerCw = nil
    return veh
  end
  local v = config.v
  local cur, curS, curLat, curHalf
  local near, nearS, nearLat
  for _, id in ipairs(S.cor.order) do
    local cw = S.cor.cways[id]
    local hint = (id == S.playerCw and S.player and S.player.s - S.player.len / 2) or nil
    local s, lat = geo.project(cw.line, c.x, c.y, hint, 300)
    if s then
      lat = lanefix.unmap(cw, s, lat)
      local _, _, _, dx, dy = geo.sample(cw.line, s, 0)
      local along = math.abs(mx * dx + my * dy)
      local n = cw.cells.lanes[math.max(1, math.min(cw.cells.n, math.floor(s / cw.cells.len) + 1))]
      local half = n * v.laneWidth_m / 2 + 5
      local mine = id == S.playerCw
      if mine then cur, curS, curLat, curHalf = id, s, lat, half end
      local score = math.abs(lat) - (mine and v.stickLat_m or 0)
      if not nearLat or math.abs(lat) < math.abs(nearLat) then near, nearS, nearLat = id, s, lat end
      if math.abs(lat) < half and (mine or along > 0.3) and (not bestScore or score < bestScore) then
        best, bestScore, bestS, bestLat = id, score, s, lat
      end
    end
  end
  S.playerVeh = veh
  if best then
    S.onCorridorT = now
  elseif cur and now - (S.onCorridorT or -math.huge) < v.offCorridorGrace_s and math.abs(curLat) < curHalf + 15 then
    best, bestS, bestLat = cur, curS, curLat                   -- briefly off the lanes (spin, shoulder): keep it
  end
  -- 0.9.3 (owner: "When I'm getting on an on ramp, or near a highway but not on it, I can't see any traffic", and
  -- traffic popping in while driving in an area): beside the road within besideRange_m (a ramp, a frontage road, the
  -- shoulder of lanes the data lacks) the player stays with the nearest carriageway, outside its lanes (micro.pin
  -- shoulder: in no lane, no bubble unless something is right beside him). The traffic keeps being drawn near him and
  -- the corridor is not thrown away and reloaded 8 s later.
  S.beside = nil
  -- at most besideMax_s at a time: then the off-corridor path looks for a motorway under him (another motorway
  -- near this one, review 2026-12-03); the same stretch is not loaded again (sameStretch)
  local besideOk = now - (S.besideSince or now) < v.besideMax_s
  if not best and near and math.abs(nearLat) < v.besideRange_m and besideOk then
    best, bestS, bestLat = near, nearS, nearLat
    S.beside = true
    S.besideSince = S.besideSince or now
  elseif best then
    S.besideSince = nil                     -- back on the road
  end
  if not best then
    S.onCorridor = false
    if S.playerCw and S.W then micro.removeCar(S.W.mic[S.playerCw], S.player) end
    S.playerCw = nil
    return veh
  end
  if best ~= S.playerCw then
    if S.playerCw then micro.removeCar(S.W.mic[S.playerCw], S.player) end
    S.playerCw = best
    S.player.len = world.vehLength(veh)
    micro.addPinned(S.W.mic[best], S.player)
    S.player.s = bestS + S.player.len / 2
    S.player.sPrev = S.player.s
  end
  -- his size every frame (a vehicle swap on the same carriageway; tiers.insideHim uses the same box as real.blockedAt:
  -- contrarian on the round 8 code #2)
  S.player.len, S.player.width = world.vehLength(veh), world.vehWidth(veh)
  local cw = S.cor.cways[best]
  local _, _, _, dx, dy = geo.sample(cw.line, bestS, 0)
  -- road curvature here (rad/m, counter-clockwise +) so following a bend is not read as turning
  local _, _, _, dx2, dy2 = geo.sample(cw.line, bestS + 20, 0)
  local kappa = motion.wrap(math.atan2(dy2, dx2) - math.atan2(dy, dx)) / 20
  local vs, vl, om, omT = motion.roadFrame(S.motion, dx, dy, kappa)
  S.player.offRoad = S.beside   -- beside the road (or crossing over it): in no lane, whatever the offset (micro.pin)
  micro.pin(S.W.mic[best], S.player, bestS + S.player.len / 2, bestLat, vs, 0)
  micro.passingShoulder(S.W.mic[best], S.player)
  S.onCorridor = true
  S.playerX, S.playerY, S.playerDx, S.playerDy = c.x, c.y, dir.x, dir.y
  S.playerZ = c.z
  S.playerVx, S.playerVy = vel.x, vel.y
  local pmo = S.playerMotion
  pmo.lat, pmo.vs, pmo.vl, pmo.omega, pmo.omegaT = bestLat, vs, vl, om, omT
  pmo.headSign = (dir.x * dx + dir.y * dy) >= 0 and 1 or -1
  return veh
end

-- micro window centres per carriageway: the player's s on its own; the projection on the others when near
local env = { centre = {}, playerS = {}, onRemove = onRemove }
local function windowCentres(cam)
  for k in pairs(env.centre) do env.centre[k] = nil end
  for k in pairs(env.playerS) do env.playerS[k] = nil end
  env.playerCw = S.playerCw
  local px, py
  if S.playerVeh then local p = S.playerVeh:getPosition(); px, py = p.x, p.y else px, py = cam.x, cam.y end
  for _, id in ipairs(S.cor.order) do
    local cw = S.cor.cways[id]
    if id == S.playerCw then
      env.centre[id], env.playerS[id] = S.player.s, S.player.s
    else
      local s, lat = geo.project(cw.line, px, py)
      -- up to the farthest pairing usdata makes (OPP_M, 600 m): beyond 400 m the other carriageway had no model
      -- cars at all, only LOD 2 from the macro model
      if s and math.abs(lat) < 650 then env.centre[id] = s end
    end
  end
  -- spawning: never pop a ramp car into view within 150 m of the camera
  env.canSpawnAt = function(cw2, s, lane)
    local x, y, z = geo.sample(cw2.line, s, 0)
    local inView, d = tiers.view(cam, x, y, z + 1)
    return not (inView and d < 150)
  end
  -- owner 2026-12-03: "Traffic data often pops in while I'm driving in an area still. If it's not the initial load,
  -- it should ease in, no direct spawn ins near the player". A window that opens later (a reload, the other
  -- carriageway coming within range) leaves the cars near the camera as ghosts (micro.spawnCell). Not in the first
  -- 3 s of a load, nor for 8 s after a teleport (S.jumpT): those fill at once.
  local now = world.now()
  if now >= (S.easeAfter or math.huge) and now - (S.jumpT or -math.huge) > 8 then
    local v = config.v
    env.noSpawnNear = function(cw2, s)
      local x, y, z = geo.sample(cw2.line, s, 0)
      local inView, d = tiers.view(cam, x, y, z + 1)
      return d < v.easeNear_m or (inView and d < v.easeView_m)
    end
  else
    env.noSpawnNear = nil
  end
end

-- ------------------------------------------------------------------ road height profile (ground.lua)
-- Seeded from the road under the player's wheels every 2 s, on every carriageway near the player, then extended
-- along the micro windows with at most 40 rays per frame.
local function stepGround(now)
  local veh = S.playerVeh or world.playerVehicle()
  if not veh then return end
  S.groundSeed = S.groundSeed or {}
  local p = veh:getPosition()
  local zRoad = world.groundZ(p.x, p.y, p.z - 3)         -- ray from 1 m above the vehicle's reference point
  if not zRoad or zRoad > p.z + 0.5 or zRoad < p.z - 3 then zRoad = p.z - 0.5 end
  local budget = 40
  local refCw = S.playerCw and S.cor.cways[S.playerCw]
  local refS = refCw and S.player and S.player.s
  for _, id in ipairs(S.cor.order) do
    local s = env.centre[id]
    local cw = S.cor.cways[id]
    if s then
      local sd = S.groundSeed[id]
      if not sd or now - sd.t > 2 or math.abs(sd.s - s) > 60 then
        -- another carriageway may run higher or lower than the player's (a viaduct): seed it at its own height
        sd = { i = ground.seed(cw, s, ground.seedZ(cw, s, zRoad, refCw, refS), now), s = s, t = now }
        S.groundSeed[id] = sd
      end
      local before = ground.stats.rays
      ground.update(cw, sd.i, config.v.window_m + 200, config.v.windowBehind_m + 150, now, budget)
      budget = budget - (ground.stats.rays - before)
      if budget <= 0 then break end
    end
  end
  -- gaps in the game's road graph along each carriageway (navgap.lua): a few checks a frame round the player
  for _, id in ipairs(S.cor.order) do
    local s = env.centre[id]
    if s then navgap.update(S.cor.cways[id], s, 3); lanefix.update(S.cor.cways[id], s, 2, ground.at) end
  end
  -- far heights for LOD 2 (ground.updateFar): a few rays a frame out to the LOD 2 range
  if now - (S.farT or -1) < 0.1 then return end
  S.farT = now
  local farBudget = 6
  local cam = world.camera()
  for _, id in ipairs(S.cor.order) do
    local cw = S.cor.cways[id]
    local sc = geo.project(cw.line, cam.x, cam.y)
    if sc and farBudget > 0 then
      farBudget = farBudget - ground.updateFar(cw, sc, math.max(config.v.impostorRangeDay_m, config.v.impostorRangeNight_m),
        now, farBudget)
    end
  end
end

-- ------------------------------------------------------------------ the game's traffic off the highways
-- worldtraffic.lua: on with config.t.worldTraffic and our own pool (without it the mod takes the game's cars over)
local function worldOn() return config.t.worldTraffic and config.t.ownPool end
local function stepWorld(now)
  if not worldOn() then
    if worldtraffic.state ~= 'idle' then worldtraffic.stop(S.W) end
    return
  end
  if now - (S.worldT or -1) < 0.2 then return end
  S.worldT = now
  local T = S.T
  local nReal = 0
  for _ in pairs(T.real) do nReal = nReal + 1 end
  local pv = world.playerVehicle()
  worldtraffic.update({
    W = S.W, cor = S.W and S.cor or nil, onHighway = S.onCorridor,
    ourNeed = S.onCorridor and math.max(nReal, T.nWant or 0) or nReal,
    ownVid = function(id) return real.byVid[id] ~= nil or real.byTrailer[id] ~= nil end,
    playerVid = pv and pv:getID() or nil,
    cam = world.camera(),
    -- start once a level and the player's car are there (on Earth: once the world is ready)
    canStart = pv ~= nil and (world.earth() == nil or world.earthReady()),
  })
end

-- ------------------------------------------------------------------ the frame
local function stepTiers(cam, now)
  local T = S.T
  local standby, parked = real.free()
  -- the cap on physics cars (realSlots) is a cap on cars on the road, not on wanted ones: kept cars (bubble keep,
  -- wrecks, cars still fading) used to come on top, and with a pool of 24 up to 12-14 were bound at once (harness
  -- drive-shoulder-jam 2026-12-03 11:48, bound max 12)
  local onRoad = 0
  for _, e in ipairs(real.pool) do
    if e.state == 'bound' or e.state == 'binding' then onRoad = onRoad + 1 end
  end
  local ctx = { now = now, cam = cam, lists = S.W.mic, posOf = function(c) return poseOf(c) end,
    gapNear = function(c, ahead) local ms = msOf(c); return ms and navgap.first(ms.cw, c.s - 30, c.s + ahead) end,
    freeSlots = math.min(standby + parked, math.max(0, config.v.realSlots - onRoad)),
    player = S.onCorridor and { car = S.player, cw = S.playerCw, x = S.playerX, y = S.playerY, dx = S.playerDx,
      dy = S.playerDy, onCorridor = true, lat = S.playerMotion.lat, vs = S.playerMotion.vs, vl = S.playerMotion.vl,
      omega = S.playerMotion.omega, omegaT = S.playerMotion.omegaT, headSign = S.playerMotion.headSign,
      wvx = S.playerVx, wvy = S.playerVy, z = S.playerZ } or nil }
  if not real.taken then ctx.freeSlots = 0 end
  -- the physics budget shared with the game's traffic off the highways (worldtraffic.lua)
  if worldOn() then
    local nReal = 0
    for _ in pairs(T.real) do nReal = nReal + 1 end
    ctx.slotCap = worldtraffic.ourCap(config.v, worldtraffic.active)
    ctx.freeSlots = math.min(ctx.freeSlots, math.max(0, ctx.slotCap - nReal))
  end
  tiers.update(T, ctx)
  -- cars that gave way (tiers: no slot, the player about to drive through them) are hidden at once, in every LOD
  for _, ms in pairs(S.W.mic) do
    for _, c in ipairs(ms.cars) do
      if c.gaveWay and c.gaveWayAt == now then
        nearmodels.hideCar(c)
        puppets.hideCar(c)
        S.puppetSet[c], S.nearSet[c], S.lod1Set[c], S.farSet[c] = nil, nil, nil, nil
      end
    end
  end
  for _, c in ipairs(T.demote) do
    if c.vid then fade.vehicleDone(c.vid); real.unbind(c) end
    tiers.onDemoted(T, c, now)
    diag.event('tier', { car = c.id, to = 'model', why = c.demWhy, reach = c.reachT, s = c.s })
    c.demWhy = nil
    -- shown in this same frame (no gap): as LOD 0, the same simplified model as the soft body, when one is ready.
    -- At full strength at once (fadeSkip): the soft body is gone this frame (demotions wait for a hidden moment).
    S.puppetSet[c] = true
    c.fadeSkip = true
    local nNear = 0
    for _ in pairs(S.nearSet) do nNear = nNear + 1 end
    if nNear < config.nearBudget() and nearmodels.canDraw(c) then
      c.tier = 'near'
      S.nearSet[c] = true
    else
      c.tier = 'puppet'
      -- a soft body is near the player: the lookalike, not the LOD 1 made from LOD 0 (lod1MinDist_m)
      S.lod1Set[c] = true
    end
  end
  for _, c in ipairs(T.promote) do
    local ms = msOf(c)
    local ok, why = real.bind(c, ms and ms.cw, poseOf)
    if not ok then tiers.onPromoteFailed(T, c, why, world.now()); diag.log('T', 'tiers', 'promotion of %d failed: %s', c.id, tostring(why)) end
  end
end

real.onBound = function(car, e)
  tiers.onPromoted(S.T, car, world.now())
  -- when it is demoted again, LOD 0 shows the pool car it was, not the look it had before
  car.near = nearmodels.lookOf(e) or car.near
  -- the soft body fades in while the model car it replaces fades out where it is (fade.lua); one that gave way (its
  -- model already hidden, him about to reach it) is shown at once: nothing was visible, then a see-through car
  -- for 0.5 s in front of him (contrarian on the round 11 code #2)
  if car.gaveWay then
    car.gaveWay, car.handedBackHidden = nil, nil
  else
    fade.vehicleIn(e.vid)
  end
  puppets.release(car)
  nearmodels.release(car)
  S.puppetSet[car], S.nearSet[car], S.lod1Set[car], S.farSet[car] = nil, nil, nil, nil
  diag.event('tier', { car = car.id, to = 'real', reach = car.reachT, s = car.s })
end
-- never while the player touches it or is about to (tiers.handBackOk)
real.canHandBack = function(car, stalledFor) return tiers.handBackMode(S.T, car, stalledFor) end
-- a swapped-in car that kept slewing off the road (real.lua swap yaw guard): back to a puppet in its lane
real.onSwapFailed = function(car, _, why, hide)
  if car.vid then fade.vehicleDone(car.vid) end
  real.unbind(car)
  tiers.onDemoted(S.T, car, world.now())
  car.tier = 'puppet'
  diag.event('tier', { car = car.id, to = 'puppet', why = why or 'swap yaw', s = car.s, hidden = hide or nil })
  if hide then
    -- handed back against the player (tiers.handBackMode): hidden until he is clear of it, never drawn inside him
    car.gaveWay, car.gaveWayAt, car.handedBackHidden = true, world.now(), true
    S.T.stats.gaveWay = (S.T.stats.gaveWay or 0) + 1
    diag.event('giveWay', { car = car.id, cw = car.cwId, why = why })
    return
  end
  car.fadeSkip = true
  S.puppetSet[car] = true
  S.lod1Set[car] = true           -- near the player: the lookalike (lod1MinDist_m)
end
-- a car blocked by a real one fails its bind every frame until the way clears (Aidan's log, 2026-12-02: 30 lines a
-- second for the same car, each a synchronous write to beamng.log): one line per car per 5 s, with the count
local bindFailT = setmetatable({}, { __mode = 'k' })
real.onBindFailed = function(car, err)
  local now, b = world.now(), bindFailT[car]
  tiers.onPromoteFailed(S.T, car, err, now)
  car.lastBindFail = tostring(err)
  if not b then b = { t = -1e9, n = 0 }; bindFailT[car] = b end
  b.n = b.n + 1
  if now - b.t >= 5 then
    diag.log('W', 'real', 'bind failed for car %d: %s%s', car.id, tostring(err), b.n > 1 and string.format(' (%d times)', b.n) or '')
    b.t, b.n = now, 0
  end
end

local function stepPuppets(cam, dt)
  S.puppetT = S.puppetT + dt
  if S.puppetT >= 0.2 then
    S.puppetT = 0
    local list = {}
    for _, id in ipairs(S.cor.order) do
      local ms = S.W.mic[id]
      for _, c in ipairs(ms.cars) do
        if not c.pinned and not c.gaveWay then
          local x, y, z = micro.pose(ms, c, S.W.alpha)
          list[#list + 1] = { car = c, cwId = id, x = x, y = y, z = c.zDraw or z }
        end
      end
    end
    local set = tiers.updatePuppets(S.T, { all = list, cam = cam, player = { cw = S.playerCw } })
    -- recently demoted cars stay drawn for at least 2 s, in the LOD they had (no blink at the swap); those that were
    -- LOD 0 keep it and count against its cap first
    local now = world.now()
    local keepNear = {}
    for c in pairs(S.puppetSet) do
      if c.demotedAt and now - c.demotedAt < 2 and not c.removed and c.tier ~= 'real' then
        set[c] = true
        if S.nearSet[c] then keepNear[#keepNear + 1] = c end
      end
    end
    -- lod-cycle run 2026-12-03: cars flapped LOD 1 <-> LOD 2 within one update at 90-300 m (the edge of the LOD 1
    -- set). A car stays in LOD 1 at least nearHold_s after it got there, and does not come back sooner after leaving.
    local holdP = config.v.nearHold_s or 1.0
    for c in pairs(S.puppetSet) do
      if not set[c] and c.lod1At and now - c.lod1At < holdP and not c.removed and c.tier ~= 'real' then set[c] = true end
    end
    for c in pairs(set) do
      if not S.puppetSet[c] and c.lod2At and now - c.lod2At < holdP then set[c] = nil end
    end
    -- LOD 0: the nearest of them get the game's simplified traffic model (the soft body's own look)
    -- (not during a top-down capture: every car is LOD 1 there)
    -- lod-cycle run 2026-12-03: cars flapped LOD 1 -> LOD 0 -> LOD 1 (and back) within one 0.2 s update at 50-70 m,
    -- as two cars traded the last LOD 0 places. A car stays in LOD 0 at least nearHold_s after it got there, and
    -- does not come back for nearHold_s after it left (unless it is the only way to fill the places).
    local hold = config.v.nearHold_s or 1.0
    for c in pairs(S.nearSet) do
      if c.nearAt and now - c.nearAt < hold and set[c] and not c.removed and c.tier ~= 'real' then keepNear[#keepNear + 1] = c end
    end
    local near = tiers.updateNear(S.T, function(c)
      if c.nearLeftAt and now - c.nearLeftAt < hold and not S.nearSet[c] then return false end
      return not capture.running() and nearmodels.canDraw(c)
    end, nil, keepNear)
    for c in pairs(near) do if not S.nearSet[c] then c.nearAt = now end end
    for c in pairs(S.nearSet) do if not near[c] then c.nearLeftAt = now end end
    -- LOD 1: the car's own LOD 0 model simplified (0.9) when one is made, else the hand-built lookalike
    local lod1, far = {}, {}
    local capturing = capture.running()
    for c in pairs(set) do
      if not near[c] then
        -- not near the camera (a jam with every LOD 0 slot taken): the lookalike there (config.v.lod1MinDist_m)
        local minD = (config.v.lod1MinDist_m or 40) * (S.farSet[c] and 0.85 or 1)
        if not capturing and (c.camD or 1e9) >= minD and nearmodels.canDrawFar(c) then far[c] = true
        else lod1[c] = true end
      end
    end
    -- LOD 2 (impostors) fades in for cars leaving LOD 1 and out for cars arriving, over the same time (fade.lua)
    for c in pairs(S.puppetSet) do if not set[c] and c.tier ~= 'real' then c.lod2At, c.lod1At = now, nil end end
    for c in pairs(set) do if not S.puppetSet[c] then c.lod1At, c.lod2At = now, nil end end
    for _, id in ipairs(S.cor.order) do
      for _, c in ipairs(S.W.mic[id].cars) do
        if c.tier ~= 'real' and c.tier ~= 'player' then c.tier = near[c] and 'near' or set[c] and 'puppet' or 'micro' end
      end
    end
    S.puppetSet, S.nearSet, S.lod1Set, S.farSet = set, near, lod1, far
  end
  local iso = config.t.isolate
  if capture.running() then guard.clear() else guard.update(dt) end
  puppets.update((iso == 'none' or iso == 'puppets') and S.lod1Set or {}, poseOf, cam, S.night, S.frame, cwOf)
  nearmodels.update((iso == 'none' or iso == 'near') and S.nearSet or {}, poseOf, cam, S.night, S.frame, cwOf)
  nearmodels.updateFar((iso == 'none' or iso == 'puppets') and S.farSet or {}, poseOf, cam, S.night, S.frame, cwOf)
  fade.update(dt)
end

-- the debug modules (window, map, overlays) are loaded the first time debug mode is on, never for normal play
local overlays, debugui, probes
local function lazy()
  probes = probes or require('hwTraffic/probes')
end
local function lazyDebug()
  overlays = overlays or require('hwTraffic/overlays')
  debugui = debugui or require('hwTraffic/debugui')
end

local function update(dtReal, dtSim)
  local now = world.now()
  local cam = world.camera()
  S.frame = S.frame + 1
  if not S.W then return cam end
  if world.rebasing() then return cam end
  local tg = config.t
  S.night = world.isNight(model.hour(S.W))
  real.setNight(S.night)
  diag.run('player', locatePlayer)
  -- a teleport (the player moved much further than his speed allows): the windows may fill at once (windowCentres)
  local pv = S.playerVeh
  if pv then
    local p = pv:getPosition()
    local lp = S.lastPos
    if lp then
      local vel = pv:getVelocity()
      local sp = math.sqrt(vel.x * vel.x + vel.y * vel.y)
      local d = math.sqrt((p.x - lp.x) ^ 2 + (p.y - lp.y) ^ 2)
      if d > 30 + sp * math.max(dtReal or 0, dtSim or 0) * 3 then S.jumpT = now end
    end
    S.lastPos = { x = p.x, y = p.y }
  end
  windowCentres(cam)
  diag.run('ground', stepGround, now)
  if dtSim > 0 and tg.enabled then
    diag.run('model', model.update, S.W, dtSim, env)
    S.easeAfter = S.easeAfter or now + 3
    scenarios.update(S.W)
  end
  if capture.running() then diag.run('capture', capture.update, S) end
  -- real cars: pin + steer (steering 5 Hz)
  S.steerAcc = S.steerAcc + dtSim
  local steerNow = S.steerAcc >= 0.2
  if steerNow then S.steerAcc = 0 end
  diag.run('real', function()
    local bys = {}
    for _, e in ipairs(real.pool) do
      if e.state == 'bound' and e.car then
        local ms = msOf(e.car)
        if ms then
          bys[ms] = bys[ms] or micro.sortLanes(ms)
          real.updateBound(e, ms, bys[ms], steerNow)
        end
      end
    end
    if steerNow then real.wreckBlocks(msOf) end      -- a wreck blocks the lanes its body covers (drive-i5-am)
    real.update((S.onCorridor and real.taken) and config.v.standby or 0, S.T.candidates)
    if config.t.nearTier then nearbuild.update(real.pool) end
    nearmodels.checkMaterials(real.pool)
    if config.t.nearTier then
      -- a model file not loaded yet waits for a calm moment (nearmodels.loadPending: chaos-i405 400 ms hitches)
      local pveh, sp = world.playerVehicle(), nil
      if pveh then local vel = pveh:getVelocity(); sp = math.sqrt(vel.x * vel.x + vel.y * vel.y + vel.z * vel.z) end
      local sta = rawget(_G, 'simTimeAuthority')
      nearmodels.loadPending(sta and sta.getPause and sta.getPause() or false, sp, world.now())
    end
  end)
  -- elevation calibration for packs (US data too): the line heights are moved onto the ground under the player.
  -- 0.8.2 (owner: "floating cars in the sky"; harness audit 2026-12-03: after a teleport Earth holds the player in
  -- the air while the ground loads, and every model car was drawn at the uncalibrated line height, metres to km off).
  -- Until the first calibration lands (ground under the player's wheels) no model car is drawn and none goes soft
  -- body; it is tried every second until then, and the first one takes the whole offset (later ones half).
  local cal = S.cor.source ~= 'pack' or S.cor.zCal
  if S.cor.source == 'pack' and S.playerVeh and now - S.calibT > (cal and 10 or 1) then
    S.calibT = now
    local p = S.playerVeh:getPosition()
    local off = corridorLoad.calibrateZ(S.cor, p.x, p.y, p.z)
    if off then
      if not S.cor.zCal then diag.log('I', 'corridor', 'heights calibrated on the ground (%.1f m)', S.cor.zOffset or 0) end
      S.cor.zCal = true
      if math.abs(off) > 0.05 and cal then diag.log('I', 'corridor', 'elevation offset %.2f m', off) end
    end
    cal = S.cor.zCal
  end
  S.waitGround = not cal or nil
  if cal then
    if not tg.freezeTiers then diag.run('tiers', stepTiers, cam, now) end
    diag.run('puppets', stepPuppets, cam, dtReal)
    if tg.isolate == 'none' or tg.isolate == 'impostors' then
      diag.run('impostors', impostors.update, S.W, cam, S.playerCw, S.night, S.puppetSet, S.W.t)
    end
  else
    -- nothing drawn while the heights are unknown (the model runs on)
    S.puppetSet, S.nearSet, S.lod1Set = {}, {}, {}
    puppets.update({}, poseOf, cam, S.night, S.frame, cwOf)
    nearmodels.update({}, poseOf, cam, S.night, S.frame, cwOf)
  end
  -- the recorder (last 10 min for a bug replay) is a debug tool: it keeps nothing while debug mode is off
  if tg.debugMode then recorder.update(S.W, S.T, dtSim, { frameMs = S.frameMs, ours = diag.frame.ours }) end
  return cam
end

local function tryAutoLoad()
  if S.W or not config.t.autoLoad then return end
  local now = world.now()
  if now - S.autoTried < 3 then return end
  S.autoTried = now
  if not world.earthReady() then return end
  if config.t.autoLoadUS and corridorLoad.usAvailable() then
    M.loadUSSoft()   -- US data installed: only the road under the player (not on a motorway yet: try again in 3 s)
    return
  end
  local packs = corridorLoad.listPacks()
  if #packs > 0 then M.loadPack(packs[1]); return end
  -- no road data at all: the zip ships none (it is built on the player's PC). Say where it goes, once per level.
  if not S.noDataSaid then
    S.noDataSaid = true
    msg('no road data: build it on your PC with tools/build_corridor.py (I-405 pack) or tools/build_us.py (all-US data)'
      .. ' and put it in <user folder>/settings/hwTraffic/corridors/ or settings/hwTraffic/us/ (kept across mod updates)')
  end
end

-- Owner 2026-12-03: "huge lag spikes when first loading in a highway, these should load in gentler and without
-- stuttering". The pool's spawns (each stalls the game 0.2-1 s) ran one every 0.5 s from the first corridor on, for
-- about 20 s, while he drove. Like the game's own traffic (freeroam.lua onPlayerCameraReady), the pool now spawns
-- behind the loading screen: at the level start, and when he turns the mod on or respawns the pool from the menus.
-- Anything else (no loading screen API) spawns as before. COVER_MAX_S: never hold the screen longer than that.
local COVER_TAG, COVER_MAX_S = 'hwTrafficPool', 50
local coverWork
local function wall() return (os.clockhp or os.clock)() end
local function coverStart(why)
  if S.cover or not (config.modEnabled and config.t.ownPool and config.t.poolCover) or fleet.state ~= 'idle' then return end
  local gs = rawget(_G, 'core_gamestate')
  if not (gs and gs.requestEnterLoadingScreen and gs.requestExitLoadingScreen) then return end
  if not pcall(gs.requestEnterLoadingScreen, COVER_TAG) then return end
  S.cover = { t0 = wall(), why = why }
  diag.log('I', 'fleet', 'spawning the pool behind the loading screen (%s)', why)
end
local function coverEnd(why)
  if not S.cover then return end
  nearbuild.boostMs = nil
  local gs = rawget(_G, 'core_gamestate')
  if gs and gs.requestExitLoadingScreen then pcall(gs.requestExitLoadingScreen, COVER_TAG) end
  diag.log('I', 'fleet', 'loading screen released: %d vehicles in %.1f s (%s)', fleet.stats.spawned, wall() - S.cover.t0, why)
  diag.event('poolCover', { why = S.cover.why, spawned = fleet.stats.spawned, s = wall() - S.cover.t0, ended = why })
  S.cover = nil
end
M.coverStart, M.coverEnd = coverStart, coverEnd

-- After the pool, the rest of the first-drive loading stays behind the loading screen too (harness first-load and
-- chaos runs 2026-12-03, after the pool fix: 100-440 ms frames on the first drive from building or first drawing a
-- car model): the corridor's soft load, the LOD 0 / LOD 1 models of the pool's configs (from the cache, or built
-- with a bigger slice per frame), then one object of each model shape, one a frame (the engine loads a shape file
-- the first time an object uses it). true while there is more to do. A corridor that has not started loading
-- COVER_WAIT_S after the pool is ready (the player is not on a motorway) is not waited for.
local COVER_WAIT_S = 8
coverWork = function()
  local c = S.cover
  c.poolT = c.poolT or wall()
  if S.usJob then return true end
  if not S.W then return wall() - c.poolT < COVER_WAIT_S end
  if not config.t.nearTier then return false end
  nearbuild.boostMs = config.v.coverBuildMs
  if nearbuild.pending(real.pool) then return true end
  -- LOD 0 files use the materials a simple_traffic vehicle of ours registered: none, no early load of them
  for cfg, d in pairs(nearmodels.checkMaterials(real.pool) and nearbuild.done or {}) do
    if d and nearmodels.prewarm(d) then return true end
    local l1 = config.t.lod1FromNear and nearbuild.lod1[cfg]
    if l1 and l1.shape and nearmodels.prewarm(l1.shape) then return true end
  end
  for _, vr in ipairs(require('hwTraffic/shapes').VARIANTS) do
    if puppets.prewarm(puppets.shapeFile(vr)) then return true end
  end
  return false
end

-- only where there is road data (as before, a map without any never spawns the pool)
function M.onPlayerCameraReady()
  pcall(function()
    if not S.alive then return end
    lazy()
    if not (corridorLoad.usAvailable() or #corridorLoad.listPacks() > 0) then return end
    coverStart('level start')
  end)
end

-- ------------------------------------------------------------------ reports, stats, the helper (2026-12-04)
-- They run while the traffic itself is switched off too: a player can still report a bug.
local function playerSpeed()
  local veh = world.playerVehicle()
  if not veh then return 0 end
  local ok, v = pcall(function() return veh:getVelocity():length() end)
  return ok and v or 0
end

local function dataRes()
  if not (S.W and S.onCorridor and S.playerCw) then return nil end
  local usdata = package.loaded['hwTraffic/usdata'] or require('hwTraffic/usdata')
  local cw = S.W.cor.cways[S.playerCw]
  local ok, info = pcall(usdata.infoAt, cw, S.player and S.player.s or 0)
  return ok and type(info) == 'table' and info.res or nil
end

-- What the report window shows and sends about the moment (report.lua): no position here (that is the GPS box).
function M.situation()
  local n = { real = 0, near = 0, puppet = 0 }
  if S.W then
    for _, id in ipairs(S.W.cor.order) do
      for _, c in ipairs(S.W.mic[id].cars) do if n[c.tier] then n[c.tier] = n[c.tier] + 1 end end
    end
  end
  local api = world.earth()
  local place = nil
  if api and api.place then local ok, pl = pcall(api.place); if ok then place = pl end end
  local earthV = nil
  if api and api.earthVersion then local ok, v = pcall(api.earthVersion); if ok then earthV = v end end
  return {
    speed_kmh = math.floor(playerSpeed() * 3.6 + 0.5),
    fps = (S.frameMs or 0) > 0 and math.floor(1000 / S.frameMs + 0.5) or nil,
    physics = n.real, models = n.near + n.puppet,
    corridor = S.onCorridor and 'on a traffic highway' or (S.W and 'off the traffic highways' or 'no traffic loaded'),
    enabled = config.modEnabled and true or false,
    region = scrub.region(place), earth = earthV, data = dataRes(),
  }
end

local function services(dt)
  helper.update(dt)
  helperinstall.update(dt)
  local api = world.earth()
  stats.update(dt, { onCorridor = S.onCorridor and config.modEnabled, speed = playerSpeed(), res = dataRes(),
    earth = api ~= nil and config.modEnabled })
  report.draw()
  welcome.update(dt)
  welcome.draw()
end

local function initServices()
  stats.versions = { mod = config.VERSION, game = rawget(_G, 'beamng_versionb') or rawget(_G, 'beamng_version') or '?',
    earth = nil }
  local api = world.earth()
  if api and api.earthVersion then local ok, v = pcall(api.earthVersion); if ok then stats.versions.earth = v end end
  stats.init(world, helper)
  report.init({ world = world, helper = helper, helperinstall = helperinstall,
    feedback = require('hwTraffic/feedback'), situation = M.situation })
  diag.onError = stats.error
  welcome.init({ stats = stats, helper = helper, helperinstall = helperinstall })
  -- (the mod loaded into a level already running: the question is due now too)
  local gm = rawget(_G, 'getMissionFilename')
  if gm then local ok, f = pcall(gm); if ok and f and f ~= '' then welcome.levelReady() end end
end

-- Ctrl + Alt + B (core/input/actions/hwTraffic.json) and the "Report a bug" app
function M.openReport() report.toggle() end

function M.onUpdate(dtReal, dtSim, dtRaw)
  if S.alive then pcall(pausetab.update, world.now()) end   -- the ESC menu tab, also while the mod is off
  if S.alive then
    local ok, err = pcall(services, dtReal or 0)
    if not ok then diag.log('W', 'report', 'reports / stats: %s', tostring(err)) end
  end
  if not S.alive or not config.modEnabled then return end
  lazy()
  local t = world.now()
  if S.lastFrameT then S.frameMs = (t - S.lastFrameT) * 1000 end
  S.lastFrameT = t
  tryAutoLoad()
  pcall(earthcompat.update)
  diag.run('usdata', followUS, t)
  if config.t.ownPool and (S.W or S.cover) then diag.run('fleet', fleet.update, t, S.cover ~= nil) end
  if S.cover then
    if wall() - S.cover.t0 > COVER_MAX_S then coverEnd('took too long')
    elseif fleet.state ~= 'spawning' then
      local ok, more = pcall(coverWork)
      if not ok then diag.log('E', 'fleet', 'loading behind the loading screen: %s', tostring(more)) end
      if not (ok and more) then coverEnd('pool ready') end
    end
  end
  diag.run('worldtraffic', stepWorld, t)
  if S.W and config.t.autoTakeover and not worldOn() and not real.gameTaken and S.onCorridor then
    local gt = rawget(_G, 'gameplay_traffic')
    if gt and gt.getTrafficList and #(gt.getTrafficList() or {}) > 0 then real.takeover() end
  end
  local cam = update(dtReal or 0, dtSim or 0)
  diag.run('probes', probes.update, dtSim or 0, S)
  -- debug mode off: not one debug call, table or require (owner: players don't pay for debugging)
  if config.t.debugMode then
    lazyDebug()
    if config.t.showOverlays then diag.run('debug', overlays.draw, S, cam) end
    if config.t.showUI then diag.run('debug', debugui.draw, S, M) end
    if config.t.showMap then diag.run('debug', debugui.drawMapWindow, S) end
    local lu = package.loaded['hwTraffic/lineup']
    if lu and lu.count() > 0 then lu.update(cam) end
  end
  diag.endFrame(S.frameMs, dtReal or 0)
  config.autoUpdate(t, S.frameMs, dtReal or 0)
  if S.frame % 60 == 0 then world.flush() end
end

-- ------------------------------------------------------------------ hooks
function M.onVehicleResetted(vid) real.onVehicleResetted(vid); if probes then probes.onReset(vid) end end
function M.onVehicleDestroyed(vid) real.vehicleDestroyed(vid) end
function M.onBeamNGEarthRebased(info)
  S.usJob = nil   -- a soft load in progress has the old game coordinates: start again
  S.lastPos = nil
  S.jumpT = world.now()   -- a long teleport rebases: the new place fills at once
  -- the lines are placed again from their latitude / longitude / height with the offset already measured, so a
  -- calibrated corridor stays calibrated (harness beside-road 2026-12-03: zCal = nil here needed the player within
  -- 25 m of a line to calibrate again; teleported 150 m beside the road, nothing was drawn at all, the owner's "near a
  -- highway but not on it, I can't see any traffic"). It is checked again on the next calibration.
  if S.cor then corridorLoad.replace(S.cor) end
  ground.reset()
  navgap.reset(); lanefix.reset()
  S.groundSeed = {}
  S.calibT = 0
  diag.event('rebase', { lat = info and info.lat, lon = info and info.lon, purpose = info and info.purpose })
  if probes then probes.onRebase(info, S) end
end
function M.onPrime(vid, text) real.onPrimeReport(vid, text); if probes then probes.onPrime(vid, text) end end
function M.onSlip(vid, tag, slip) if probes then probes.onSlip(vid, tag, slip) end end
function M.onPlayerSteer(vid, val) S.steerIn = { vid = vid, val = tonumber(val) or 0, t = world.now() } end
function M.onCouple(vid, text)
  real.stats.couple = text
  diag.event('couple', { vid = vid, did = text })
end
-- the game's coupler hooks: did a semi's trailer really latch (harness semi-hitch, owner "Semis still aren't attached")
function M.onCouplerAttached(a, b)
  real.stats.coupled = (real.stats.coupled or 0) + 1
  diag.event('coupled', { a = a, b = b })
end
function M.onCouplerDetached(a, b)
  real.stats.decoupled = (real.stats.decoupled or 0) + 1
  diag.event('decoupled', { a = a, b = b })
end
function M.onCouplerInfo(vid, along, up, kind, tag)
  real.onCouplerInfo(vid, along, up, kind, tag)
  diag.event('coupler', { vid = vid, along = along, up = up, kind = kind, tag = tag })
end
function M.onAiReport(vid, tag, mode) if probes then probes.onAiReport(vid, tag, mode) end end

local function teardown()
  pcall(coverEnd, 'teardown')
  pcall(capture.cancel)
  pcall(worldtraffic.stop, S.W)
  pcall(M.releaseTraffic)
  pcall(fleet.reset)
  pcall(puppets.clear)
  pcall(nearmodels.reset)
  pcall(nearbuild.reset)
  pcall(fade.reset)
  local lu = package.loaded['hwTraffic/lineup']
  if lu then pcall(lu.clear) end
  world.flush()
end

function M.onClientEndMission()
  pcall(welcome.levelEnd)
  pcall(stats.finish)
  local okS, st = pcall(stats.state)
  if okS and st and st.consent then
    local sec = st.seconds or {}
    diag.log('I', 'stats', 'level end: driving counted %ds, stopped %ds, no region %ds, off corridors %ds; %d queued',
      sec.counted or 0, sec.stopped or 0, sec.noRegion or 0, sec.offCorridor or 0, st.queued or 0)
  end
  teardown(); S.cor, S.W, S.noDataSaid = nil, nil, nil; S.status = 'level unloaded'
  pcall(puppets.resetMaterials)
end
-- our puppet materials go in before any puppet shape is imported (else the game writes grey stand-ins for them)
function M.onClientPostStartMission()
  pcall(puppets.loadMaterials)
  pcall(welcome.levelReady)     -- the stats question, once, a few seconds into the first drive (welcome.lua)
end

-- Master switch (config.modEnabled). Off: hand every car back to the game's traffic, remove our puppets, drop the
-- corridor and model, and stop all per-frame work (onUpdate returns at once). On: the next frames load the road under
-- the player again as on a fresh start. The choice is saved to config.json.
function M.isEnabled() return config.modEnabled and true or false end
function M.setEnabled(on)
  on = on and true or false
  if on == config.modEnabled then return on end
  if not on then
    teardown()
    S.cor, S.W, S.T, S.player, S.puppetSet, S.playerCw, S.onCorridor = nil, nil, tiers.new(), nil, {}, nil, false
    S.nearSet, S.lod1Set, S.farSet = {}, {}, {}
  end
  config.modEnabled = on
  if on then pcall(coverStart, 'mod on') end
  S.autoTried, S.usFollowT, S.usOffT = 0, nil, nil
  msg(on and 'traffic mod on' or 'traffic mod off (turn it back on with the "Traffic: On/Off" app or hwTraffic_main.setEnabled(true))')
  diag.event('modEnabled', { on = on })
  M.saveConfig(true)
  world.flush()
  return on
end
function M.toggleEnabled() return M.setEnabled(not config.modEnabled) end
function M.onExtensionUnloaded()
  pcall(stats.finish); pcall(report.close); pcall(helper.close)
  teardown(); pausetab.unregister(); world.closeFiles()
end

function M.onExtensionLoaded()
  diag.clock = world.now
  diag.writeLine = world.appendLine
  diag.echo = function(lvl, tag, m) if lvl == 'E' or lvl == 'W' then log(lvl, tag, m) end end
  -- the defaults, before any saved value (saveConfig writes only what differs from them)
  if not M.DEFAULTS then
    M.DEFAULTS = { v = {}, t = {} }
    for k, v in pairs(config.v) do M.DEFAULTS.v[k] = v end
    for k, v in pairs(config.t) do M.DEFAULTS.t[k] = v end
  end
  -- user overrides saved from the debug window
  local saved = world.readJson(world.userPath('config.json'))
  if type(saved) == 'table' then
    if saved.modEnabled == false then config.modEnabled = false end
    if saved.preset then config.applyPreset(saved.preset) end
    -- 0.8: the pool default went from 17 to 24 (LOD 0 finds its exact soft body 85 % of the time instead of 58 %);
    -- a file saved before 0.8 (no version) that holds the old default takes the new one
    local old = saved.version == nil
    -- 0.9.3 (2026-12-04): config.json held EVERY tunable, so a fix that changed a default never reached a player
    -- who had once pressed Save (the drive ran forceAt_s 2 and guard_s 3 from an old file). A file from another
    -- version keeps only the player's own settings (the ESC menu's, M.PLAYER_SETTINGS); the internal tunables come
    -- from the new code. Saves now hold only values that differ from the defaults.
    local sameVersion = saved.version == config.VERSION
    local keepV, keepT = {}, {}
    for _, d in pairs(M.PLAYER_SETTINGS) do if d[1] == 'v' then keepV[d[2]] = true else keepT[d[2]] = true end end
    for k, v in pairs(saved.v or {}) do
      if config.v[k] ~= nil and type(v) == type(config.v[k]) and not (old and k == 'poolSize' and v == 17)
        and (sameVersion or keepV[k]) then config.v[k] = v end
    end
    for k, v in pairs(saved.t or {}) do
      if config.t[k] ~= nil and type(v) == type(config.t[k]) and (sameVersion or keepT[k]) then config.t[k] = v end
    end
  end
  diag.log('I', 'main', 'hwTraffic %s loaded%s', config.VERSION, config.modEnabled and '' or ' (switched off)')
  pcall(puppets.removeStaleMaterials)   -- before a level loads the grey stand-ins from the user folder
  pcall(pausetab.register)
  local okS, errS = pcall(initServices)
  if not okS then diag.log('W', 'report', 'reports / stats not started: %s', tostring(errS)) end
  if not config.modEnabled then S.status = 'traffic mod off' end
end

function M.saveConfig(quiet)
  local dv, dt = {}, {}
  local D = M.DEFAULTS or { v = {}, t = {} }
  for k, v in pairs(config.v) do if D.v[k] ~= v then dv[k] = v end end
  for k, v in pairs(config.t) do if D.t[k] ~= v then dt[k] = v end end
  local ok = world.writeJson(world.userPath('config.json'),
    { version = config.VERSION, modEnabled = config.modEnabled, preset = config.preset, v = dv, t = dt })
  if not quiet or not ok then msg(ok and 'settings saved' or 'could not save settings') end
end

-- ------------------------------------------------------------------ the ESC menu "Traffic" tab (pausetab.lua)
-- uiState: everything the three cards show, as plain tables (sent to the Vue cards as JSON).
local UI_SETTINGS = {
  -- key = { table, field, kind, min, max }
  realSlots = { 'v', 'realSlots', 'int', 1, 10 },
  standby = { 'v', 'standby', 'int', 0, 4 },
  poolSize = { 'v', 'poolSize', 'int', 11, 40 },
  puppetRange_m = { 'v', 'puppetRange_m', 'num', 150, 600 },
  puppetCap = { 'v', 'puppetCap', 'int', 10, 300, preset = true },
  impostorCap = { 'v', 'impostorCap', 'int', 0, 5000, preset = true },
  impostorRangeDay_m = { 'v', 'impostorRangeDay_m', 'num', 1000, 10000, preset = true },
  impostorRangeNight_m = { 'v', 'impostorRangeNight_m', 'num', 1000, 10000, preset = true },
  autoEnabled = { 'v', 'autoEnabled', 'bool' },
  autoTargetFrame_ms = { 'v', 'autoTargetFrame_ms', 'num', 6.9, 33.4 },
  matchMaxCost = { 'v', 'matchMaxCost', 'num', 1, 8 },
  debugMode = { 't', 'debugMode', 'bool' },
  showUI = { 't', 'showUI', 'bool' },
  showMap = { 't', 'showMap', 'bool' },
  showOverlays = { 't', 'showOverlays', 'bool' },
  matchCars = { 't', 'matchCars', 'bool' },
  nearTier = { 't', 'nearTier', 'bool' },
  nearCap = { 'v', 'nearCap', 'int', 0, 40, preset = true },
  nearRange_m = { 'v', 'nearRange_m', 'num', 60, 300 },
  ownPool = { 't', 'ownPool', 'bool' },
  autoTakeover = { 't', 'autoTakeover', 'bool' },
  worldTraffic = { 't', 'worldTraffic', 'bool' },
  worldMax = { 'v', 'worldMax', 'int', 0, 10 },
  worldNearHighway = { 'v', 'worldNearHighway', 'int', 0, 10 },
}
M.PLAYER_SETTINGS = UI_SETTINGS
function M.uiState()
  local kinds = {}
  for name, r in pairs(fleet.summary()) do kinds[#kinds + 1] = { name = name, total = r.total, free = r.free } end
  table.sort(kinds, function(a, b) return a.name < b.name end)
  local n = { real = 0, near = 0, puppet = 0, micro = 0 }
  if S.W then
    for _, id in ipairs(S.W.cor.order) do
      for _, c in ipairs(S.W.mic[id].cars) do if n[c.tier] then n[c.tier] = n[c.tier] + 1 end end
    end
  end
  local st = real.stats
  local vals = {}
  for k, d in pairs(UI_SETTINGS) do vals[k] = config[d[1]][d[2]] end
  local missing = {}
  for _, it in ipairs(fleet.items) do if it.err then missing[#missing + 1] = it.variant .. ': ' .. it.err end end
  local imp = require('hwTraffic/impostors').stats
  local v = config.v
  local lods = {
    { name = config.LOD.real, cap = v.realSlots, now = n.real, range = v.candidateRange_m, maxRange = v.candidateRange_m },
    { name = config.LOD.near, cap = config.nearBudget(), now = n.near, range = S.T.nearFarthest or 0,
      maxRange = v.nearRange_m },
    { name = config.LOD.puppet, cap = config.puppetBudget(), now = n.puppet, range = S.T.puppetFarthest or 0,
      maxRange = v.puppetRange_m },
    { name = config.LOD.impostor, cap = config.impostorBudget(), now = imp.drawn or 0, range = imp.range or 0,
      maxRange = imp.maxRange or (S.night and v.impostorRangeNight_m or v.impostorRangeDay_m) },
    { name = config.LOD.micro, now = n.micro, range = v.window_m, maxRange = v.window_m },
    { name = config.LOD.macro, range = v.usAhead_m, maxRange = v.usAhead_m },
  }
  return {
    lods = lods,
    version = config.VERSION, enabled = config.modEnabled and true or false, status = S.status,
    onCorridor = S.onCorridor and true or false, corridor = S.cor and S.cor.name or nil,
    cars = { real = n.real, near = n.near, puppets = n.puppet },
    near = { on = config.t.nearTier and true or false, built = nearbuild.stats.built + nearbuild.stats.cached,
      failed = nearbuild.stats.failed, objects = nearmodels.stats.objects, bad = nearmodels.stats.bad,
      ready = nearmodels.materialsOk },
    lod1 = { on = config.t.lod1FromNear and true or false, built = nearbuild.lod1Stats.built + nearbuild.lod1Stats.cached,
      failed = nearbuild.lod1Stats.failed, shown = nearmodels.stats.farShown or 0 },
    pool = { state = fleet.state, total = #real.pool, kinds = kinds, spawned = fleet.stats.spawned,
      failed = fleet.stats.failed, missing = missing },
    preset = config.preset, presets = { 'Low', 'Medium', 'High' }, values = vals,
    frameMs = S.frameMs or 0, autoScale = config.auto.scale,
    match = { matched = st.matched, sameBody = st.sameBody, noMatch = st.noMatch, forcedMismatch = st.forcedMismatch,
      avgCost = st.matched > 0 and st.matchCost / st.matched or 0, couple = st.couple },
    pauseTab = pausetab.lastErr,
    world = worldtraffic.summary(),
    privacy = M.privacyState(),
  }
end

-- The Traffic card's "Bug reports and stats" part.
function M.privacyState()
  local h = helper.status()
  local job = helperinstall.state()
  return { stats = stats.consent(), helper = { connected = h.connected, version = h.version, queued = h.queued },
    canInstall = helperinstall.available(), install = job and { step = job.step, text = job.text } or nil,
    never = stats.helperPrompt() == 'never', manual = helperinstall.MANUAL, notice = helperinstall.NOTICE }
end

-- uiSet(key, value): one setting from the cards, clamped, saved at once. Also 'enabled' (the master switch, which
-- spawns or deletes our pool), 'preset', 'respawnPool'.
function M.uiSet(key, value)
  if key == 'enabled' then M.setEnabled(value and true or false); return M.uiState() end
  if key == 'preset' then config.applyPreset(tostring(value)); M.saveConfig(true); return M.uiState() end
  if key == 'respawnPool' then M.respawnPool(); return M.uiState() end
  if key == 'stats' then stats.setConsent(value and true or false); return M.uiState() end
  if key == 'installHelper' then helperinstall.start(helper); return M.uiState() end
  if key == 'helperNever' then stats.setHelperPrompt(value and 'never' or nil); return M.uiState() end
  if key == 'report' then report.open(); return M.uiState() end
  local d = UI_SETTINGS[key]
  if not d then return M.uiState() end
  if d[3] == 'bool' then value = value and true or false
  else
    value = tonumber(value)
    if not value then return M.uiState() end
    value = math.max(d[4], math.min(d[5], value))
    if d[3] == 'int' then value = math.floor(value + 0.5) end
  end
  config[d[1]][d[2]] = value
  if d.preset then config.preset = 'Custom' end      -- a preset value changed by hand
  M.saveConfig(true)
  if key == 'poolSize' then fleet.resize() end    -- grow or shrink the pool now
  return M.uiState()
end

-- delete our pool and spawn it again (after a pool size change)
function M.respawnPool()
  M.releaseTraffic()
  fleet.reset()
  pcall(coverStart, 'respawn')
  msg('respawning the traffic pool')
end

-- console helpers
function M.toggleUI()
  local on = not (config.t.debugMode and config.t.showUI)
  config.t.debugMode, config.t.showUI = on or config.t.debugMode, on
end
-- the traffic map in a window of its own (debugmap.lua); turns debug mode on with it
function M.toggleMap()
  local on = not (config.t.debugMode and config.t.showMap)
  config.t.debugMode, config.t.showMap = on or config.t.debugMode, on
end
-- tools that left the debug window in 0.9.3 (console only)
function M.runProbe(id) lazy(); return probes.start(id) end
function M.lineup(dist) return require('hwTraffic/lineup').show(dist) end
function M.lineupClear() return require('hwTraffic/lineup').clear() end
function M.status() return S.status end
local function setTimeOfDay(h)
  pcall(function()
    local tod = core_environment.getTimeOfDay()
    tod.time = ((h - 12) / 24) % 1
    core_environment.setTimeOfDay(tod)
  end)
end

-- top-down GIF capture (capture.lua); console: hwTraffic_main.captureStart() / captureCancel()
function M.captureStart()
  local ok, res = capture.start({ S = S, env = env, setTimeOfDay = setTimeOfDay })
  msg(ok and ('capture ' .. res .. ' started (hwTraffic_main.captureCancel() stops it)') or ('capture: ' .. tostring(res)))
  return ok, res
end
function M.captureCancel() capture.cancel() end

function M.scenario(id)
  if not S.W or not S.onCorridor then return false, 'drive on the corridor first' end
  return scenarios.run(id, { W = S.W, cwId = S.playerCw, s = S.player.s, lane = S.player.lane, onRemove = onRemove,
    setTimeOfDay = function(h)
      pcall(function()
        local tod = core_environment.getTimeOfDay()
        tod.time = ((h - 12) / 24) % 1
        core_environment.setTimeOfDay(tod)
      end)
    end })
end

return M
