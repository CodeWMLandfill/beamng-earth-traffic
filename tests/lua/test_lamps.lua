-- Brake lights (and the other lamp spheres) on the LOD 0 / LOD 1 model cars (Aidan, 2026-12-05, 0.9.5-test drive:
-- "Can you fix these brake light issues": on a white SUV model the red brake dots sat on the side of the car and
-- floated in the air behind it). The oracle here is the mesh as the engine was told to draw it: the position, rotation
-- and scale handed to the TSStatic. Every brake lamp must sit on that mesh's rear face, at a tail-lamp height, one on
-- each side; a model that is hidden or still nearly see-through shows none.
local S = {}

require('engine_stub')
local config = require('hwTraffic/config')
local world = require('hwTraffic/world')
local nearmodels = require('hwTraffic/nearmodels')
local nearbuild = require('hwTraffic/nearbuild')
local guard = require('hwTraffic/contactguard')

-- the object's transform as the engine got it (the stub keeps only the position)
local Obj
local function hook()
  local o = createObject('TSStatic')
  Obj = getmetatable(o)
  o:delete()
  Obj.setPosRot = function(self, x, y, z, qx, qy, qz, qw)
    self.pos = vec3(x, y, z); self.q = { qx, qy, qz, qw }
  end
end
hook()

-- world point -> the model's own frame (before its scale), through the object's transform
local function toModel(o, px, py, pz)
  local yaw = 2 * math.atan2(o.q[3], o.q[4])
  local exX, exY = math.cos(yaw), math.sin(yaw)          -- model +X in the world
  local eyX, eyY = -math.sin(yaw), math.cos(yaw)         -- model +Y in the world
  local sc = o.scale or vec3(1, 1, 1)
  local dx, dy = px - o.pos.x, py - o.pos.y
  return (dx * exX + dy * exY) / sc.x, (dx * eyX + dy * eyY) / sc.y, pz - o.pos.z
end

local spheres
local realSphere = world.drawSphere
local function capture() spheres = {}; world.drawSphere = function(x, y, z, r, c) spheres[#spheres + 1] = { x, y, z, r, c } end end
local function release() world.drawSphere = realSphere end

local BRAKE = { 1, 0.05, 0.02, 1 }
local function isBrake(s) return s[5] and math.abs(s[5][1] - BRAKE[1]) < 1e-6 and math.abs(s[5][2] - BRAKE[2]) < 1e-6 end

-- the game's simplified models as the mod measures them (getObjBox: X = width, Y = length, the car faces -Y), with
-- box centres off the origin as real files have; car.len = the micro model's length (the lookalike's), which the mesh
-- is stretched to (clamped to 0.85-1.15)
local BODIES = {
  { name = 'roamer', box = { len = 5.31, width = 2.21, height = 1.81, cx = 0.0, cy = 0.33, minZ = 0.05 },
    carLen = 4.75, carW = 1.88, h = 1.84, tailZ = 1.10, headZ = 0.98 },
  { name = 'pessima', box = { len = 4.53, width = 1.96, height = 1.33, cx = 0.0, cy = 0.07, minZ = -0.01 },
    carLen = 5.05, carW = 1.80, h = 1.43, tailZ = 0.86, headZ = 0.74 },
  { name = 'pickup_crew', box = { len = 6.37, width = 2.54, height = 1.79, cx = 0.0, cy = 0.91, minZ = -0.01 },
    carLen = 5.55, carW = 2.0, h = 1.88, tailZ = 1.0, headZ = 1.08 },
  { name = 'van', box = { len = 5.5, width = 2.05, height = 2.3, cx = 0.0, cy = 0.2, minZ = 0.0 },
    carLen = 5.35, carW = 2.0, h = 2.08, tailZ = 1.1, headZ = 1.0 },
  { name = 'covet', box = { len = 3.9, width = 1.68, height = 1.45, cx = 0.0, cy = -0.05, minZ = 0.0 },
    carLen = 4.05, carW = 1.68, h = 1.45, tailZ = 0.98, headZ = 0.76 },
}
local HEADINGS = { { 0, 1 }, { 1, 0 }, { 0.6, -0.8 }, { -0.28, 0.96 } }

