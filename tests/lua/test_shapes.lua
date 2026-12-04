-- Puppet meshes (shapes.lua, tools/make_meshes.py): every variant has its files, variants follow their shares, a
-- car keeps one variant whose size it takes, puppets use that variant's mesh (and switch files with the LOD switch),
-- the lineup places every variant and clears them again, impostor pseudo-cars get a fixed look.
local S = {}

local function exists(p)
  local f = io.open(p, 'r')
  if f then f:close(); return true end
  return false
end

function S.every_variant_has_its_files()
  local shapes = require('hwTraffic/shapes')
  local dir = HW_ROOT .. '/mod/art/shapes/hwTraffic/'
  local bodies = {}
  for _, v in ipairs(shapes.VARIANTS) do
    T.ok(exists(dir .. v.name .. '.dae'), 'missing ' .. v.name .. '.dae')
    T.ok(exists(dir .. v.name .. '_lod.dae'), 'missing ' .. v.name .. '_lod.dae')
    T.ok(v.len > 3 and v.width > 1.5 and v.height > 1.2, 'sane size: ' .. v.name)
    T.ok(v.tris < 1400 and v.trisLow < 300, 'triangle budget: ' .. v.name)
    bodies[v.body] = (bodies[v.body] or 0) + v.share
  end
  for b = 1, 5 do T.near(bodies[b] or 0, 1, 0.011, 'shares of body ' .. b .. ' add up to 1') end
  -- the probe P9 candidates (cars.BODIES names) are still there
  for _, b in ipairs(require('hwTraffic/cars').BODIES) do T.ok(exists(dir .. b.name .. '.dae'), 'P9 mesh ' .. b.name) end
end

function S.pick_follows_shares()
  local shapes = require('hwTraffic/shapes')
  for body, list in pairs(shapes.byBody) do
    local n, got = 1000, {}
    for i = 0, n - 1 do
      local v = shapes.pick(body, (i + 0.5) / n)
      T.eq(v.body, body, 'pick stays in its body type')
      got[v.name] = (got[v.name] or 0) + 1
    end
    for _, v in ipairs(list) do T.near((got[v.name] or 0) / n, v.share, 0.011, 'share of ' .. v.name) end
  end
end

function S.cars_take_their_variant_size()
  local cars = require('hwTraffic/cars')
  local r = cars.rng(7)
  local seen = {}
  for i = 1, 400 do
    local c = cars.newCar(r, i % 25 == 0)
    T.ok(c.variant and c.variant.body == c.body, 'variant matches body')
    T.ok(math.abs(c.len - c.variant.len) <= 0.2 + 1e-9, 'length near the variant: ' .. c.len .. ' vs ' .. c.variant.len)
    T.eq(c.width, c.variant.width, 'width from the variant')
    T.eq(cars.variantFor(c), c.variant, 'variant fixed by id')
    seen[c.variant.name] = true
  end
  local n = 0
  for _ in pairs(seen) do n = n + 1 end
  T.ok(n >= 9, 'most variants show up in 400 cars: ' .. n)
end

