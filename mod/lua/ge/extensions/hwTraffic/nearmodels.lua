-- hwTraffic nearmodels: LOD 0 (0.8). The cars between the soft-body cars and LOD 1 are drawn with the game's own
-- simplified traffic models: the meshes of the stock simple_traffic vehicle (traffic_<body>.dae), the very model the
-- soft-body cars of our pool use (Aidan, 2026-12-02: "soft body" = the traffic models). Static meshes (TSStatic: no
-- physics, no collision) moved along the rails by our model, like the puppets. The files are made from the player's
-- own install at runtime (nearbuild.lua); nothing of the game's ships with the mod.
--   look     each model car gets one of the simplified configs our pool has for its look and keeps it: the one
--            with the most free pool cars per LOD 0 car already showing it (ties by the car's id), so the swap
--            finds its exact soft body more often; a car close to its swap whose config has no free pool car is
--            given one that has, but only while it is out of view (M.relook); a car demoted from soft body shows
--            the config of the pool car it was (main's onBound). The model file is that config trimmed to its own parts (nearbuild.lua, in the user
--            folder); the swap then prefers the pool car of that exact config (match.lua, matchNearBonus), so LOD 0
--            and the soft body are the same model, and the paint is the car's own colour on both (the paint thread
--            recolours the soft body to the LOD colour at bind)
--   size     each model file's box is measured once from the engine (getObjBox); the car is drawn centred on its
--            model position with the wheels on the road profile (ground.lua), stretched along its length to the
--            model car's length (a few per cent)
--   safety   no LOD 0 object is created before a simple_traffic vehicle of our pool exists: the game then has the
--            model's materials, so it never writes grey stand-in materials for them into the user folder (what
--            happened to our own puppet files in 0.7.0). A file that does not load or measures empty is marked bad
--            and its cars stay LOD 1.
-- UNVERIFIED in game (probe P11): a vehicle .dae loads as a TSStatic; getObjBox; vehicles face -Y (config.t.nearFlip);
-- instanceColor paints the colour-palette body material.
local config = require('hwTraffic/config')
local ground = require('hwTraffic/ground')
local diag = require('hwTraffic/diag')
local puppets = require('hwTraffic/puppets')
local nearbuild = require('hwTraffic/nearbuild')
local fade = require('hwTraffic/fade')
local guard = require('hwTraffic/contactguard')
local world = require('hwTraffic/world')

local M = {}

M.GROUP = 'hwTrafficNear'
M.pool = {}           -- shape file -> array of { id, hidden, car, shape, ... } (LOD 0 and LOD 1 files alike)
M.shapes = {}         -- shape file -> { ok, cx, cy, minZ, len, width, height, err }
M.stats = { objects = 0, shown = 0, farShown = 0, moved = 0, skipped = 0, created = 0, createMs = 0, bad = 0 }
M.materialsOk = false -- a simple_traffic vehicle of ours exists (its materials are registered)

-- ------------------------------------------------------------------ looks (pure)
-- The simplified configs our pool really has, per look (variant name): only those can stand in at the swap, so only
-- those are drawn. Rebuilt when the pool changes (main passes real.pool every frame via checkMaterials).
M.byVariant = {}
local poolSig
local function indexPool(pool)
  local sig = #pool
  for _, e in ipairs(pool) do if e.nearShape then sig = sig .. e.nearShape end end
  if sig == poolSig then return end
  poolSig = sig
  local by, seen = {}, {}
  for _, e in ipairs(pool) do
    local vn = e.planned or (e.variant and e.variant.name)
    local shape = e.config and e.model == config.SIMPLE_MODEL and e.nearShape
    if vn and shape then
      local key = vn .. '|' .. e.config
      if not seen[key] then
        seen[key] = true
        by[vn] = by[vn] or {}
        table.insert(by[vn], { config = e.config, shape = shape, model = e.model })
      end
    end
  end
  for _, l in pairs(by) do table.sort(l, function(a, b) return a.config < b.config end) end
  M.byVariant = by
end
M.indexPool = indexPool
function M.resetKinds() poolSig, M.byVariant = nil, {} end

-- Free pool cars per config (parked or on standby: what a swap can take now) and LOD 0 cars showing each config.
M.free, M.claims = {}, {}
M.stats.relooks = 0
function M.countFree(pool)
  local f = {}
  for _, e in ipairs(pool or {}) do
    if e.config and (e.state == 'parked' or e.state == 'standby') then f[e.config] = (f[e.config] or 0) + 1 end
  end
  M.free = f
end
function M.countClaims(set)
  local c = {}
  for car in pairs(set or {}) do
    local n = car.near
    if n then c[n.config] = (c[n.config] or 0) + 1 end
  end
  M.claims = c
end

