-- hwTraffic puppets: model cars drawn as static meshes (TSStatic, no physics, no collision). The meshes are
-- lookalikes of the game's stock traffic cars, several variants per body type (shapes.lua, tools/make_meshes.py);
-- each car keeps its variant (cars.variantFor) and the mesh is stretched along its length to the car's exact
-- length. A pool of objects per mesh file is created on demand and reused; a puppet is moved with setPosRot only
-- when it moved more than about a pixel on screen. Paint colour goes through the material's instance colour. Brake lights and indicators are drawn
-- with the debug drawer (v1; real light meshes later). Pattern from BeamNG.Earth trafficvisuals.lua (MIT).
local config = require('hwTraffic/config')
local cars = require('hwTraffic/cars')
local world = require('hwTraffic/world')
local ground = require('hwTraffic/ground')
local shapes = require('hwTraffic/shapes')
local diag = require('hwTraffic/diag')
local fade = require('hwTraffic/fade')
local guard = require('hwTraffic/contactguard')

local M = {}

M.GROUP = 'hwTrafficPuppets'
M.SHAPE_DIR = '/art/shapes/hwTraffic/'
M.MATERIALS = '/art/shapes/hwTraffic/main.materials.json'

M.pool = {}           -- shape file -> array of { id, hidden, car, shape, x, y, z, ... }
M.byCar = {}          -- car -> item
M.ghosts = {}         -- item -> car: objects fading out after their car left LOD 1 (fade.lua)
M.stats = { objects = 0, shown = 0, moved = 0, skipped = 0, created = 0, createMs = 0 }

local materialsLoaded = false
M.matInfo = { staleRemoved = false, loaded = false, fixed = 0, missing = 0, err = nil }

local function vecStr(t) local o = {} for i, x in ipairs(t) do o[i] = string.format('%g', x) end return table.concat(o, ' ') end

-- When the game imports one of our .dae files without finding our materials, it writes grey stand-ins for all of them
-- to <user folder>/art/shapes/hwTraffic/main.materials.json. That file shadows ours (same path) on every later start:
-- white cars, no glass, no lamps (0.7.0-test). Ours always has instanceDiffuse on hwt_body; the stand-ins never do.
function M.removeStaleMaterials()
  local cur = world.readJson(M.MATERIALS)
  local body = type(cur) == 'table' and cur.hwt_body
  local st = body and type(body.Stages) == 'table' and body.Stages[1]
  if st and st.instanceDiffuse then return false end
  if not cur then return false end
  local ok = FS and pcall(function() return FS:removeFile(M.MATERIALS) end)
  diag.log(ok and 'W' or 'E', 'puppets', '%s', ok and ('removed the grey stand-in materials the game wrote to ' .. M.MATERIALS)
    or ('grey stand-in materials at ' .. M.MATERIALS .. ' in the user folder: delete that file'))
  if ok then M.matInfo.staleRemoved = true end
  return ok and true or false
end

-- Puts our values onto the hwt_* Material objects, whoever registered them (repairs the stand-ins already loaded).
local function applyMaterials()
  local fixed, missing = 0, 0
  for name, d in pairs(shapes.MATERIALS or {}) do
    local mat = scenetree.findObject(name)
    if mat then
      local ok = pcall(function()
        mat:setField('baseColorFactor', 0, vecStr(d.baseColorFactor))
        mat:setField('metallicFactor', 0, string.format('%g', d.metallicFactor))
        mat:setField('roughnessFactor', 0, string.format('%g', d.roughnessFactor))
        mat:setField('instanceDiffuse', 0, d.instanceDiffuse and '1' or '0')
        mat:setField('emissiveFactor', 0, d.emissiveFactor and vecStr(d.emissiveFactor) or '0 0 0')
        if mat.flush then mat:flush() end
        if mat.reload then mat:reload() end
      end)
      if ok then fixed = fixed + 1 end
    else
      missing = missing + 1
    end
  end
  return fixed, missing
end

