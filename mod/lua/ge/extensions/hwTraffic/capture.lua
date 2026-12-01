-- hwTraffic capture: top-down frames of the traffic at one spot for a few times of day, for GIFs
-- (tools/make_gifs.py turns the frames into one GIF per time and a side-by-side comparison).
--
-- Run: Capture tab > "Record times of day". For each time: the model clock and the sky are set, the model is warm
-- started and the micro window refilled, the traffic settles (model time runs faster), then `frames` screenshots are
-- taken every `interval_s` of model time from a camera straight above the road. During the run the player's car is
-- hidden and left out of the model, the real cars are parked (all traffic is puppets), impostors and debug drawing
-- are off, and the debug window is hidden. Everything is put back at the end or on Cancel.
-- Output: settings/hwTraffic/captures/<run>/<slot>/f_000.jpg ... plus manifest.json in <run>/.
local config = require('hwTraffic/config')
local world = require('hwTraffic/world')
local geo = require('hwTraffic/geo')
local model = require('hwTraffic/model')
local micro = require('hwTraffic/micro')
local ground = require('hwTraffic/ground')
local diag = require('hwTraffic/diag')
-- engine globals used only here (BeamNG GE Lua); read through _G so a missing one is just a failed pcall
local G = _G

local M = {}

-- Spots: downtown Bellevue (default) or I-405 at the Totem Lake exit (NE 124th St / Totem Lake Blvd, Kirkland).
-- The camera centres on the nearest northbound off-ramp of the pack within 1.5 km of this point, else on the point itself.
M.SPOTS = {
  -- half way between I-90 and SR-520 (NE 2nd St, downtown Bellevue): the only stretch where the I-405 pack has
  -- both northbound and southbound
  { id = 'bellevue', name = 'Downtown Bellevue (half way I-90 to SR-520)', lat = 47.6075, lon = -122.1880 },
  { id = 'totem', name = 'Totem Lake exit (NE 124th St)', lat = 47.7105, lon = -122.1862 },
  { id = 'here', name = 'Where I am now' },
  { id = 'camera', name = 'Current camera view (position and angle as you press Record)' },
}