-- The best config of list l for a car: the most free pool cars per LOD 0 car already showing it; ties by the car's
-- id (golden-ratio hash: no draw from the model's RNG). skip = a config not to take (the one it has).
local function best(l, car, skip, needFree)
  local h = ((car.id or 0) * 0.6180339887) % 1
  local bestL, bk = nil, -math.huge
  for i, look in ipairs(l) do
    local free = M.free[look.config] or 0
    if look.config ~= skip and (not needFree or free > 0) then
      local k = (free + 0.5) / ((M.claims[look.config] or 0) + 1) + 0.001 * (((i - 1) / #l + h) % 1)
      if k > bk then bestL, bk = look, k end
    end
  end
  return bestL
end

-- The simplified model for a model car: { config, shape, model }, one of the configs our pool has for the car's
-- variant, kept once chosen. nil = none (the semi, or the pool has none of that look yet: asked again later).
function M.lookFor(car)
  if car.near then return car.near end
  local vr = car.variant
  local l = vr and M.byVariant[vr.name]
  if not l or #l == 0 then return nil end
  car.near = best(l, car)
  M.claims[car.near.config] = (M.claims[car.near.config] or 0) + 1
  return car.near
end

-- A car near its swap whose config has no free pool car takes another config of its look that has one, if it is
-- out of view (the player never sees the model change). Returns true when it changed.
function M.relook(car, inView)
  local n = car.near
  if not n or inView or (M.free[n.config] or 0) > 0 then return false end
  local l = car.variant and M.byVariant[car.variant.name]
  local alt = l and best(l, car, n.config, true)
  if not alt then return false end
  M.claims[n.config] = math.max(0, (M.claims[n.config] or 1) - 1)
  M.claims[alt.config] = (M.claims[alt.config] or 0) + 1
  car.near = alt
  M.stats.relooks = M.stats.relooks + 1
  return true
end

-- The look of a pool car (a demoted soft body keeps showing what it was).
function M.lookOf(e)
  if e and e.nearShape and e.config then return { config = e.config, shape = e.nearShape, model = e.model } end
  return nil
end

-- Is a LOD 0 model ready for this car? (tiers.updateNear)
-- First load of a shape file mid-drive (chaos-i405 2026-12-03, the game's traffic taken over mid-drive: four new
-- LOD 0 models built, then the first object of each cost the engine 340-490 ms in one frame, reading 9-15 MB of
-- Collada). A shape not loaded yet this session is drawn only once it is loaded; it is loaded behind the loading
-- screen (prewarm), or mid-drive one at a time at a calm moment (M.loadPending: paused, or the player stopped for
-- CALM_S). Until then its cars keep their lookalike (LOD 1) or soft body.
M.loaded = {}         -- shape file -> true once an object of it was created this session (the engine keeps it)
M.pending = {}        -- shape file -> true: wanted, not loaded yet
M.CALM_S = 1.5
M.CALM_MS = 0.5
local function ready(shape)
  if M.loaded[shape] or config.t.loadShapesAnytime then return true end
  M.pending[shape] = true
  return false
end
M.ready = ready

function M.canDraw(car)
  if not config.t.nearTier or not M.materialsOk then return false end
  local look = M.lookFor(car)
  if not look then return false end
  local sh = M.shapes[look.shape]
  if sh and sh.ok == false then return false end
  return ready(look.shape)
end

-- Is a LOD 1 model made from this car's LOD 0 model ready? (0.9; main splits LOD 1 by this: the rest keep the
-- hand-built lookalikes, e.g. the semi)
function M.canDrawFar(car)
  if not (config.t.nearTier and config.t.lod1FromNear) or not M.materialsOk then return false end
  puppets.variantOf(car)
  local look = M.lookFor(car)
  local l1 = look and nearbuild.lod1[look.config]
  if not l1 then return false end
  local sh = M.shapes[l1.shape]
  if sh and sh.ok == false then return false end
  return ready(l1.shape)
end

-- ------------------------------------------------------------------ engine side
local function group()
  local g = scenetree.findObject(M.GROUP)
  if g then return g end
  g = createObject('SimGroup')
  g.canSave = false
  g:registerObject(M.GROUP)
  scenetree.MissionGroup:addObject(g)
  return g
end


-- ------------------------------------------------------------------ headlight beams at night (0.8.2)
-- Owner: "near car models need working headlights". The LOD 0 mesh is a TSStatic: its lamp glass does not light up
-- and it casts no light. At night the BEAMS nearest LOD 0 cars within BEAM_RANGE_M get one pooled SpotLight each,
-- at the front, pointing along the road a little down, no shadows (cheap in the deferred renderer). The lamp glow
-- spheres (puppets.drawLights) stay. UNVERIFIED engine calls (SpotLight fields), all pcall'd: a failure turns
-- beams off for the session.
M.BEAMS, M.BEAM_RANGE_M = 6, 150
local beams, beamsBroken = {}, false
local function beamObj(i)
  local b = beams[i]
  if b then return scenetree.findObjectById(b) end
  if beamsBroken then return nil end
  local ok, o = pcall(function()
    local l = createObject('SpotLight')
    l:setField('range', 0, '45')
    l:setField('innerAngle', 0, '30')
    l:setField('outerAngle', 0, '60')
    l:setField('brightness', 0, '1.4')
    l:setField('color', 0, '1 0.95 0.85 1')
    l:setField('castShadows', 0, 'false')
    l.canSave = false
    l:registerObject('')
    group():addObject(l)
    return l
  end)
  if not ok or not o then beamsBroken = true; M.stats.beamErr = tostring(o); return nil end
  beams[i] = o:getID()
  return o
end
local function beamOff(i)
  local o = beams[i] and scenetree.findObjectById(beams[i])
  if o then pcall(function() o:setField('isEnabled', 0, 'false') end) end
end
local cand = {}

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

function M.updateBeams(cam, night, poseOf)
  local n = 0
  if night and cam and not beamsBroken then
    for car, it in pairs(M.byCar) do
      if it.x and not it.hidden then      -- (not on a model the contact guard hid: a beam with no car)
        local d = math.sqrt((it.x - cam.x) ^ 2 + (it.y - cam.y) ^ 2)
        if d < M.BEAM_RANGE_M then n = n + 1; cand[n] = car; car.beamD = d end
      end
    end
    for i = n + 1, #cand do cand[i] = nil end
    table.sort(cand, function(a, b) return a.beamD < b.beamD end)
  end
  local used = math.min(n, M.BEAMS)
  for i = 1, used do
    local car = cand[i]
    local it = M.byCar[car]
    local o = beamObj(i)
    if o and it then
      local half = (car.len or 4.5) / 2
      local px, py, pz = it.x + it.dx * (half + 0.1), it.y + it.dy * (half + 0.1), it.z + 0.75
      -- on the mesh: between its head lamps (M.lampAt, the transform the mesh has)
      local f = it.lay and it.ox and M.shownAlpha(it) >= 0.5 and it.lay.front
      if f then
        local ax, ay, az = M.lampAt(it, f[1])
        local bx, by, bz = M.lampAt(it, f[2])
        px, py, pz = (ax + bx) / 2 + it.dx * 0.1, (ay + by) / 2 + it.dy * 0.1, (az + bz) / 2
      end
      pcall(function()
        local dir = vec3(it.dx, it.dy, -0.08):normalized()
        local q = quatFromDir(dir, vec3(0, 0, 1))
        o:setPosRot(px, py, pz, q.x, q.y, q.z, q.w)
        o:setField('isEnabled', 0, 'true')
      end)
    end
  end
  for i = used + 1, #beams do beamOff(i) end
  M.stats.beams = used
end
-- ------------------------------------------------------------------ indicator lights (0.9.3)
-- Owner 2026-12-04: "blinkers don't use the in-game light". The amber spheres light nothing round them. The
-- BLINKERS nearest LOD 0 cars changing lane within BLINK_RANGE_M of the camera get one pooled PointLight each, at the
-- rear corner on the side they move to, on for the lit half of the blink (puppets.BLINK_S, the spheres' clock).
-- Small radius, no shadows. Same engine calls as the beams, pcall'd: a failure turns them off for the session.
M.BLINKERS, M.BLINK_RANGE_M = 4, 80
local blinks, blinksBroken = {}, false
local function blinkObj(i)
  local b = blinks[i]
  if b then return scenetree.findObjectById(b) end
  if blinksBroken then return nil end
  local ok, o = pcall(function()
    local l = createObject('PointLight')
    l:setField('radius', 0, '3.5')
    l:setField('brightness', 0, '1.2')
    l:setField('color', 0, '1 0.55 0.05 1')
    l:setField('castShadows', 0, 'false')
    l.canSave = false
    l:registerObject('')
    group():addObject(l)
    return l
  end)
  if not ok or not o then
    blinksBroken = true; M.stats.blinkErr = tostring(o)
    diag.log('W', 'near', 'indicator lights off for the session: %s', tostring(o))
    return nil
  end
  if i == 1 then diag.event('blinkerLight', { ok = true }) end
  blinks[i] = o:getID()
  return o
end
local blinkCand = {}
function M.updateBlinkers(cam)
  local n = 0
  local lit = (world.now() % puppets.BLINK_S) < puppets.BLINK_S / 2
  if cam and lit and not blinksBroken then
    for car, it in pairs(M.byCar) do
      if car.lcT and it.x and not it.hidden then
        local d = math.sqrt((it.x - cam.x) ^ 2 + (it.y - cam.y) ^ 2)
        if d < M.BLINK_RANGE_M then n = n + 1; blinkCand[n] = car; car.blinkD = d end
      end
    end
    for i = n + 1, #blinkCand do blinkCand[i] = nil end
    table.sort(blinkCand, function(a, b) return a.blinkD < b.blinkD end)
  end
  local used = math.min(n, M.BLINKERS)
  for i = 1, used do
    local car = blinkCand[i]
    local it = M.byCar[car]
    local o = blinkObj(i)
    if o and it then
      local back, side = (car.len or 4.5) / 2 + 0.1, ((car.width or 1.9) / 2) * (car.lcDir or 1)
      local rx, ry = it.dy, -it.dx
      local px, py, pz = it.x - it.dx * back + rx * side, it.y - it.dy * back + ry * side, it.z + 0.9
      -- on the mesh: its rear lamp on that side (M.lampAt)
      local r = it.lay and it.ox and M.shownAlpha(it) >= 0.5 and it.lay.rear
      if r then px, py, pz = M.lampAt(it, r[(car.lcDir or 1) > 0 and 2 or 1], 1.1) end
      pcall(function()
        o:setPosition(vec3(px, py, pz))
        o:setField('isEnabled', 0, 'true')
      end)
    end
  end
  for i = used + 1, #blinks do
    local o = scenetree.findObjectById(blinks[i])
    if o then pcall(function() o:setField('isEnabled', 0, 'false') end) end
  end
  M.stats.blinkers = used
end

local function clearBeams()
  for _, id in ipairs(beams) do local o = scenetree.findObjectById(id); if o then pcall(function() o:delete() end) end end
  beams = {}
  for _, id in ipairs(blinks) do local o = scenetree.findObjectById(id); if o then pcall(function() o:delete() end) end end
  blinks = {}
end

-- Called every frame by main: LOD 0 starts once one of our soft-body cars is a simple_traffic vehicle (its model's
-- materials are then loaded by the game itself).
function M.checkMaterials(pool)
  indexPool(pool or {})
  M.countFree(pool)
  if M.materialsOk then return true end
  for _, e in ipairs(pool or {}) do
    if e.model == config.SIMPLE_MODEL and e.vid then
      M.materialsOk = true
      diag.log('I', 'near', 'LOD 0 on: %s vehicle %d spawned, its materials are loaded', e.model, e.vid)
      return true
    end
  end
  return false
end

-- The model file's box in its own frame, measured once from the first object.
local function measure(o, shape)
  local sh = { ok = false }
  local ok, err = pcall(function()
    local b = o:getObjBox()
    local mn, mx = b.minExtents, b.maxExtents
    sh.len, sh.width, sh.height = mx.y - mn.y, mx.x - mn.x, mx.z - mn.z
    sh.cx, sh.cy, sh.minZ = (mn.x + mx.x) / 2, (mn.y + mx.y) / 2, mn.z
  end)
  if not ok then sh.err = tostring(err)
  elseif (sh.len or 0) < 1.5 or (sh.width or 0) < 0.8 or (sh.height or 0) < 0.5 or sh.len > 25 then
    sh.err = string.format('box %.2f x %.2f x %.2f m', sh.len or 0, sh.width or 0, sh.height or 0)
  else
    sh.ok = true
  end
  if not sh.ok then
    M.stats.bad = M.stats.bad + 1
    diag.log('W', 'near', '%s does not load as a static model (%s): those cars stay %s', shape, sh.err, config.LOD.puppet)
  else
    diag.log('I', 'near', '%s: %.2f x %.2f x %.2f m, centre (%.2f, %.2f), bottom %.2f', shape, sh.len, sh.width,
      sh.height, sh.cx, sh.cy, sh.minZ)
  end
  M.shapes[shape] = sh
  return sh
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
  if not M.shapes[shape] then measure(o, shape) end
  M.loaded[shape], M.pending[shape] = true, nil
  return { id = o:getID(), hidden = true, shape = shape }
end

-- Every frame (main): one pending shape loaded (prewarm) when the moment is calm: the game paused, or the player's
-- car below CALM_MS for CALM_S. Returns the shape loaded, if any.
function M.loadPending(paused, speed, now)
  if speed and speed < M.CALM_MS then M.calmT = M.calmT or now else M.calmT = nil end
  if not (paused or (M.calmT and now - M.calmT >= M.CALM_S)) then return nil end
  local shape = next(M.pending)
  if not shape then return nil end
  M.pending[shape] = nil
  if M.loaded[shape] then return nil end
  M.stats.calmLoads = (M.stats.calmLoads or 0) + 1
  M.prewarm(shape)
  return shape
end

local function acquire(shape)
  local p = M.pool[shape]
  if not p then p = {}; M.pool[shape] = p end
  for _, it in ipairs(p) do if not it.car then return it end end
  -- a few new objects a frame (puppets.lua acquire): the first frame of a corridor wanted them all at once
  if M.newLeft <= 0 then M.stats.deferred = (M.stats.deferred or 0) + 1; return nil end
  M.newLeft = M.newLeft - 1
  local ok, it = pcall(newObject, shape)
  if not ok then
    M.shapes[shape] = { ok = false, err = tostring(it) }
    M.stats.bad = M.stats.bad + 1
    diag.log('W', 'near', 'creating a %s object failed: %s', shape, tostring(it))
    return nil
  end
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
    M.shapes[shape] = { ok = false, err = tostring(it) }
    M.stats.bad = M.stats.bad + 1
    diag.log('W', 'near', 'creating a %s object failed: %s', shape, tostring(it))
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
  it.ox = nil
end

-- A car's object leaves it: fades out where the car is (a ghost) and is free again once invisible.
local function letGo(L, car, it)
  if L.byCar[car] == it then L.byCar[car] = nil end
  fade.unshown(car, it)
  if it.hidden or not fade.on() then hideNow(it); return end
  fade.start(it, -1)
  it.ghost = true
  L.ghosts[it] = car
end

-- A car that gives way (tiers, last resort: the player is about to drive through it): hidden at once, no ghost
function M.hideCar(car)
  for _, L in ipairs(M.levels) do
    local it = L.byCar[car]
    if it then L.byCar[car] = nil; hideNow(it) end
    for g, gc in pairs(L.ghosts) do if gc == car then L.ghosts[g] = nil; hideNow(g) end end
  end
end

function M.release(car)
  for _, L in ipairs(M.levels) do
    local it = L.byCar[car]
    if it then letGo(L, car, it) end
  end
end

-- World position of the model's origin for a car centred at (x, y) on the ground z, heading (dx, dy): the model's
-- forward axis (-Y, or +Y with nearFlip) points along the heading, its box centre sits on the car centre and its
-- bottom on the ground. sy = length stretch. Returns ox, oy, oz and the direction to hand to quatFromDir.
function M.place(sh, x, y, z, dx, dy, sy, flip)
  -- the model's +Y axis in the world: -heading for a model that faces -Y
  local fx, fy = -dx, -dy
  if flip then fx, fy = dx, dy end
  -- quatFromDir(f, up): +Y -> f, +X -> f x up = (fy, -fx)
  local cx, cy = sh.cx or 0, (sh.cy or 0) * (sy or 1)
  local ox = x - (cx * fy + cy * fx)
  local oy = y - (-cx * fx + cy * fy)
  return ox, oy, z - (sh.minZ or 0), fx, fy
end

local function colourText(c, a)
  c = c or { 1, 1, 1 }
  return string.format('%.3f %.3f %.3f %.2f', c[1], c[2], c[3], a or 1)
end

-- The box a car of this look is placed by: LOD 0's measured box when there is one, so LOD 0 and LOD 1 of a car sit
-- exactly on top of each other (one frame, one origin), else the outline measured when LOD 1 was made.
local function boxOf(look, l1)
  local sh = M.shapes[look.shape]
  if sh and sh.ok then return sh end
  if l1 and l1.prof and l1.prof.len then return l1.prof end
  return nil
end

-- Pose one object for a car (or a ghost): returns true when drawn.
local function drawOne(it, car, box, poseOf, cam, flip, frameT, cwOf, dt, v)
  local x, y, z, dx, dy, sC = poseOf(car)
  local frozen = not x
  if not x then
    if not it.x then return false end
    x, y, z, dx, dy = it.x, it.y, it.z, it.dx, it.dy      -- a ghost whose car is gone: fades where it was
  else
    local refresh = frameT and (car.id + frameT) % 20 == 0
    z = ground.carZ(cwOf and cwOf(car), car, x, y, z, refresh, nil, sC)
  end
  local o = scenetree.findObjectById(it.id)
  if not o then return false end
  it.box = box
  -- the last line (contactguard.lua): the mesh's own box (its width, its length as scaled below) is never drawn where
  -- the player is or is about to be this frame; hidden for the frame, drawn again once clear
  local syG = math.max(0.85, math.min(1.15, (car.len or box.len) / box.len))
  -- the car's drawn velocity (lane changes too); a ghost frozen where its car was stands still
  local cvx, cvy = 0, 0
  if not frozen then
    if it.x and dt and dt > 1e-3 and not it.hidden then cvx, cvy = (x - it.x) / dt, (y - it.y) / dt
    else cvx, cvy = dx * (car.v or 0), dy * (car.v or 0) end
    if cvx * cvx + cvy * cvy > 90 * 90 then cvx, cvy = dx * (car.v or 0), dy * (car.v or 0) end
  end
  if guard.hits(x, y, z, dx, dy, box.len * syG, box.width or car.width or 1.9, cvx, cvy) then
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
  local sy = math.max(0.85, math.min(1.15, (car.len or box.len) / box.len))
  if math.abs((it.sy or 1) - sy) >= 0.005 then pcall(function() o:setScale(vec3(1, sy, 1)) end); it.sy = sy end
  local moved = true
  if it.x and cam and not fading then
    local d = math.sqrt((x - cam.x) ^ 2 + (y - cam.y) ^ 2 + (z - cam.z) ^ 2)
    local m = math.sqrt((x - it.x) ^ 2 + (y - it.y) ^ 2 + (z - it.z) ^ 2) + 2 * math.abs(dx - it.dx) + 2 * math.abs(dy - it.dy)
    moved = m * v.screenPxPerRad / math.max(d, 1) >= v.puppetPixelSkip
  end
  if moved then
    local ox, oy, oz, fx, fy = M.place(box, x, y, z, dx, dy, sy, flip)
    local q = quatFromDir(vec3(fx, fy, 0), vec3(0, 0, 1))
    o:setPosRot(ox, oy, oz, q.x, q.y, q.z, q.w)
    it.x, it.y, it.z, it.dx, it.dy = x, y, z, dx, dy
    -- the transform the engine has for the mesh now: the lamps are put on the mesh through it (M.lampAt)
    it.ox, it.oy, it.oz, it.fx, it.fy, it.lsy = ox, oy, oz, fx, fy, sy
    if fading then fade.apply(o, it, a, ox, oy, oz, cam) end
    local ia = fade.instanceAlpha(a)
    if it.color ~= car.color or it.ia ~= ia then
      o:setField('instanceColor', 0, colourText(car.color, ia))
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

-- ------------------------------------------------------------------ lamps on the model (0.9.5)
-- Aidan 2026-12-05 ("Can you fix these brake light issues"): on an SUV model the brake dots sat on its side and
-- floated in the air behind it. The lamps were placed from the car's centre with the model's unstretched length, but
-- the mesh is stretched to the car's length (sy, 0.85-1.15) and only moved when the move shows on screen: an SUV
-- model 5.4 m long drawn 4.75 m long left its lamps 0.4 m behind its rear. Now each lamp is a point in the model's own
-- frame (the model's lamp positions from its vehicle data, nearbuild.lamps, when they look right; else the rear and
-- front corners of its measured box at the lookalike's lamp heights scaled to the model) put through the very
-- transform the mesh got (drawOne: it.ox ... it.lsy). No lamps on a model that is hidden or less than half there.
M.LAMP_SIDE = 0.38     -- box fallback: lamp centres this share of the width out from the centre line
M.LAMP_OUT = -0.05     -- box fallback: just inside the rear / front face (the sphere, 0.09 m, pokes out): a body
                       -- whose bumper or spare wheel sticks out past its lamps then hides it rather than floating

-- Are vehicle-data lamps (model frame) plausible for this box? Brake lamps in the rear quarter, head lamps in the front
-- quarter, inside the box (+-0.3 m), at least one on each side of the centre line.
local function lampsFit(pts, box, rear)
  if type(pts) ~= 'table' or #pts < 2 then return false end
  local cx, cy, hl = box.cx or 0, box.cy or 0, box.len / 2
  local left, right = false, false
  for _, p in ipairs(pts) do
    local x, y, z = p[1], p[2], p[3]
    if not (x and y and z) then return false end
    if math.abs(x - cx) > box.width / 2 + 0.3 or math.abs(y - cy) > hl + 0.3 then return false end
    if z < (box.minZ or 0) - 0.1 or z > (box.minZ or 0) + box.height + 0.1 then return false end
    if rear and y < cy + hl / 2 then return false end
    if not rear and y > cy - hl / 2 then return false end
    if x - cx >= M.LAMP_CENTRE then left = true elseif cx - x >= M.LAMP_CENTRE then right = true end
  end
  return left and right
end

-- the outermost lamp on each side (model frame): { left, right }, each { x, y, z }; a lamp on the centre line (the
-- third brake light, a number-plate lamp) is neither
M.LAMP_CENTRE = 0.2
local function pairOf(pts, cx, rear)
  local l, r
  for _, p in ipairs(pts) do
    if math.abs(p[1] - cx) < M.LAMP_CENTRE then -- luacheck: ignore 542
    elseif p[1] > cx then
      if not l or (rear and p[2] > l[2]) or (not rear and p[2] < l[2]) then l = p end
    elseif not r or (rear and p[2] > r[2]) or (not rear and p[2] < r[2]) then r = p end
  end
  return { l, r }
end

-- Lamp layout of a model in its own frame (faces -Y, +X its left, Z up): { rear = { L, R }, front = { L, R } }. Pure.
function M.lampLayout(box, lamps, vr)
  vr = vr or {}
  local cx, cy, z0 = box.cx or 0, box.cy or 0, box.minZ or 0
  local hk = (box.height and vr.height and vr.height > 0) and box.height / vr.height or 1
  local side = box.width * M.LAMP_SIDE
  local yR, yF = cy + box.len / 2 + M.LAMP_OUT, cy - box.len / 2 - M.LAMP_OUT
  local zT, zH = z0 + (vr.tailZ or 0.9) * hk + 0.06, z0 + (vr.headZ or 0.8) * hk + 0.06
  local lay = { rear = { { cx + side, yR, zT }, { cx - side, yR, zT } }, front = { { cx + side, yF, zH }, { cx - side, yF, zH } } }
  if lamps then
    if lampsFit(lamps.brake, box, true) then lay.rear = pairOf(lamps.brake, cx, true); lay.ownRear = true end
    if lampsFit(lamps.head, box, false) then lay.front = pairOf(lamps.head, cx, false); lay.ownFront = true end
  end
  return lay
end

-- A model-frame point through the object's transform: world x, y, z (nil before the object was placed).
function M.lampAt(it, p, sideK)
  if not it.ox then return nil end
  local xm = p[1] * (sideK or 1)
  local ym = p[2] * (it.lsy or 1)
  return it.ox + xm * it.fy + ym * it.fx, it.oy - xm * it.fx + ym * it.fy, it.oz + p[3]
end

-- How much of the model shows: statics that do not fade are drawn whole at once (fade.lua)
local function shownAlpha(it)
  if it.hidden then return 0 end
  if fade.staticMode() == 'off' then return 1 end
  return fade.hold or it.a or 1
end
M.shownAlpha = shownAlpha

-- the layout for an object, kept while its shape, box and look stay
local function layoutOf(it, box, look, car)
  local lamps = look and nearbuild.lamps[look.config] or nil
  local vr = car.variant
  if it.lay and it.layBox == box and it.layLamps == lamps and it.layVr == vr then return it.lay end
  it.lay, it.layBox, it.layLamps, it.layVr = M.lampLayout(box, lamps, vr), box, lamps, vr
  return it.lay
end
M.layoutOf = layoutOf

local LAMP_BRAKE, LAMP_TAIL, LAMP_AMBER, LAMP_HEAD = { 1, 0.05, 0.02, 1 }, { 0.6, 0.02, 0.02, 0.9 }, { 1, 0.55, 0.0, 1 },
  { 1, 0.95, 0.8, 1 }

-- Brake lamps (decelerating > 1 m/s2), indicators while changing lane, head and tail lamps at night, all on the mesh.
function M.drawLamps(car, it, box, look, night)
  if not it.ox or shownAlpha(it) < 0.5 then return end
  local lay = layoutOf(it, box, look, car)
  local braking = (car.acc or 0) < -1.0
  if braking or night then
    local c = braking and LAMP_BRAKE or LAMP_TAIL
    for i = 1, 2 do
      local x, y, z = M.lampAt(it, lay.rear[i])
      world.drawSphere(x, y, z, 0.09, c)
    end
  end
  if car.lcT and (world.now() % puppets.BLINK_S) < puppets.BLINK_S / 2 then
    local i = (car.lcDir or 1) > 0 and 2 or 1          -- lcDir 1 = to the right (the model's -X side)
    local x, y, z = M.lampAt(it, lay.rear[i], 1.1)
    world.drawSphere(x, y, z, 0.08, LAMP_AMBER)
    x, y, z = M.lampAt(it, lay.front[i], 1.1)
    world.drawSphere(x, y, z, 0.08, LAMP_AMBER)
  end
  if night then
    for i = 1, 2 do
      local x, y, z = M.lampAt(it, lay.front[i])
      world.drawSphere(x, y, z, 0.1, LAMP_HEAD)
    end
  end
end

-- set = { [car] = true } from tiers.updateNear (level 0) or main's LOD 1 split (level 1); poseOf(car) -> x, y, z,
-- dx, dy (centre); same rules as puppets.update. Level 0 draws each car's LOD 0 model, level 1 its LOD 1 model (the
-- same config simplified, nearbuild.lod1).
local function updateLevel(L, set, poseOf, cam, night, frameT, cwOf)
  local v = config.v
  local now = world.now()
  local dt = math.max(0, math.min(0.25, now - (L.lastNow or now)))
  L.lastNow = now
  local shown = 0
  for car, it in pairs(L.byCar) do
    if not set[car] or car.tier == 'real' or car.removed then letGo(L, car, it) end
  end
  local flip = config.t.nearFlip
  if L.level == 0 then M.countClaims(set) end
  local horizon = config.v.promoteHorizonFree_s + 2
  local nowT = frameT or 0
  local order, nOrder = nearestFirst(set)
  for oi = 1, nOrder do
    local car = order[oi]
    -- close to its swap and its soft body is taken: another config of its look, while out of view
    if L.level == 0 and car.near and (car.reachT or math.huge) < horizon and cam and (car.relookAt or 0) <= nowT then
      car.relookAt = nowT + 30           -- frames: about twice a second
      local x, y, z = poseOf(car)
      if x then
        local inView = require('hwTraffic/tiers').view(cam, x, y, (car.zDraw or z) + 0.8)
        if M.relook(car, inView) then
          local it = L.byCar[car]
          if it then L.byCar[car] = nil; hideNow(it) end    -- out of view: no fade needed
        end
      end
    end
    local look = car.tier ~= 'real' and not car.removed and M.lookFor(car)
    local l1 = look and L.level == 1 and nearbuild.lod1[look.config] or nil
    local shape = look and (L.level == 0 and look.shape or (l1 and l1.shape))
    local box = shape and boxOf(look, l1)
    if L.level == 0 then box = look and M.shapes[look.shape] end
    local it = shape and L.byCar[car]
    if it and it.shape ~= shape then letGo(L, car, it); it = nil end
    if shape and not it then
      -- the same car coming back while it still fades out: take that object back
      for g, gc in pairs(L.ghosts) do
        if gc == car and g.shape == shape then L.ghosts[g] = nil; g.ghost = nil; it = g; break end
      end
      it = it or acquire(shape)
      if it then
        it.car = car
        L.byCar[car] = it
        if car.fadeSkip or not fade.staticOn() then it.a, it.fadeDir = 1, nil else fade.start(it, 1) end
      end
    end
    local sh = shape and M.shapes[shape]
    if it and sh and not sh.ok then letGo(L, car, it); it = nil end
    box = box or (sh and sh.ok and sh)
    if it and box then
      local ok = drawOne(it, car, box, poseOf, cam, flip, frameT, cwOf, dt, v)
      if ok then
        shown = shown + 1
        if config.t.puppetLights then M.drawLamps(car, it, box, look, night) end
      end
    end
    car.fadeSkip = nil
  end
  -- ghosts: fade out where their car is, then hide
  for it, car in pairs(L.ghosts) do
    local sh = M.shapes[it.shape]
    local box = it.box or sh
    if not box or not (sh and sh.ok) then L.ghosts[it] = nil; hideNow(it)
    else
      if not fade.staticOn() and fade.covered(car, it) then L.ghosts[it] = nil; hideNow(it)
      else
        drawOne(it, car, box, poseOf, cam, flip, frameT, cwOf, dt, v)
        if (it.a or 0) <= 0 then L.ghosts[it] = nil; hideNow(it) end
      end
    end
  end
  L.shown = shown
  return shown
end

M.levels = { { level = 0, byCar = {}, ghosts = {} }, { level = 1, byCar = {}, ghosts = {} } }
M.byCar = M.levels[1].byCar            -- LOD 0 (older callers and tests)
M.far = M.levels[2]

M.newLeft = math.huge
function M.update(set, poseOf, cam, night, frameT, cwOf)
  M.newLeft = config.v.newObjectsPerFrame or math.huge
  M.stats.shown = updateLevel(M.levels[1], set, poseOf, cam, night, frameT, cwOf)
  if config.t.puppetLights then M.updateBeams(cam, night, poseOf); M.updateBlinkers(cam) end
end

-- LOD 1 cars that have a model made from their LOD 0 model
function M.updateFar(set, poseOf, cam, night, frameT, cwOf)
  M.stats.farShown = updateLevel(M.levels[2], set, poseOf, cam, night, frameT, cwOf)
end

-- A corridor unloaded: every object hidden and free again, kept for the next corridor (puppets.hideAll).
function M.hideAll()
  for _, p in pairs(M.pool) do
    for _, it in ipairs(p) do hideNow(it) end
  end
  for _, L in ipairs(M.levels) do
    for k in pairs(L.byCar) do L.byCar[k] = nil end
    L.ghosts = {}
  end
  clearBeams()
end

function M.clear()
  for _, p in pairs(M.pool) do
    for _, it in ipairs(p) do
      local o = scenetree.findObjectById(it.id)
      if o then o:delete() end
    end
  end
  M.pool = {}
  for _, L in ipairs(M.levels) do
    for k in pairs(L.byCar) do L.byCar[k] = nil end
    L.ghosts = {}
  end
  M.stats.objects = 0
  clearBeams()
  local g = scenetree.findObject(M.GROUP)
  if g then g:delete() end
end

-- A new level or the mod off: the game drops its materials with the level, so wait for our pool again.
function M.reset()
  M.clear()
  M.materialsOk = false
  M.shapes = {}
  M.resetKinds()
end

function M.count() return M.stats.shown, M.stats.objects end

-- debug: { shape -> { ok, len, width, height, err, objects } }
function M.summary()
  local out = {}
  for shape, sh in pairs(M.shapes) do
    out[shape] = { ok = sh.ok, len = sh.len, width = sh.width, height = sh.height, err = sh.err,
      objects = M.pool[shape] and #M.pool[shape] or 0 }
  end
  return out
end

return M