-- Registers our materials before any puppet shape loads (called on mission start and before the first puppet).
function M.loadMaterials()
  if materialsLoaded then return end
  materialsLoaded = true
  local mi = M.matInfo
  mi.staleRemoved = M.removeStaleMaterials() or mi.staleRemoved
  if loadJsonMaterialsFile then
    local ok, err = pcall(loadJsonMaterialsFile, M.MATERIALS)
    mi.loaded = ok
    if not ok then mi.err = tostring(err) end
  else
    mi.err = 'loadJsonMaterialsFile missing'
  end
  mi.fixed, mi.missing = applyMaterials()
  diag.log(mi.missing > 0 and 'W' or 'I', 'puppets', 'materials: json %s%s, %d set, %d not registered%s',
    mi.loaded and 'loaded' or 'not loaded', mi.err and (' (' .. mi.err .. ')') or '', mi.fixed, mi.missing,
    mi.staleRemoved and ', grey stand-in file removed' or '')
end

-- A new mission: register again (the game drops materials with the level).
function M.resetMaterials() materialsLoaded = false end

local function group()
  local g = scenetree.findObject(M.GROUP)
  if g then return g end
  M.loadMaterials()
  g = createObject('SimGroup')
  g.canSave = false
  g:registerObject(M.GROUP)
  scenetree.MissionGroup:addObject(g)
  return g
end

-- the mesh file for a variant: <name>.dae (one detail level) or <name>_lod.dae (near + far level, config switch)
function M.shapeFile(variant, lod)
  if lod == nil then lod = config.t.puppetLodShapes end
  return M.SHAPE_DIR .. variant.name .. (lod and '_lod' or '') .. '.dae'
end

function M.variantOf(car)
  if not car.variant then car.variant = cars.variantFor(car) end
  return car.variant
end

-- stretch along the length only (a few per cent: the car's own length vs the variant's)
local function setLengthScale(o, it, sy)
  if math.abs((it.sy or 1) - sy) < 0.005 then return end
  pcall(function() o:setScale(vec3(1, sy, 1)) end)
  it.sy = sy
end

local function newObject(shape)
  local t = hptimer and hptimer()
  local o = createObject('TSStatic')
  o:setField('shapeName', 0, shape)
  o:setField('collisionType', 0, 'None')
  o:setField('decalType', 0, 'None')
  o:setField('castShadows', 0, 'true')
  o.useInstanceRenderData, o.canSave = true, false
  o:setField('instanceColor', 0, '1 1 1 1')
  o:setHidden(true)
  o:registerObject('')
  group():addObject(o)
  M.stats.created = M.stats.created + 1
  if t then M.stats.createMs = M.stats.createMs + t:stop() end
  return { id = o:getID(), hidden = true, shape = shape }
end

