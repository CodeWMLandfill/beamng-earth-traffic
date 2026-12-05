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

-- Every LOD 0 config of the pool on Station68 (0.9.5-test+allfixes1205 log: measured boxes len, width, height, cx, cy,
-- minZ) with its body's real bulbs (game jbeam, left side; vehicle space): the model's own lamps are taken (they fit
-- the box) and the brake spheres land on the tail bulbs, the head spheres on the head bulbs.
local POOL = {
  -- config                       box                                         tail bulb (L)            head bulb (L)
  { 'bastion_base', { 5.08, 2.13, 1.46, 0.00, 0.05, 0.02 }, { 0.661, 2.37, 0.909 }, { 0.731, -2.269, 0.722 }, centre = { 0, 2.468, 0.996 } },
  { 'covet_base', { 3.95, 1.91, 1.34, 0.00, -0.04, -0.01 }, { 0.597, 1.808, 0.646 }, { 0.6, -1.833, 0.622 } },
  { 'etk800_base_sedan', { 4.66, 2.03, 1.40, 0.00, 0.05, -0.01 }, { 0.643, 2.116, 0.88 }, { 0.733, -1.856, 0.714 } },
  { 'etk800_base_wagon', { 4.66, 2.03, 1.40, 0.00, 0.05, -0.01 }, { 0.643, 2.116, 0.88 }, { 0.733, -1.856, 0.714 } },
  { 'etki_eu_facelift', { 4.63, 1.96, 1.36, 0.00, 0.10, -0.02 }, { 0.623, 2.271, 0.678 }, { 0.595, -2.113, 0.649 } },
  { 'fullsize_fleet', { 5.34, 2.22, 1.50, 0.00, 0.25, -0.03 }, { 0.741, 2.796, 0.756 }, { 0.672, -2.26, 0.659 } },
  { 'lansdale_eu_facelift_base', { 5.10, 2.28, 1.76, 0.01, 0.11, -0.10 }, { 0.790, 2.412, 0.71 }, { 0.756, -2.149, 0.626 } },
  { 'legran_sedan_facelift_regulier', { 4.81, 1.96, 1.35, 0.00, 0.04, -0.06 }, { 0.695, 2.259, 0.68 }, { 0.686, -2.125, 0.588 } },
  { 'legran_wagon_facelift_regulier', { 4.81, 1.96, 1.34, 0.00, 0.04, -0.06 }, { 0.712, 2.219, 0.68 }, { 0.686, -2.125, 0.588 } },
  { 'midsize_dx', { 4.81, 2.00, 1.42, 0.00, 0.07, -0.02 }, { 0.594, 2.318, 0.774 }, { 0.564, -2.142, 0.66 } },
  { 'pessima_aero', { 4.53, 1.96, 1.33, 0.00, 0.07, -0.01 }, { 0.633, 2.266, 0.742 }, { 0.574, -2.036, 0.618 } },
  { 'pickup_d15', { 5.01, 2.29, 1.75, 0.01, 0.23, 0.02 }, { 0.913, 2.537, 0.953 }, { 0.705, -2.046, 0.983 } },
  { 'pickup_d25', { 5.62, 2.29, 1.75, 0.01, 0.53, 0.02 }, { 0.913, 3.15, 0.953 }, { 0.705, -2.046, 0.983 } },
  { 'pickup_d35', { 6.37, 2.54, 1.79, 0.00, 0.91, -0.01 }, { 0.913, 3.9057, 0.953 }, { 0.705, -2.046, 0.983 } },
  { 'roamer_base', { 5.31, 2.21, 1.81, 0.00, 0.33, 0.05 }, { 0.875, 2.642, 0.988 }, { 0.681, -2.262, 0.971 } },
  { 'roamer_base_facelift', { 5.08, 2.21, 1.78, 0.00, 0.21, 0.01 }, { 0.875, 2.642, 0.988 }, { 0.681, -2.262, 0.971 } },
  { 'roamer_ext', { 5.53, 2.21, 1.83, 0.00, 0.44, 0.03 }, { 0.875, 3.123, 0.988 }, { 0.681, -2.262, 0.971 } },
  { 'sunburst2_eu_sedan_aero', { 4.37, 1.97, 1.43, 0.00, 0.03, -0.03 }, { 0.607, 2.061, 0.777 }, { 0.656, -1.839, 0.617 } },
  { 'van_delivery', { 5.52, 2.41, 2.12, 0.01, 0.55, -0.03 }, { 0.955, 3.13, 0.95 }, { 0.754, -1.973, 0.958 } },
  { 'van_beamcom', { 5.58, 2.41, 2.40, 0.01, 0.54, -0.04 }, { 0.955, 3.13, 0.95 }, { 0.754, -1.973, 0.958 } },
  { 'vivace_base', { 4.36, 2.04, 1.43, 0.00, -0.04, 0.01 }, { 0.704, 1.887, 0.86 }, { 0.733, -1.963, 0.714 } },
  { 'wendover_facelift_base', { 5.04, 2.10, 1.46, 0.00, 0.05, -0.08 }, { 0.659, 2.377, 0.66 }, { 0.587, -2.334, 0.647 } },
  -- ardente: its rear running lamp slot (brakelight_L) is a lowhighbeam; the brake is taillight_L (brakelights)
  { 'ardente_standard', { 4.10, 1.95, 1.40, 0.00, -0.05, 0.0 }, { 0.589, 1.806, 0.776 }, { 0.74, -1.904, 0.677 },
    running = { 0.729, 1.645, 0.811 } },
}

