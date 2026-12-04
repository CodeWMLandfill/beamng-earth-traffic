-- 0.9 fades on the fake engine (named to run last: it loads the engine stub's globals). A car going LOD 0 -> LOD 1
-- cross-fades: the LOD 0 object fades out where the car is while the LOD 1 object (the same config simplified,
-- placed by the same box) fades in; the soft body fades in at a swap; fades off = the old instant change.
local S = {}

function S.lod0_to_lod1_cross_fades_on_the_same_spot()
  local E = require('engine_stub')
  local config = require('hwTraffic/config')
  local fade = require('hwTraffic/fade')
  local nearmodels = require('hwTraffic/nearmodels')
  local nearbuild = require('hwTraffic/nearbuild')
  local shapes = require('hwTraffic/shapes')
  config.t.fadeMode, config.v.fade_s, config.t.nearTier, config.t.lod1FromNear = 'auto', 0.5, true, true
  config.t.fadeStatic = 'distance'      -- the mechanism (the engine ignores it, run 20261203; default is 'off')
  nearmodels.clear()
  nearmodels.materialsOk = true
  config.t.loadShapesAnytime = true    -- shape loading gate: test_near.unloaded_shape_waits_for_a_calm_moment
  local l0, l1 = '/settings/hwTraffic/near/c1_x.dae', '/settings/hwTraffic/near/c1_x_l1v1.dae'
  nearmodels.byVariant = { [shapes.VARIANTS[1].name] = { { config = 'c1', shape = l0, model = 'simple_traffic' } } }
  nearbuild.lod1.c1 = { shape = l1, prof = { len = 4.6, width = 1.9, height = 1.4, cx = 0, cy = 0.1, minZ = 0 } }
  local car = { id = 7, s = 60, lane = 0, lat = 0, v = 0, len = 4.6, width = 1.9, variant = shapes.VARIANTS[1], color = { 1, 0, 0 }, tier = 'near' }
  local cam = { x = 0, y = 0, z = 2, fx = 0, fy = 1, fz = 0, cosHalfFov = 0.5 }
  local function poseOf() return 0, 60, 0, 0, 1 end
  local function frame(near, far)
    E.frame = E.frame + 1
    nearmodels.update(near, poseOf, cam, false, E.frame)
    nearmodels.updateFar(far, poseOf, cam, false, E.frame)
  end
  local function objOf(L) local it = nearmodels.levels[L].byCar[car]; return it and scenetree.findObjectById(it.id), it end
  -- LOD 0 appears: fades in
  frame({ [car] = true }, {})
  local o0, it0 = objOf(1)
  T.ok(o0 and not o0.hidden, 'LOD 0 object shown')
  T.eq(o0.fields.alphaFadeEnable, '1', 'fading in: the fade fields are on')
  for _ = 1, 40 do frame({ [car] = true }, {}) end
  T.eq(it0.a, 1, "fully in after fade_s")
  T.eq(o0.fields.alphaFadeEnable, '0', 'fade fields off again at full alpha')
  -- LOD 0 -> LOD 1
  T.ok(nearmodels.canDrawFar(car), 'a LOD 1 model made from LOD 0 is ready for the car')
  for _ = 1, 15 do frame({}, { [car] = true }) end
  local o1, it1 = objOf(2)
  T.ok(o1 and not o1.hidden and not o0.hidden, 'both drawn half way')
  T.ok(it0.ghost and it0.a > 0.3 and it0.a < 0.7, 'LOD 0 fading out: ' .. tostring(it0.a))
  T.ok(it1.a > 0.3 and it1.a < 0.7, 'LOD 1 fading in: ' .. tostring(it1.a))
  T.near(it0.a + it1.a, 1, 0.05, 'a cross-fade')
  T.eq(o1.fields.shapeName, l1, 'LOD 1 draws the simplified file')
  T.near(o0.pos.x, o1.pos.x, 1e-9, 'same spot x'); T.near(o0.pos.y, o1.pos.y, 1e-9, 'same spot y')
  -- the alpha the engine will draw at (Torque's distance fade)
  local d = math.sqrt((o1.pos.x - cam.x) ^ 2 + (o1.pos.y - cam.y) ^ 2 + (o1.pos.z - cam.z) ^ 2)
  local s, e = tonumber(o1.fields.alphaFadeStart), tonumber(o1.fields.alphaFadeEnd)
  T.near(1 - (d - s) / (e - s), it1.a, 0.05, 'the fields give the alpha')
  for _ = 1, 30 do frame({}, { [car] = true }) end
  T.ok(o0.hidden, 'LOD 0 hidden after the fade')
  T.eq(it1.a, 1, 'LOD 1 fully in')
  -- fades off: the old instant change
  config.t.fadeMode = 'off'
  frame({ [car] = true }, {})
  T.ok(o1.hidden, 'fades off: LOD 1 gone at once')
  config.t.fadeMode = 'auto'
  -- a soft body fades in at the swap and is put back to full alpha when it leaves
  local veh = E.newVehicle(vec3(0, 60, 0), vec3(0, 1, 0), 0)
  fade.vehicleIn(veh.id)
  T.eq(veh.alpha, 0, 'soft body starts invisible')
  fade.update(0.25)
  T.near(veh.alpha, 0.5, 1e-9, 'half way')
  fade.update(0.3)
  T.eq(veh.alpha, 1, 'in')
  fade.vehicleIn(veh.id)
  fade.vehicleDone(veh.id)
  T.eq(veh.alpha, 1, 'unbound mid-fade: back to full')
  nearmodels.clear()
  config.t.fadeStatic = 'off'
end

-- fadeStatic 'off' (the default since run 20261203): no TSStatic alpha. LOD 0 -> LOD 1 is a swap of the same outline
-- with the two never drawn together for more than one frame; a static leaving for a soft body / impostor stays solid
-- under it for fade_s, then hides. 'instance' puts the alpha in instanceColor.
function S.static_fades_off_overlap_without_doubles()
  local E = require('engine_stub')
  local config = require('hwTraffic/config')
  local nearmodels = require('hwTraffic/nearmodels')
  local nearbuild = require('hwTraffic/nearbuild')
  local shapes = require('hwTraffic/shapes')
  config.t.fadeMode, config.v.fade_s, config.t.nearTier, config.t.lod1FromNear = 'auto', 0.5, true, true
  config.t.fadeStatic = 'off'
  nearmodels.clear()
  nearmodels.materialsOk = true
  local l0, l1 = '/settings/hwTraffic/near/c2_x.dae', '/settings/hwTraffic/near/c2_x_l1v1.dae'
  nearmodels.byVariant = { [shapes.VARIANTS[1].name] = { { config = 'c2', shape = l0, model = 'simple_traffic' } } }
  nearbuild.lod1.c2 = { shape = l1, prof = { len = 4.6, width = 1.9, height = 1.4, cx = 0, cy = 0.1, minZ = 0 } }
  local car = { id = 8, s = 60, lane = 0, lat = 0, v = 0, len = 4.6, width = 1.9, variant = shapes.VARIANTS[1], color = { 0, 0, 1 }, tier = 'near' }
  local cam = { x = 0, y = 0, z = 2, fx = 0, fy = 1, fz = 0, cosHalfFov = 0.5 }
  local function poseOf() return 0, 60, 0, 0, 1 end
  local function frame(near, far)
    E.frame = E.frame + 1
    nearmodels.update(near, poseOf, cam, false, E.frame)
    nearmodels.updateFar(far, poseOf, cam, false, E.frame)
  end
  local function objOf(L) local it = nearmodels.levels[L].byCar[car]; return it and scenetree.findObjectById(it.id), it end
  frame({ [car] = true }, {})
  local o0, it0 = objOf(1)
  T.ok(o0 and not o0.hidden, 'LOD 0 shown')
  T.eq(it0.a, 1, 'at full alpha at once')
  T.ok(o0.fields.alphaFadeEnable ~= '1', 'no distance-fade fields')
  -- LOD 0 -> LOD 1: never both drawn after the first frame
  frame({}, { [car] = true })
  frame({}, { [car] = true })
  local o1 = objOf(2)
  T.ok(o1 and not o1.hidden, 'LOD 1 shown')
  T.ok(o0.hidden, 'LOD 0 hidden once LOD 1 covers the car (no doubled car)')
  -- LOD 1 -> soft body (the car leaves every static set): the LOD 1 object stays solid for fade_s, then hides
  car.tier = 'real'
  frame({}, {})
  T.ok(not o1.hidden, 'stays under the soft body fading in')
  for _ = 1, 40 do frame({}, {}) end
  T.ok(o1.hidden, 'hidden after fade_s')
  -- 'instance': the alpha goes into instanceColor
  car.tier = 'near'
  config.t.fadeStatic = 'instance'
  frame({ [car] = true }, {})
  local oi = objOf(1)
  T.ok(oi.fields.instanceColor and oi.fields.instanceColor:match(' 0%.%d+$'), 'instanceColor alpha < 1 while fading in: '
    .. tostring(oi.fields.instanceColor))
  for _ = 1, 40 do frame({ [car] = true }, {}) end
  T.ok(oi.fields.instanceColor:match(' 1%.00$'), 'back to 1: ' .. tostring(oi.fields.instanceColor))
  config.t.fadeStatic = 'off'
  nearmodels.clear()
end

function S.impostor_colours_take_the_fade()
  local impostors = require('hwTraffic/impostors')
  local c = { 0.5, 0.5, 0.5, 1 }
  T.eq(impostors.faded(c), c, 'full alpha: the shared colour as it is')
end

return S