-- Owner 2026-12-03 "huge lag spikes when first loading in a highway": the first frame of a corridor made every
-- LOD 1 object at once (about 60). New objects are made newObjectsPerFrame a frame (M.newLeft, set in update); a car
-- with none yet is drawn from the next frames on. Free objects of the pool are always taken.
M.newLeft = math.huge
local function acquire(shape)
  local p = M.pool[shape]
  if not p then p = {}; M.pool[shape] = p end
  for _, it in ipairs(p) do if not it.car then return it end end
  if M.newLeft <= 0 then M.stats.deferred = (M.stats.deferred or 0) + 1; return nil end
  M.newLeft = M.newLeft - 1
  local it = newObject(shape)
  p[#p + 1] = it
  M.stats.objects = M.stats.objects + 1
  return it
end

-- Behind the pool's loading screen (main.lua): one free object of shape made now, so the engine loads the shape
-- file there and not on the first frame a car is drawn with it (100-440 ms for a new LOD 0 / LOD 1 model in the
-- harness runs of 2026-12-03). Kept in the pool for the first car that needs it. true when one was made.
function M.prewarm(shape)
  local p = M.pool[shape]
  if p and #p > 0 then return false end
  if not p then p = {}; M.pool[shape] = p end
  local ok, it = pcall(newObject, shape)
  if not ok then
    diag.log('W', 'puppets', 'creating a %s object failed: %s', shape, tostring(it))
    return false
  end
  p[#p + 1] = it
  M.stats.objects = M.stats.objects + 1
  return true
end

local function hideNow(it)
  local o = scenetree.findObjectById(it.id)
  if o and not it.hidden then o:setHidden(true) end
  if o and it.faded then fade.apply(o, it, 1) end
  fade.unshown(it.car, it)
  it.hidden, it.car, it.x, it.a, it.fadeDir, it.ghost = true, nil, nil, nil, nil, nil
end

-- the car's object fades out where the car is, and is free again once invisible
local function letGo(car, it)
  if M.byCar[car] == it then M.byCar[car] = nil end
  fade.unshown(car, it)
  if it.hidden or not fade.on() then hideNow(it); return end
  fade.start(it, -1)
  it.ghost = true
  M.ghosts[it] = car
end

-- A car that gives way (tiers, last resort): hidden at once, no ghost
function M.hideCar(car)
  local it = M.byCar[car]
  if it then M.byCar[car] = nil; hideNow(it) end
  for g, gc in pairs(M.ghosts) do if gc == car then M.ghosts[g] = nil; hideNow(g) end end
end

function M.release(car)
  local it = M.byCar[car]
  if it then letGo(car, it) end
end

-- lamp colours (shared, never changed: world.drawSphere copies them; 0.8.1 made a table per lamp per frame)
local LAMP_BRAKE, LAMP_TAIL, LAMP_AMBER, LAMP_HEAD = { 1, 0.05, 0.02, 1 }, { 0.6, 0.02, 0.02, 0.9 }, { 1, 0.55, 0.0, 1 },
  { 1, 0.95, 0.8, 1 }

M.BLINK_S = 0.75

-- Lamps drawn with the debug drawer (puppets and LOD 0 models): brake (decelerating > 1 m/s2), indicators while
-- changing lane, head and tail lights at night. x, y, z = centre on the ground, dx, dy = direction of travel.
function M.drawLights(car, x, y, z, dx, dy, len, width, tailZ, headZ, night, frameT)
  local rx, ry = dy, -dx                      -- right of travel
  local half, back = width * 0.38, len * 0.5 + 0.05
  local bx, by = x - dx * back, y - dy * back
  local h = z + tailZ + 0.06
  local braking = (car.acc or 0) < -1.0
  if braking or night then
    local c = braking and LAMP_BRAKE or LAMP_TAIL
    world.drawSphere(bx + rx * half, by + ry * half, h, 0.09, c)
    world.drawSphere(bx - rx * half, by - ry * half, h, 0.09, c)
  end
  -- blink by the clock, not the frame count (40 frames was 0.3 s at 120 fps, 1.3 s at 30); M.BLINK_S a cycle
  if car.lcT and (world.now() % M.BLINK_S) < M.BLINK_S / 2 then
    local side = car.lcDir or 1
    local fx2, fy2 = x + dx * back, y + dy * back
    local amber = LAMP_AMBER
    world.drawSphere(bx + rx * half * side * 1.1, by + ry * half * side * 1.1, h, 0.08, amber)
    world.drawSphere(fx2 + rx * half * side * 1.1, fy2 + ry * half * side * 1.1, z + headZ + 0.06, 0.08, amber)
  end
  if night then
    local fx2, fy2 = x + dx * back, y + dy * back
    local wc = LAMP_HEAD
    world.drawSphere(fx2 + rx * half, fy2 + ry * half, z + headZ + 0.06, 0.1, wc)
    world.drawSphere(fx2 - rx * half, fy2 - ry * half, z + headZ + 0.06, 0.1, wc)
  end
end

-- set = { [car] = true } from tiers.updatePuppets (plus forced ones); poseOf(car) -> x, y, z, dx, dy (centre)
-- cam for the pixel-skip rule
local function drawOne(it, car, vr, poseOf, cam, flip, frameT, cwOf, dt, v)
  local x, y, z, dx, dy, sC = poseOf(car)
  local frozen = not x
  if not x then
    if not it.x then return false end
    x, y, z, dx, dy = it.x, it.y, it.z, it.dx, it.dy      -- a ghost whose car is gone: fades where it was
  else
    -- ground: the road profile under the car (ground.lua) plus a small per-car correction refreshed now and
    -- then (round robin by id). Never a free ray from high up: that found overpasses and gantries.
    local refresh = frameT and (car.id + frameT) % 20 == 0
    z = ground.carZ(cwOf and cwOf(car), car, x, y, z, refresh, nil, sC)
  end
  local o = scenetree.findObjectById(it.id)
  if not o then return false end
  -- the last line (contactguard.lua): never drawn where the player is or is about to be this frame; hidden for the
  -- frame, drawn again once clear
  -- the car's drawn velocity (lane changes too); a ghost frozen where its car was stands still
  local cvx, cvy = 0, 0
  if not frozen then
    if it.x and dt and dt > 1e-3 and not it.hidden then cvx, cvy = (x - it.x) / dt, (y - it.y) / dt
    else cvx, cvy = dx * (car.v or 0), dy * (car.v or 0) end
    if cvx * cvx + cvy * cvy > 90 * 90 then cvx, cvy = dx * (car.v or 0), dy * (car.v or 0) end
  end
  if guard.hits(x, y, z, dx, dy, car.len or vr.len, vr.width or car.width or 1.9, cvx, cvy) then
    -- a ghost (fading out) he meets is gone for good: it would come back half see-through on top of its soft body
    if it.ghost then
      if not it.hidden then o:setHidden(true); it.hidden = true end
      it.a = 0
    end
    if not it.hidden then o:setHidden(true); it.hidden = true end
    guard.stats.hidden = guard.stats.hidden + 1
    car.guardedAt = world.now()
    return false
  end
  local a = fade.step(it, dt)
  local fading = it.fadeDir ~= nil or a < 1 or it.faded or fade.hold ~= nil or (it.ia or 1) < 1
  if it.hidden then o:setHidden(false); it.hidden = false end
  setLengthScale(o, it, (car.len or vr.len) / vr.len)
  local moved = true
  if it.x and cam and not fading then
    local d = math.sqrt((x - cam.x) ^ 2 + (y - cam.y) ^ 2 + (z - cam.z) ^ 2)
    local m = math.sqrt((x - it.x) ^ 2 + (y - it.y) ^ 2 + (z - it.z) ^ 2) + 2 * math.abs(dx - it.dx) + 2 * math.abs(dy - it.dy)
    moved = m * v.screenPxPerRad / math.max(d, 1) >= v.puppetPixelSkip
  end
  if moved then
    local fx, fy = dx, dy
    if flip then fx, fy = -dx, -dy end
    local q = quatFromDir(vec3(fx, fy, 0), vec3(0, 0, 1))
    o:setPosRot(x, y, z, q.x, q.y, q.z, q.w)
    it.x, it.y, it.z, it.dx, it.dy = x, y, z, dx, dy
    if fading then fade.apply(o, it, a, x, y, z, cam) end
    local ia = fade.instanceAlpha(a)
    if it.color ~= car.color or it.ia ~= ia then
      local c = car.color or { 1, 1, 1 }
      o:setField('instanceColor', 0, string.format('%.3f %.3f %.3f %.2f', c[1], c[2], c[3], ia))
      it.color, it.ia = car.color, ia
    end
    o:updateInstanceRenderData()
    M.stats.moved = M.stats.moved + 1
  else
    M.stats.skipped = M.stats.skipped + 1
  end
  if not it.ghost then car.zDraw = z; fade.shown(car, it) end
  return true, x, y, z, dx, dy
end

-- set = { [car] = true } from tiers.updatePuppets (plus forced ones); poseOf(car) -> x, y, z, dx, dy (centre)
-- cam for the pixel-skip rule

-- owner 2026-12-04: "load roads outward from the player, nearest first, so traffic doesn't snap in all at once".
-- New objects are made newObjectsPerFrame a frame: the set is walked nearest the camera first (car.camD from
-- tiers.updatePuppets), so the cars next to the player get theirs first. Reused array, no garbage.
local nearestBuf = {}
local function byCamD(a, b) return (a.camD or 1e9) < (b.camD or 1e9) end
local function nearestFirst(set)
  local n = 0
  for car in pairs(set) do n = n + 1; nearestBuf[n] = car end
  for i = n + 1, #nearestBuf do nearestBuf[i] = nil end
  table.sort(nearestBuf, byCamD)
  return nearestBuf, n
end

function M.update(set, poseOf, cam, night, frameT, cwOf)
  local v = config.v
  local shown = 0
  local now = world.now()
  local dt = math.max(0, math.min(0.25, now - (M.lastNow or now)))
  M.lastNow = now
  M.newLeft = v.newObjectsPerFrame or math.huge
  -- release cars no longer in the set (or now real)
  for car, it in pairs(M.byCar) do
    if not set[car] or car.tier == 'real' or car.removed then letGo(car, it) end
  end
  local flip = config.t.puppetFlip
  local order, nOrder = nearestFirst(set)
  for oi = 1, nOrder do
    local car = order[oi]
    if car.tier ~= 'real' and not car.removed then
      local vr = M.variantOf(car)
      local shape = M.shapeFile(vr)
      local it = M.byCar[car]
      if it and it.shape ~= shape then letGo(car, it); it = nil end   -- LOD switch flipped
      if not it then
        for g, gc in pairs(M.ghosts) do
          if gc == car and g.shape == shape then M.ghosts[g] = nil; g.ghost = nil; it = g; break end
        end
        it = it or acquire(shape)
        if it then
          it.car = car
          M.byCar[car] = it
          if car.fadeSkip or not fade.staticOn() then it.a, it.fadeDir = 1, nil else fade.start(it, 1) end
        end
      end
      if it then car.fadeSkip = nil end
      local ok, x, y, z, dx, dy
      if it then ok, x, y, z, dx, dy = drawOne(it, car, vr, poseOf, cam, flip, frameT, cwOf, dt, v) end
      if ok then
        shown = shown + 1
        if config.t.puppetLights then
          M.drawLights(car, x, y, z, dx, dy, car.len or vr.len, car.width or vr.width, vr.tailZ, vr.headZ, night, frameT)
        end
      end
    end
  end
  for it, car in pairs(M.ghosts) do
    if not fade.staticOn() and fade.covered(car, it) then M.ghosts[it] = nil; hideNow(it)
    else
      drawOne(it, car, car.variant or M.variantOf(car), poseOf, cam, flip, frameT, cwOf, dt, v)
      if (it.a or 0) <= 0 then M.ghosts[it] = nil; hideNow(it) end
    end
  end
  M.stats.shown = shown
end

-- A corridor unloaded (a teleport, a soft load of another road): every object hidden and free again, kept for the
-- next corridor. Deleting them made the new corridor create them all again, 5-13 ms each, 8 a frame: 70-150 ms frames
-- for half a second after every load (harness first-load 2026-12-03). clear() deletes them (mod off, level unload).
function M.hideAll()
  for _, p in pairs(M.pool) do
    for _, it in ipairs(p) do hideNow(it) end
  end
  M.byCar, M.ghosts = {}, {}
end

function M.clear()
  for _, p in pairs(M.pool) do
    for _, it in ipairs(p) do
      local o = scenetree.findObjectById(it.id)
      if o then o:delete() end
    end
  end
  M.pool, M.byCar, M.ghosts = {}, {}, {}
  M.stats.objects = 0
  local g = scenetree.findObject(M.GROUP)
  if g then g:delete() end
end

function M.count() return M.stats.shown, M.stats.objects end

return M
