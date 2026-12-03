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

local M = {}

M.GROUP = 'hwTrafficNear'
M.pool = {}           -- shape file -> array of { id, hidden, car, shape, ... }
M.byCar = {}          -- car -> item
M.shapes = {}         -- shape file -> { ok, cx, cy, minZ, len, width, height, err }
M.stats = { objects = 0, shown = 0, moved = 0, skipped = 0, created = 0, createMs = 0, bad = 0 }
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
function M.canDraw(car)
  if not config.t.nearTier or not M.materialsOk then return false end
  local look = M.lookFor(car)
  if not look then return false end
  local sh = M.shapes[look.shape]
  return not (sh and sh.ok == false)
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
function M.updateBeams(cam, night, poseOf)
  local n = 0
  if night and cam and not beamsBroken then
    for car, it in pairs(M.byCar) do
      if it.x then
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
local function clearBeams()
  for _, id in ipairs(beams) do local o = scenetree.findObjectById(id); if o then pcall(function() o:delete() end) end end
  beams = {}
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
  return { id = o:getID(), hidden = true, shape = shape }
end

local function acquire(shape)
  local p = M.pool[shape]
  if not p then p = {}; M.pool[shape] = p end
  for _, it in ipairs(p) do if not it.car then return it end end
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

local function hide(it)
  if it.hidden then it.car = nil; return end
  local o = scenetree.findObjectById(it.id)
  if o then o:setHidden(true) end
  it.hidden, it.car, it.x = true, nil, nil
end

function M.release(car)
  local it = M.byCar[car]
  if it then hide(it); M.byCar[car] = nil end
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

local function colourText(c) c = c or { 1, 1, 1 }; return string.format('%.3f %.3f %.3f 1', c[1], c[2], c[3]) end

-- set = { [car] = true } from tiers.updateNear; poseOf(car) -> x, y, z, dx, dy (centre); same rules as puppets.update
function M.update(set, poseOf, cam, night, frameT, cwOf)
  local v = config.v
  local shown = 0
  for car, it in pairs(M.byCar) do
    if not set[car] or car.tier == 'real' or car.removed then hide(it); M.byCar[car] = nil end
  end
  local flip = config.t.nearFlip
  M.countClaims(set)
  local horizon = config.v.promoteHorizonFree_s + 2
  local nowT = frameT or 0
  for car in pairs(set) do
    -- close to its swap and its soft body is taken: another config of its look, while out of view
    if car.near and (car.reachT or math.huge) < horizon and cam and (car.relookAt or 0) <= nowT then
      car.relookAt = nowT + 30           -- frames: about twice a second
      local x, y, z = poseOf(car)
      if x then
        local inView = require('hwTraffic/tiers').view(cam, x, y, (car.zDraw or z) + 0.8)
        if M.relook(car, inView) then M.release(car) end
      end
    end
    local look = car.tier ~= 'real' and not car.removed and M.lookFor(car)
    local it = look and M.byCar[car]
    if look and not it then
      it = acquire(look.shape)
      if it then it.car = car; M.byCar[car] = it end
    end
    local sh = look and M.shapes[look.shape]
    if it and (it.shape ~= look.shape or (sh and not sh.ok)) then hide(it); M.byCar[car] = nil; it = nil end
    local x, y, z, dx, dy
    if it then x, y, z, dx, dy = poseOf(car) end
    if x then
      local refresh = frameT and (car.id + frameT) % 20 == 0
      z = ground.carZ(cwOf and cwOf(car), car, x, y, z, refresh)
      car.zDraw = z
      local o = scenetree.findObjectById(it.id)
      if o then
        if it.hidden then o:setHidden(false); it.hidden = false end
        local sy = math.max(0.85, math.min(1.15, (car.len or sh.len) / sh.len))
        if math.abs((it.sy or 1) - sy) >= 0.005 then pcall(function() o:setScale(vec3(1, sy, 1)) end); it.sy = sy end
        local moved = true
        if it.x and cam then
          local d = math.sqrt((x - cam.x) ^ 2 + (y - cam.y) ^ 2 + (z - cam.z) ^ 2)
          local m = math.sqrt((x - it.x) ^ 2 + (y - it.y) ^ 2 + (z - it.z) ^ 2) + 2 * math.abs(dx - it.dx) + 2 * math.abs(dy - it.dy)
          moved = m * v.screenPxPerRad / math.max(d, 1) >= v.puppetPixelSkip
        end
        if moved then
          local ox, oy, oz, fx, fy = M.place(sh, x, y, z, dx, dy, sy, flip)
          local q = quatFromDir(vec3(fx, fy, 0), vec3(0, 0, 1))
          o:setPosRot(ox, oy, oz, q.x, q.y, q.z, q.w)
          it.x, it.y, it.z, it.dx, it.dy = x, y, z, dx, dy
          if it.color ~= car.color then
            o:setField('instanceColor', 0, colourText(car.color))
            it.color = car.color
          end
          o:updateInstanceRenderData()
          M.stats.moved = M.stats.moved + 1
        else
          M.stats.skipped = M.stats.skipped + 1
        end
        shown = shown + 1
        if config.t.puppetLights then
          local vr = car.variant or {}
          puppets.drawLights(car, x, y, z, dx, dy, car.len or sh.len, car.width or sh.width, vr.tailZ or 0.9,
            vr.headZ or 0.8, night, frameT)
        end
      end
    end
  end
  M.stats.shown = shown
  if config.t.puppetLights then M.updateBeams(cam, night, poseOf) end
end

function M.clear()
  for _, p in pairs(M.pool) do
    for _, it in ipairs(p) do
      local o = scenetree.findObjectById(it.id)
      if o then o:delete() end
    end
  end
  M.pool, M.byCar = {}, {}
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