local function spot(func, x, y, z) return { func = func, mesh = 'SPOTLIGHT', idRef = 0, baseTranslationGlobal = { x = x, y = y, z = z } } end

function S.every_pool_config_gets_its_own_bulbs()
  config.t.puppetLights = true
  for _, c in ipairs(POOL) do
    local b, t, h = c[2], c[3], c[4]
    local props = { spot('lowhighBrake_filament', t[1], t[2], t[3]), spot('lowhighBrake_filament', -t[1], t[2], t[3]),
      spot('lowhighbeam_filament', h[1], h[2], h[3]), spot('lowhighbeam_filament', -h[1], h[2], h[3]) }
    if c.centre then props[#props + 1] = spot('lowhighBrake', c.centre[1], c.centre[2], c.centre[3]) end
    if c.running then
      props[1].func, props[2].func = 'brakelights', 'brakelights'
      props[#props + 1] = spot('lowhighbeam', c.running[1], c.running[2], c.running[3])
      props[#props + 1] = spot('lowhighbeam', -c.running[1], c.running[2], c.running[3])
    end
    local lamps = nearbuild.lampsOf({ props = props, nodes = {} })
    local body = { name = c[1], box = { len = b[1], width = b[2], height = b[3], cx = b[4], cy = b[5], minZ = b[6] },
      carLen = b[1] * 0.92, carW = b[2], h = b[3], tailZ = 0.9, headZ = 0.8 }
    local lay = nearmodels.lampLayout(body.box, lamps, nil)
    T.ok(lay.ownRear and lay.ownFront, c[1] .. ': its own lamps fit its box')
    nearbuild.lamps[c[1] .. '_a'] = lamps
    local car, poseOf = setup(body, { 0.28, 0.96 })
    local o = frame(car, poseOf, true)                    -- braking at night: brake and head spheres
    local nb, nh = 0, 0
    for _, s in ipairs(spheres) do
      local xm, ym, zm = toModel(o, s[1], s[2], s[3])
      local want = isBrake(s) and t or (s[5] and s[5][3] > 0.5) and h or nil
      if want then
        if isBrake(s) then nb = nb + 1 else nh = nh + 1 end
        local d = math.sqrt((math.abs(xm) - want[1]) ^ 2 + (ym - want[2]) ^ 2 + (zm - want[3]) ^ 2)
        T.ok(d < 0.02, string.format('%s: lamp %.3f m from its bulb (%.2f, %.2f, %.2f)', c[1], d, xm, ym, zm))
      end
    end
    T.eq(nb, 2, c[1] .. ': two brake lamps')
    T.eq(nh, 2, c[1] .. ': two head lamps')
    nearbuild.lamps[c[1] .. '_a'] = nil
  end
end

return S