local nextId = 0
local function setup(b, heading, opts)
  opts = opts or {}
  nearmodels.clear()
  nearmodels.shapes = {}
  nearmodels.levels[1].byCar, nearmodels.levels[1].ghosts = {}, {}
  nearmodels.byCar = nearmodels.levels[1].byCar
  local shape = '/settings/hwTraffic/near/' .. b.name .. '_a_test.dae'
  local box = { ok = true }
  for k, v in pairs(b.box) do box[k] = v end
  nearmodels.shapes[shape] = box
  nextId = nextId + 1
  local car = { id = nextId, len = b.carLen, width = b.carW, acc = opts.acc or -3.0, v = 20, s = 100,
    variant = { name = 'suv', len = b.carLen, width = b.carW, height = b.h, tailZ = b.tailZ, headZ = b.headZ },
    near = { config = b.name .. '_a', shape = shape, model = 'simple_traffic' }, fadeSkip = not opts.fade }
  local pose = { 200, -40, 12, heading[1], heading[2] }
  local poseOf = function() return pose[1], pose[2], pose[3], pose[4], pose[5], car.s end
  return car, poseOf, pose
end

local function frame(car, poseOf, night)
  capture()
  local ok, err = pcall(nearmodels.update, { [car] = true }, poseOf, { x = 150, y = -60, z = 14 }, night, 7, nil)
  release()
  if not ok then error(err, 0) end
  local it = nearmodels.byCar[car]
  return it and scenetree.findObjectById(it.id), it
end

-- every brake sphere on the drawn mesh's rear face, at tail-lamp height, one on each side
local function checkRear(b, o, label)
  local box = b.box
  local rearY = box.cy + box.len / 2                       -- the model faces -Y: its rear is +Y
  local n, left, right = 0, 0, 0
  for _, s in ipairs(spheres) do
    if isBrake(s) then
      n = n + 1
      local xm, ym, zm = toModel(o, s[1], s[2], s[3])
      T.ok(ym > rearY - 0.25 and ym < rearY + 0.12, string.format('%s: brake lamp %.2f m from the drawn rear face '
        .. '(inside the car or floating behind it)', label, ym - rearY))
      local off = math.abs(xm - box.cx)
      T.ok(off > 0.2 * box.width and off < 0.5 * box.width + 0.05, string.format(
        '%s: brake lamp %.2f m from the centre line of a %.2f m wide car', label, off, box.width))
      T.ok(zm > box.minZ + 0.35 and zm < box.minZ + box.height - 0.2, string.format(
        '%s: brake lamp at %.2f m on a %.2f m tall car', label, zm - box.minZ, box.height))
      if xm > box.cx then left = left + 1 else right = right + 1 end
    end
  end
  T.eq(n, 2, label .. ': two brake lamps')
  T.ok(left == 1 and right == 1, label .. ': one on each side')
end

function S.brake_lamps_sit_on_the_drawn_models_rear_for_every_body()
  config.t.puppetLights = true
  guard.clear()
  for _, b in ipairs(BODIES) do
    for _, h in ipairs(HEADINGS) do
      local car, poseOf = setup(b, h)
      local o = frame(car, poseOf, false)
      T.ok(o and o.q, b.name .. ': drawn')
      checkRear(b, o, string.format('%s heading (%.2f, %.2f)', b.name, h[1], h[2]))
    end
  end
end

-- the mesh moves only when the move shows on screen (pixel skip); its lamps stay on it, not on the newer pose
function S.brake_lamps_stay_on_the_mesh_when_its_move_is_skipped()
  config.t.puppetLights = true
  local b = BODIES[1]
  local car, poseOf, pose = setup(b, { 0, 1 })
  frame(car, poseOf, false)
  pose[2] = pose[2] + 0.004                              -- under a pixel from 50 m: the mesh is not moved
  local o = frame(car, poseOf, false)
  checkRear(b, o, 'after a skipped move')
  -- and when it does move, they follow
  pose[2] = pose[2] + 3
  o = frame(car, poseOf, false)
  checkRear(b, o, 'after a real move')
end

