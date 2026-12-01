-- hwTraffic puppets: model cars drawn as static meshes (TSStatic, no physics, no collision). A pool of objects per
-- body type is created on demand and reused; a puppet is moved with setPosRot only when it moved more than about a
-- pixel on screen. Paint colour goes through the material's instance colour. Brake lights and indicators are drawn
-- with the debug drawer (v1; real light meshes later). Pattern from BeamNG.Earth trafficvisuals.lua (MIT).
local config = require('hwTraffic/config')
local cars = require('hwTraffic/cars')
local world = require('hwTraffic/world')
local diag = require('hwTraffic/diag')
local ground = require('hwTraffic/ground')

local M = {}

M.GROUP = 'hwTrafficPuppets'
M.SHAPE_DIR = '/art/shapes/hwTraffic/'
M.MATERIALS = '/art/shapes/hwTraffic/hwTraffic.materials.json'
M.HEIGHT = { 1.45, 1.75, 1.85, 2.1, 3.6 }

M.pool = {}           -- body -> array of { id, hidden, car, x, y, z, ... }
M.byCar = {}          -- car -> item
M.stats = { objects = 0, shown = 0, moved = 0, skipped = 0, created = 0, createMs = 0 }

local materialsLoaded = false

local function group()
  local g = scenetree.findObject(M.GROUP)
  if g then return g end
  if not materialsLoaded and loadJsonMaterialsFile then
    pcall(loadJsonMaterialsFile, M.MATERIALS)
    materialsLoaded = true
  end
  g = createObject('SimGroup')
  g.canSave = false
  g:registerObject(M.GROUP)
  scenetree.MissionGroup:addObject(g)
  return g
end

local function newObject(body)
  local t = hptimer and hptimer()
  local o = createObject('TSStatic')
  o:setField('shapeName', 0, M.SHAPE_DIR .. cars.BODIES[body].name .. '.dae')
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
  return { id = o:getID(), hidden = true, body = body }
end

local function acquire(body)
  local p = M.pool[body]
  if not p then p = {}; M.pool[body] = p end
  for _, it in ipairs(p) do if not it.car then return it end end
  local it = newObject(body)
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

-- set = { [car] = true } from tiers.updatePuppets (plus forced ones); poseOf(car) -> x, y, z, dx, dy (centre)
-- cam for the pixel-skip rule
function M.update(set, poseOf, cam, night, frameT, cwOf)
  local v = config.v
  local shown = 0
  -- release cars no longer in the set (or now real)
  for car, it in pairs(M.byCar) do
    if not set[car] or car.tier == 'real' or car.removed then hide(it); M.byCar[car] = nil end
  end
  local flip = config.t.puppetFlip
  for car in pairs(set) do
    if car.tier ~= 'real' and not car.removed then
      local it = M.byCar[car]
      if not it then it = acquire(car.body or 1); it.car = car; M.byCar[car] = it end
      local x, y, z, dx, dy = poseOf(car)
      if x then
        -- ground: the road profile under the car (ground.lua) plus a small per-car correction refreshed now and
        -- then (round robin by id). Never a free ray from high up: that found overpasses and gantries.
        local refresh = frameT and (car.id + frameT) % 20 == 0
        z = ground.carZ(cwOf and cwOf(car), car, x, y, z, refresh)
        car.zDraw = z
        local o = scenetree.findObjectById(it.id)
        if o then
          if it.hidden then o:setHidden(false); it.hidden = false end
          local moved = true
          if it.x and cam then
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
            if it.color ~= car.color then
              local c = car.color or { 1, 1, 1 }
              o:setField('instanceColor', 0, string.format('%.3f %.3f %.3f 1', c[1], c[2], c[3]))
              it.color = car.color
            end
            o:updateInstanceRenderData()
            M.stats.moved = M.stats.moved + 1
          else
            M.stats.skipped = M.stats.skipped + 1
          end
          shown = shown + 1
          -- lights: brake (decelerating > 1 m/s2), indicators while changing lane, tail lights at night
          if config.t.puppetLights then
            local rx, ry = dy, -dx                      -- right of travel
            local half, back = (car.width or 1.9) * 0.4, (car.len or 4.6) * 0.5
            local bx, by = x - dx * back, y - dy * back
            local h = z + 0.8
            local braking = (car.acc or 0) < -1.0
            if braking or night then
              local c = braking and { 1, 0.05, 0.02, 1 } or { 0.6, 0.02, 0.02, 0.9 }
              world.drawSphere(bx + rx * half, by + ry * half, h, 0.09, c)
              world.drawSphere(bx - rx * half, by - ry * half, h, 0.09, c)
            end
            if car.lcT and ((frameT or 0) % 40) < 20 then
              local side = car.lcDir or 1
              local fx2, fy2 = x + dx * back, y + dy * back
              local amber = { 1, 0.55, 0.0, 1 }
              world.drawSphere(bx + rx * half * side * 1.1, by + ry * half * side * 1.1, h, 0.08, amber)
              world.drawSphere(fx2 + rx * half * side * 1.1, fy2 + ry * half * side * 1.1, h - 0.15, 0.08, amber)
            end
            if night then
              local fx2, fy2 = x + dx * back, y + dy * back
              local wc = { 1, 0.95, 0.8, 1 }
              world.drawSphere(fx2 + rx * half, fy2 + ry * half, z + 0.7, 0.1, wc)
              world.drawSphere(fx2 - rx * half, fy2 - ry * half, z + 0.7, 0.1, wc)
            end
          end
        end
      end
    end
  end
  M.stats.shown = shown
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
  local g = scenetree.findObject(M.GROUP)
  if g then g:delete() end
end

function M.count() return M.stats.shown, M.stats.objects end

return M