M.opts = {
  spot = 'camera',
  slots = {
    { id = '0300', label = '03:00 overnight', hour = 3.0, on = true },
    { id = '0745', label = '07:45 AM peak', hour = 7.75, on = true },
    { id = '1230', label = '12:30 midday', hour = 12.5, on = true },
    { id = '1715', label = '17:15 PM peak', hour = 17.25, on = true },
    { id = '2100', label = '21:00 evening', hour = 21.0, on = false },
  },
  height_m = 220,         -- camera height above the road
  along_m = 0,            -- move the camera along the road from the spot (+ = with traffic)
  settle_s = 90,          -- model seconds of settling after each time change
  settleScale = 4,        -- model time runs this much faster while settling
  frames = 48,
  interval_s = 0.15,      -- model seconds between frames (the GIF plays at 1 / interval_s fps, real speed)
  format = 'jpg',
  dayType = 'weekday',
  puppetCap = 250,        -- puppets allowed during the capture (every car in view is a puppet)
  -- times of day with the sun down are filmed with manual exposure (PostEffectLocalExposureObject: autoExposure off,
  -- manualEV, the photo mode's control; range -20..20, lower = brighter). The first 03:00 frames were black except
  -- the lamps, and an exposure bias (0.3.5) changed nothing. Tune live in the console:
  -- require('hwTraffic/capture').opts.nightManualEV = <value>
  nightManualEV = 2,
  nightFrom = 20.5, nightTo = 6.0,
}

M.state = nil             -- nil | table while running
M.last = nil              -- summary of the last run

local function now() return world.now() end

-- ------------------------------------------------------------------ camera, screenshots, player car
-- the current camera pose (spot 'camera'), or nil
local function cameraPose()
  local ok, p, q = pcall(function() return core_camera.getPosition(), core_camera.getQuat() end)
  if not ok or not p or not q then return nil end
  return { x = p.x, y = p.y, z = p.z, qx = q.x, qy = q.y, qz = q.z, qw = q.w }
end

local function holdCamera(c)
  local ok = pcall(function() core_camera.setPosRot(0, c.x, c.y, c.z, c.qx, c.qy, c.qz, c.qw) end)
  world.api.cameraPosRot = ok and 'ok' or 'missing'
end

-- exposure: manual for night slots, the game's own settings put back at the end
local function exposureObj()
  local ok, o = pcall(function() return scenetree.findObject('PostEffectLocalExposureObject') end)
  return ok and o or nil
end

local function readExposure()
  local o = exposureObj()
  if not o then return nil end
  local ok, auto, ev = pcall(function() return o.autoExposure, o.manualEV end)
  if not ok then return nil end
  return { auto = auto, ev = tonumber(ev) }
end

-- night: manual exposure at ev; else the saved game settings (sv)
local function setExposure(night, ev, sv)
  local o = exposureObj()
  if not o then world.api.exposure = 'missing'; return end
  local ok = pcall(function()
    if night then
      o.autoExposure = false
      o.manualEV = ev
    elseif sv then
      if sv.ev then o.manualEV = sv.ev end
      if sv.auto ~= nil then o.autoExposure = sv.auto end
    end
  end)
  world.api.exposure = ok and 'ok' or 'failed'
end

function M.isNight(hour)
  local o = M.opts
  return hour >= o.nightFrom or hour < o.nightTo
end

local function setCamera(x, y, z, dx, dy)
  -- straight down, top of the image = direction of travel
  local q = quatFromDir(vec3(0, 0, -1), vec3(dx, dy, 0))
  local ok = pcall(function() core_camera.setPosRot(0, x, y, z, q.x, q.y, q.z, q.w) end)
  if not ok then ok = pcall(function() G.setCameraPosRot(x, y, z, q.x, q.y, q.z, q.w) end) end
  world.api.cameraPosRot = ok and 'ok' or 'missing'
  return ok
end

local function freeCamera()
  local ok = pcall(function() G.commands.setFreeCamera() end)
  if not ok then ok = pcall(function() core_camera.setByName(0, 'free') end) end
  pcall(function() core_camera.setFOV(0, 60) end)
  world.api.freeCamera = ok and 'ok' or 'missing'
end

local function gameCamera()
  local ok = pcall(function() G.commands.setGameCamera() end)
  if not ok then pcall(function() core_camera.setByName(0, 'orbit') end) end
end

-- BeamNG 0.40: the game's screenshot module (createScreenshotTracked -> engine createScreenshot2) takes a table
-- with a user-folder-relative filename without extension; the old global createScreenshot(path, fmt) returned
-- without writing a file (first capture test, 2026-12-01). The old call is kept as a fallback for older games.
local function screenshot(path)
  local rel = path:gsub('^/', '')
  local dir = rel:match('^(.*)/[^/]*$')
  if dir then pcall(function() if not FS:directoryExists(dir) then FS:directoryCreate(dir, true) end end) end
  local jpg = M.opts.format == 'jpg'
  local okM, sm = pcall(require, 'screenshot')
  if okM and type(sm) == 'table' and sm.createScreenshotTracked then
    local ok, id = pcall(sm.createScreenshotTracked, { filename = rel, writeJPG = jpg, superSampling = 1 })
    if ok and id and id ~= 0 then world.api.createScreenshot = 'ok (tracked)'; return true end
    world.api.createScreenshot = 'tracked failed: ' .. tostring(id)
  end
  local ok, err = pcall(function() G.createScreenshot(path, M.opts.format) end)
  if ok then world.api.createScreenshot = 'ok (legacy)' else world.api.createScreenshot = tostring(err) end
  return ok
end

M.screenshot = screenshot     -- also used by probe P10

local function fileExists(p)
  local ok, r = pcall(function() return FS:fileExists(p) end)
  return ok and r
end

local function hidePlayer(hide)
  local veh = world.playerVehicle()
  if not veh then return end
  local ok = pcall(function() veh:setHidden(hide) end)
  if not ok then ok = pcall(function() veh:setMeshAlpha(hide and 0 or 1, '', false) end) end
  world.api.hidePlayer = ok and 'ok' or 'missing'
end

-- The parked player car is frozen for the whole run and kept on the road under the camera. It sits up to 14 km
-- from where it was, unbraked, while BeamNG.Earth swaps the terrain blocks under it; left free it rolled off or
-- dropped through a block swap, and the fall unloaded the map (first capture test, 2026-12-01).
local function freezePlayer(on)
  local veh = world.playerVehicle()
  if not veh then return end
  local ok = pcall(function() veh:queueLuaCommand('controller.setFreeze(' .. (on and 1 or 0) .. ')') end)
  world.api.freezePlayer = ok and 'ok' or 'missing'
end

-- where the parked car belongs: on the road beside the lanes under the camera; z from a ray down from just above
-- the expected road height (so a bridge above the road is not hit), or nil while the ground there is not loaded
local function parkPose(cw, s)
  local x, y, z, dx, dy = geo.sample(cw.line, s, micro.laneLat(cw, -1, s) + 1.5)
  local g = world.groundZ(x, y, ground.at(cw, s) or z)
  return x, y, g, dx, dy
end

local function placePlayer(veh, x, y, g, dx, dy)
  pcall(function()
    local q = quatFromDir(vec3(dx, dy, 0), vec3(0, 0, 1))
    veh:setPositionRotation(x, y, g + 0.5, q.x, q.y, q.z, q.w)
  end)
end

-- per frame: put the car back if it has moved (rolled, fell, or the ground under it changed), and re-send the
-- freeze every second (a BeamNG.Earth drop hold or a vehicle reset can let it go)
function M.holdPlayer(st)
  local veh = world.playerVehicle()
  if not veh then return end
  local x, y, g, dx, dy = parkPose(st.cw, st.s)
  local okP, p = pcall(function() return veh:getPosition() end)
  if g and okP and p then
    local off = math.sqrt((p.x - x) ^ 2 + (p.y - y) ^ 2)
    if off > 2 or math.abs(p.z - (g + 0.5)) > 1.5 then
      placePlayer(veh, x, y, g, dx, dy)
      st.replaced = (st.replaced or 0) + 1
      st.freezeAt = nil
      if st.replaced <= 5 or st.replaced % 50 == 0 then
        diag.log('W', 'capture', 'player car had moved %.1f m (z %.1f, ground %.1f): put back and frozen (%d)', off,
          p.z, g, st.replaced)
      end
    end
  end
  if not st.freezeAt or now() >= st.freezeAt then
    freezePlayer(true)
    st.freezeAt = now() + 1
  end
end

-- ------------------------------------------------------------------ where
-- returns cw, s (camera centre, model s along that carriageway) or nil, why
function M.findSpot(S)
  local cor = S.cor
  if not cor then return nil, 'no corridor loaded' end
  local spot
  for _, sp in ipairs(M.SPOTS) do if sp.id == M.opts.spot then spot = sp end end
  local px, py
  if spot and spot.lat then
    px, py = world.toGame(spot.lat, spot.lon, 0)
    if not px then return nil, 'BeamNG.Earth is not ready (cannot place the capture spot); use "Where I am now"' end
  elseif spot and spot.id == 'camera' then
    local c = cameraPose()
    if not c then return nil, 'cannot read the camera position' end
    px, py = c.x, c.y
  else
    local veh = world.playerVehicle()
    if not veh then return nil, 'no player vehicle' end
    local p = veh:getPosition()
    px, py = p.x, p.y
  end
  -- northbound first (the first carriageway of an I-405 pack), the nearest line otherwise
  local best, bestS, bestD
  for k, id in ipairs(cor.order) do
    local cw = cor.cways[id]
    local s, lat = geo.project(cw.line, px, py)
    if s then
      local d = math.abs(lat) + (k == 1 and 0 or 30)
      if not bestD or d < bestD then best, bestS, bestD = cw, s, d end
    end
  end
  if not best or bestD > 1500 then return nil, 'the spot is not on the loaded corridor' end
  if spot and spot.lat then
    local rs, rd
    for _, r in ipairs(best.ramps) do
      local d = math.abs(r.s - bestS)
      if r.kind == 'off' and d < 1500 and (not rd or d < rd) then rs, rd = r.s, d end
    end
    if rs then bestS = rs - 80 end              -- the gore a little before the ramp start, so the exit lane shows
  end
  bestS = math.max(50, math.min(best.line.length - 50, bestS + M.opts.along_m))
  return best, bestS
end

-- ------------------------------------------------------------------ run
local function slotsOn()
  local out = {}
  for _, s in ipairs(M.opts.slots) do if s.on then out[#out + 1] = s end end
  return out
end

function M.running() return M.state ~= nil end

-- ctx: { S, env, onRemove, setTimeOfDay(h), releaseReal() }
function M.start(ctx)
  if M.state then return false, 'already running' end
  local S = ctx.S
  if not S.W then return false, 'no corridor loaded' end
  local camPose = M.opts.spot == 'camera' and cameraPose() or nil
  local cw, s = M.findSpot(S)
  if not cw then return false, s end
  local slots = slotsOn()
  if #slots == 0 then return false, 'no times of day ticked' end
  local run = os.date('%Y%m%d_%H%M%S')
  local st = {
    ctx = ctx, cw = cw, s = s, slots = slots, k = 0, phase = 'move', t0 = now(), run = run,
    dir = world.userPath('captures/' .. run .. '/'), shots = 0, missing = 0, results = {},
    saved = { showUI = config.t.showUI, showOverlays = config.t.showOverlays, isolate = config.t.isolate,
      timeScale = config.v.timeScale, puppetCap = config.v.puppetCap, autoEnabled = config.v.autoEnabled,
      hour0 = S.W.hour0, t = S.W.t, dayType = S.W.dayType, tod = world.todHour(),
      exposure = readExposure() },
    camPose = camPose,
  }
  M.state = st
  S.capture = true                                -- main: player left out of the model, no real cars
  if ctx.releaseReal then ctx.releaseReal() end
  config.t.showUI, config.t.showOverlays, config.t.isolate = false, false, 'puppets'
  config.v.puppetCap, config.v.autoEnabled = M.opts.puppetCap, false
  config.auto.scale = 1
  -- park the (hidden, frozen) player car on the road under the camera so the terrain and the model stay loaded
  -- there; until the ground there is loaded it goes to the profile or line height, then holdPlayer sets it down
  local x, y, g, dx, dy = parkPose(cw, s)
  local veh = world.playerVehicle()
  if veh then
    if not g then
      local _, _, z = geo.sample(cw.line, s, 0)
      g = ground.at(cw, s) or z
    end
    placePlayer(veh, x, y, g, dx, dy)
  end
  freezePlayer(true)
  st.freezeAt = now() + 1
  hidePlayer(true)
  freeCamera()
  diag.log('I', 'capture', 'run %s: %d times of day at %s s %.0f, %d frames each', run, #slots, cw.id, s, M.opts.frames)
  diag.event('capture', { run = run, cw = cw.id, s = s, slots = #slots })
  return true, run
end

local function restore(why)
  local st = M.state
  if not st then return end
  local S, ctx = st.ctx.S, st.ctx
  local sv = st.saved
  config.t.showUI, config.t.showOverlays, config.t.isolate = sv.showUI, sv.showOverlays, sv.isolate
  config.v.timeScale, config.v.puppetCap, config.v.autoEnabled = sv.timeScale, sv.puppetCap, sv.autoEnabled
  if S.W then
    S.W.hour0 = sv.tod - S.W.t / 3600
    S.W.dayType = sv.dayType
    for _, id in ipairs(S.W.cor.order) do model.clearWindow(S.W, id, ctx.env) end
    model.warmStart(S.W, config.v.warmStart_h, true)
  end
  if ctx.setTimeOfDay then ctx.setTimeOfDay(sv.tod) end
  if sv.exposure then setExposure(false, nil, sv.exposure) end
  hidePlayer(false)
  freezePlayer(false)
  gameCamera()
  S.capture = false
  local manifest = { run = st.run, version = config.VERSION, corridor = S.cor and S.cor.name, carriageway = st.cw.id,
    s = st.s, height_m = M.opts.height_m, frames = M.opts.frames, interval_s = M.opts.interval_s,
    fps = 1 / M.opts.interval_s, format = M.opts.format, dayType = M.opts.dayType, spot = M.opts.spot,
    finished = why, slots = st.results }
  world.writeJson(st.dir .. 'manifest.json', manifest)
  M.last = { run = st.run, dir = st.dir, why = why, shots = st.shots, missing = st.missing, slots = #st.results }
  diag.log('I', 'capture', 'run %s %s: %d frames written to %s', st.run, why, st.shots, st.dir)
  M.state = nil
end

function M.cancel() restore('cancelled') end

-- traffic numbers for the label: cars in the camera's view per carriageway and their mean speed, macro flow
local function stats(S, st)
  local out = {}
  local half = M.opts.height_m * math.tan(math.rad(30)) * 1.8
  for _, id in ipairs(S.W.cor.order) do
    local ms = S.W.mic[id]
    local cw = S.W.cor.cways[id]
    local cx, cy = geo.sample(st.cw.line, st.s, 0)
    local n, sv = 0, 0
    for _, c in ipairs(ms.cars) do
      if not c.pinned then
        local x, y = micro.pose(ms, c, 1)
        if math.abs(x - cx) < half and math.abs(y - cy) < half then n = n + 1; sv = sv + c.v end
      end
    end
    local sP = geo.project(cw.line, cx, cy)
    local mac = S.W.mac[id]
    local i = sP and math.max(1, math.min(cw.cells.n, math.floor(sP / cw.cells.len) + 1))
    out[#out + 1] = { cw = id, inView = n, meanKmh = n > 0 and sv / n * 3.6 or nil,
      flowVph = i and mac.q and mac.q[i] and mac.q[i] * 3600 or nil,
      density = i and mac.k and mac.k[i] and mac.k[i] * 1000 or nil }
  end
  return out
end

-- per frame from main (after the model update)
function M.update(S)
  local st = M.state
  if not st then return end
  local o = M.opts
  local cw = st.cw
  -- hold the camera straight above the spot
  local x, y, z, dx, dy = geo.sample(cw.line, st.s, 0)
  local g = ground.at(cw, st.s) or z
  if st.camPose then holdCamera(st.camPose) else setCamera(x, y, g + o.height_m, dx, dy) end
  M.holdPlayer(st)
  local ctx = st.ctx
  if st.phase == 'move' then
    if now() - st.t0 > 1.0 then st.phase = 'prep' end
  elseif st.phase == 'prep' then
    st.k = st.k + 1
    local slot = st.slots[st.k]
    if not slot then restore('done'); return end
    st.slot = slot
    local W = S.W
    W.hour0 = slot.hour - W.t / 3600
    W.dayType = o.dayType
    -- a fresh traffic load for the new time: window dropped, then an empty road warm-started to this time (the
    -- old state carried a jam into the next time: SB backed up at 03:00 in the first GIFs)
    for _, id in ipairs(W.cor.order) do model.clearWindow(W, id, ctx.env) end
    model.warmStart(W, config.v.warmStart_h, true)
    if ctx.setTimeOfDay then ctx.setTimeOfDay(slot.hour) end
    setExposure(M.isNight(slot.hour), o.nightManualEV, st.saved.exposure)
    config.v.timeScale = o.settleScale
    st.phase, st.tSettle = 'settle', W.t
    diag.log('I', 'capture', '%s: settling', slot.label)
  elseif st.phase == 'settle' then
    if S.W.t - st.tSettle >= o.settle_s then
      config.v.timeScale = 1
      -- the model clock moved on while settling: put it back to the slot's time for the frames
      S.W.hour0 = st.slot.hour - S.W.t / 3600
      if ctx.setTimeOfDay then ctx.setTimeOfDay(st.slot.hour) end
      st.phase, st.n, st.nextT, st.slotDir = 'capture', 0, S.W.t, st.dir .. st.slot.id .. '/'
      st.result = { id = st.slot.id, label = st.slot.label, hour = st.slot.hour, dir = st.slot.id, frames = 0,
        stats = stats(S, st) }
      st.results[#st.results + 1] = st.result
    end
  elseif st.phase == 'capture' then
    if S.W.t >= st.nextT then
      local path = st.slotDir .. string.format('f_%03d', st.n)
      if screenshot(path) then st.shots = st.shots + 1 end
      st.n = st.n + 1
      st.result.frames = st.n
      st.nextT = st.nextT + o.interval_s
      if st.n == 3 then st.checkAt = now() + 1.5 end
      if st.n >= o.frames then
        st.result.statsEnd = stats(S, st)
        st.phase = 'prep'
      end
    end
    if st.checkAt and now() > st.checkAt then
      st.checkAt = nil
      local f = st.slotDir .. 'f_000.' .. o.format
      if not fileExists(f) and not fileExists(f:sub(2)) then
        st.missing = st.missing + 1
        diag.log('W', 'capture', 'no screenshot file at %s yet: check settings/hwTraffic/captures and screenshots/', f)
      end
    end
  end
end

-- progress for the debug window and the status line
function M.progress()
  local st = M.state
  if not st then return nil end
  local slot = st.slot and st.slot.label or '-'
  if st.phase == 'settle' then
    return string.format('%d/%d %s: settling %.0f / %.0f s', st.k, #st.slots, slot, st.ctx.S.W.t - st.tSettle, M.opts.settle_s)
  elseif st.phase == 'capture' then
    return string.format('%d/%d %s: frame %d / %d', st.k, #st.slots, slot, st.n, M.opts.frames)
  end
  return st.phase
end

return M