function S.puppets_use_variant_mesh_and_lod_switch()
  local E = require('engine_stub')
  local config = require('hwTraffic/config')
  local cars = require('hwTraffic/cars')
  local puppets = require('hwTraffic/puppets')
  local r = cars.rng(3)
  local set, list = {}, {}
  for i = 1, 30 do
    local c = cars.newCar(r, false)
    c.tier = 'puppet'
    set[c] = true
    list[#list + 1] = c
  end
  local function poseOf(c) return c.id * 10, 50, 0, 0, 1 end
  local cam = { x = 0, y = 0, z = 2 }
  config.t.puppetLodShapes = false
  -- new objects are made a few a frame (owner 2026-12-03: lag spikes on the first load): 30 cars take 8 frames
  local per = config.v.newObjectsPerFrame
  puppets.update(set, poseOf, cam, false, 1, nil)
  T.eq(puppets.stats.shown, per, 'first frame: newObjectsPerFrame cars drawn')
  for f = 2, math.ceil(#list / per) do puppets.update(set, poseOf, cam, false, f, nil) end
  T.eq(puppets.stats.shown, #list, 'all drawn after a few frames')
  for _, c in ipairs(list) do
    local it = puppets.byCar[c]
    T.eq(it.shape, puppets.SHAPE_DIR .. c.variant.name .. '.dae', 'one-level mesh of its variant')
    local o = E.objects[it.id]
    T.eq(o.fields.shapeName, it.shape, 'TSStatic shape')
    local want = c.len / c.variant.len
    if math.abs(want - 1) >= 0.005 then T.near(o.scale.y, want, 1e-6, 'stretched to the car length') end
  end
  config.t.puppetLodShapes = true
  for f = 20, 20 + math.ceil(#list / per) do puppets.update(set, poseOf, cam, false, f, nil) end
  for _, c in ipairs(list) do
    T.eq(puppets.byCar[c].shape, puppets.SHAPE_DIR .. c.variant.name .. '_lod.dae', 'two-level mesh after the switch')
  end
  -- the old objects went back to their pools hidden
  local hidden = 0
  for shape, p in pairs(puppets.pool) do
    if not shape:find('_lod') then for _, it in ipairs(p) do if it.hidden and not it.car then hidden = hidden + 1 end end end
  end
  T.eq(hidden, #list, 'one-level objects released')
  -- a corridor unload hides every object and keeps it (no create burst on the next corridor, 2026-12-03)
  local objs, created = puppets.stats.objects, puppets.stats.created
  puppets.hideAll()
  T.eq(next(puppets.byCar), nil, 'no car holds an object after hideAll')
  T.eq(puppets.stats.objects, objs, 'objects kept')
  for _, p in pairs(puppets.pool) do for _, it in ipairs(p) do T.ok(it.hidden and not it.car, 'hidden and free') end end
  for f = 40, 40 + math.ceil(#list / per) do puppets.update(set, poseOf, cam, false, f, nil) end
  T.eq(puppets.stats.shown, #list, 'all drawn again')
  T.eq(puppets.stats.created, created, 'from the kept objects: none created')
  config.t.puppetLodShapes = false
  puppets.clear()
end

function S.lineup_places_every_variant()
  local E = require('engine_stub')
  local shapes = require('hwTraffic/shapes')
  local lineup = require('hwTraffic/lineup')
  E.player = E.newVehicle(vec3(0, 0, 0), vec3(0, 1, 0), 0)
  T.ok(lineup.show(nil), 'beside: ' .. tostring(lineup.error))
  T.eq(lineup.count(), 2 * #shapes.VARIANTS, 'two rows')
  local lod = 0
  for _, it in ipairs(lineup.items) do
    local o = E.objects[it.id]
    T.ok(o and o.pos and o.pos.x > 5, 'to the right of the player')
    if o.fields.shapeName:find('_lod%.dae$') then lod = lod + 1 end
  end
  T.eq(lod, #shapes.VARIANTS, 'one row of two-level files')
  T.ok(lineup.show(150), 'ahead')
  for _, it in ipairs(lineup.items) do T.ok(E.objects[it.id].pos.y >= 149, 'across the road ahead') end
  lineup.repaint()
  lineup.update({ x = 0, y = 0, z = 2 })
  lineup.clear()
  T.eq(lineup.count(), 0, 'cleared')
  for _, o in pairs(E.objects) do T.ok(o.cls ~= 'TSStatic', 'no TSStatic left') end
end

function S.impostor_pseudo_cars_keep_their_look()
  local impostors = require('hwTraffic/impostors')
  local counts = {}
  for i = 1, 60 do
    for k = 1, 30 do
      local v, c = impostors.pseudoLook(i, k)
      local v2, c2 = impostors.pseudoLook(i, k)
      T.ok(v == v2 and c == c2, 'same look every frame')
      T.ok(v and c and #c == 3, 'variant and paint')
      counts[v.body] = (counts[v.body] or 0) + 1
    end
  end
  for b = 1, 5 do T.ok((counts[b] or 0) > 0, 'body ' .. b .. ' appears') end
  T.ok(counts[1] > counts[3], 'cars outnumber pickups')
end

return S