-- a model that is still nearly see-through (fading in) or hidden shows no lamps: they would hang in the air
function S.no_lamps_on_a_hidden_or_see_through_model()
  config.t.puppetLights = true
  local b = BODIES[1]
  local car, poseOf = setup(b, { 0, 1 })
  frame(car, poseOf, false)
  local it = nearmodels.byCar[car]
  local function brakes()
    local nb = 0
    for _, s in ipairs(spheres) do if isBrake(s) then nb = nb + 1 end end
    return nb
  end
  -- statics that do not fade (fadeStatic 'off', the default) are drawn whole at once: their lamps show
  local was = config.t.fadeStatic
  config.t.fadeStatic = 'off'
  it.a, it.fadeDir = 0.05, 1
  frame(car, poseOf, false)
  T.eq(brakes(), 2, 'a model that does not fade is whole: lamps on')
  -- statics that fade (distance / instance alpha): nearly see-through, no lamps; mostly there, lamps
  for _, mode in ipairs({ 'distance', 'instance' }) do
    config.t.fadeStatic = mode
    it.a, it.fadeDir = 0.05, 1
    frame(car, poseOf, false)
    T.eq(brakes(), 0, mode .. ': no brake lamps on a model at 5 % alpha')
    it.a, it.fadeDir = 0.45, 1
    frame(car, poseOf, false)
    T.eq(brakes(), 0, mode .. ': none at 45 %')
    it.a, it.fadeDir = 0.8, 1
    frame(car, poseOf, false)
    T.eq(brakes(), 2, mode .. ': lamps at 80 %')
  end
  config.t.fadeStatic = was
  -- hidden by the contact guard
  local hits = guard.hits
  guard.hits = function() return true end
  it.a, it.fadeDir = 1, nil
  frame(car, poseOf, false)
  guard.hits = hits
  T.eq(#spheres, 0, 'no lamps on a hidden model')
end

-- the model's own lamp positions (its jbeam brake-light props, read from the vehicle data) when it has them
function S.brake_lamps_use_the_models_own_lamp_positions()
  config.t.puppetLights = true
  local b = BODIES[1]
  local cfg = b.name .. '_a'
  -- the game's vehicle data as on Station68 (probe 2026-12-05): no lamp props of the body's own; each lamp is a bulb
  -- slot holding one SPOTLIGHT prop at baseTranslationGlobal (vehicle space: -Y forward, +X left); roamer tail bulbs
  -- (+-0.875, 2.642, 0.988), headlight bulbs at the front; idRef only makes it follow the body
  local vdata = {
    flexbodies = { { mesh = 'traffic_roamer_body' } },
    nodes = { [0] = { name = 'r1', pos = { x = 0.6, y = 2.2, z = 0.7 } }, [1] = { name = 'f1', pos = { x = 0.6, y = -2.0, z = 0.7 } } },
    props = {
      { func = 'lowhighBrake_filament', mesh = 'SPOTLIGHT', idRef = 0,
        baseTranslationGlobal = { x = 0.875, y = 2.642, z = 0.988 } },
      { func = 'lowhighBrake_filament', mesh = 'SPOTLIGHT', idRef = 0,
        baseTranslationGlobal = { x = -0.875, y = 2.642, z = 0.988 } },
      { func = 'lowhighbeam_filament', mesh = 'SPOTLIGHT', idRef = 1, idX = 0, idY = 1, baseTranslationGlobal = { x = 0.70, y = -2.30, z = 0.90 } },
      { func = 'lowhighbeam_filament', mesh = 'SPOTLIGHT', idRef = 1, idX = 0, idY = 1, baseTranslationGlobal = { x = -0.70, y = -2.30, z = 0.90 } },
      { mesh = 'traffic_roamer_wheels_01a', idRef = 0 },
      -- the third brake light, high on the centre line and further back: not one of the pair
      { func = 'lowhighBrake', mesh = 'SPOTLIGHT', idRef = 0, baseTranslationGlobal = { x = 0.0, y = 2.70, z = 1.75 } },
      -- a rear running lamp that is not a brake lamp (ardente's brakelight_L slot is a lowhighbeam), further out
      { func = 'lowhighbeam', mesh = 'SPOTLIGHT', idRef = 0, baseTranslationGlobal = { x = 0.95, y = 2.75, z = 0.9 } },
    },
  }
  local lamps = nearbuild.lampsOf(vdata)
  T.ok(lamps and lamps.brake and #lamps.brake >= 2 and #lamps.head == 2, 'the rear and front lamps read from the vehicle data')
  nearbuild.lamps[cfg] = lamps
  local car, poseOf = setup(b, { 0.6, -0.8 })
  local o = frame(car, poseOf, false)
  local n = 0
  for _, s in ipairs(spheres) do
    if isBrake(s) then
      n = n + 1
      local xm, ym, zm = toModel(o, s[1], s[2], s[3])
      T.near(math.abs(xm), 0.875, 0.03, 'at the lamp, across')
      T.ok(ym > 2.642 - 0.02 and ym < 2.642 + 0.02, string.format('at the lamp, along: %.2f', ym))
      T.near(zm, 0.988, 0.03, 'at the lamp, height')
    end
  end
  T.eq(n, 2, 'two brake lamps')
  nearbuild.lamps[cfg] = nil
end

return S
