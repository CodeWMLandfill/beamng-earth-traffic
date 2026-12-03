-- paints.lua: colour families at real-world shares, game paints classified into them, the soft body repainted at
-- the swap (real.repaint) through the game's live paint update.
local S = {}

function S.families_classify()
  local paints = require('hwTraffic/paints')
  local f = paints.family
  T.eq(f({ 0.95, 0.95, 0.94 }), 'white', 'white')
  T.eq(f({ 0.02, 0.02, 0.03 }), 'black', 'black')
  T.eq(f({ 0.30, 0.31, 0.32 }), 'gray', 'gray')
  T.eq(f({ 0.66, 0.67, 0.69 }), 'silver', 'light grey = silver')
  T.eq(f({ 0.45, 0.46, 0.47 }, 0.9), 'silver', 'metallic mid grey = silver')
  T.eq(f({ 0.08, 0.14, 0.32 }), 'blue', 'dark blue')
  T.eq(f({ 0.55, 0.04, 0.04 }), 'red', 'red')
  T.eq(f({ 0.06, 0.22, 0.12 }), 'green', 'green')
  T.eq(f({ 0.66, 0.58, 0.45 }), 'brown', 'beige')
  T.eq(f({ 0.85, 0.40, 0.06 }), 'yellow', 'orange counts as yellow/gold')
  T.eq(f({ 0.40, 0.10, 0.50 }), nil, 'purple has no share')
end

function S.shares_follow_the_data()
  local paints = require('hwTraffic/paints')
  paints.setGamePaints(nil)
  local sum = 0
  for _, fm in ipairs(paints.FAMILIES) do sum = sum + fm.share end
  T.near(sum, 100, 0.01, 'shares add up to 100 %')
  local n, count = 20000, {}
  for i = 0, n - 1 do
    local p = paints.pick((i + 0.5) / n)
    count[p.family] = (count[p.family] or 0) + 1
  end
  for _, fm in ipairs(paints.FAMILIES) do
    T.near(100 * (count[fm.name] or 0) / n, fm.share, 0.05, fm.name .. ' share')
  end
end

function S.game_paints_replace_the_fallback()
  local paints = require('hwTraffic/paints')
  local n = paints.setGamePaints({
    { name = 'Ivory', model = 'bastion', baseColor = { 0.93, 0.92, 0.90, 1 }, metallic = 0.1, roughness = 0.4,
      clearcoat = 1, clearcoatRoughness = 0.05 },
    { name = 'Ivory', model = 'bastion', baseColor = { 0.93, 0.92, 0.90, 1 } },   -- duplicate
    { name = 'Lilac', model = 'covet', baseColor = { 0.5, 0.3, 0.7, 1 } },         -- no family
    { name = 'Bad', model = 'covet', baseColor = 'x' },
  })
  T.eq(n, 1, 'one usable game paint')
  T.eq(paints.source, 'game', 'source game')
  T.eq(#paints.byFamily.white, 1, 'white from the game only')
  T.eq(paints.byFamily.white[1].name, 'Ivory', 'the game paint')
  T.ok(#paints.byFamily.black >= 1, 'black keeps the fallback')
  local p = paints.pick(0.01)
  T.eq(p.name, 'Ivory', 'the first slice is white')
  local g = paints.forGame(p)
  T.ok(g ~= p and g.baseColor ~= p.baseColor and g.baseColor[1] == 0.93 and g.metallic == 0.1, 'a fresh copy for the game')
  paints.setGamePaints(nil)
end

function S.load_from_game_reads_model_paints()
  local paints = require('hwTraffic/paints')
  local keep = rawget(_G, 'core_vehicles')
  rawset(_G, 'core_vehicles', { getModel = function(name)
    if name == 'bastion' then
      return { model = { paints = { ['Sterling Silver'] = { baseColor = { 0.7, 0.71, 0.72, 1.2 }, metallic = 0.9 } } },
        configs = { base = { paints = { Crimson = { baseColor = { 0.5, 0.03, 0.03, 1.2 } } } },
          gambler = { paints = {}, defaultPaint = { name = 'Opal Green', baseColor = { 0.22, 0.37, 0.33, 1.2 } } } } }
    end
    return {}
  end })
  local n = paints.loadFromGame({ 'bastion', 'nosuchcar' })
  rawset(_G, 'core_vehicles', keep)
  T.eq(n, 3, 'model paints, config paints and a config default paint')
  T.eq(paints.byFamily.green[1].name, 'Opal Green', 'a config default paint')
  T.eq(paints.forGame(paints.byFamily.green[1]).baseColor[4], 1.2, 'the game\'s 4th value kept')
  T.eq(paints.stats.models, 1, 'one model had paints')
  T.eq(paints.byFamily.silver[1].name, 'Sterling Silver', 'silver from the game')
  T.eq(paints.byFamily.red[1].model, 'bastion', 'red from a config')
  paints.setGamePaints(nil)
end

function S.cars_wear_a_paint_with_the_same_rng_draws()
  local cars = require('hwTraffic/cars')
  local r1, r2 = cars.rng(42), cars.rng(42)
  local c = cars.newCar(r1, false)
  T.ok(c.paint and c.paint.family, 'a paint with a family')
  T.eq(c.color[1], c.paint.baseColor[1], 'puppet colour is the paint colour')
  -- the draw count is unchanged: the next draw from both generators matches after one car each
  cars.newCar(r2, false)
  T.eq(r1(), r2(), 'same RNG sequence')
end

function S.repaint_recolours_once_and_falls_back()
  local real = require('hwTraffic/real')
  local config = require('hwTraffic/config')
  local paints = require('hwTraffic/paints')
  local calls = {}
  local car = { paint = paints.pick(0.5) }
  local e, veh = { vid = 9 }, {}
  -- the game has no live paint update: false, the caller adopts the soft body's colour instead
  T.eq(real.repaint(e, veh, car), false, 'no API: not repainted')
  rawset(_G, 'core_vehicle_manager', { liveUpdateVehicleColors = function(vid, v, slot, p) calls[#calls + 1] = { vid, slot, p } end })
  T.eq(real.repaint(e, veh, car), true, 'repainted')
  T.eq(#calls, 1, 'one call')
  T.eq(calls[1][1], 9, 'vehicle id')
  T.eq(calls[1][2], 1, 'body slot')
  T.eq(calls[1][3].baseColor[1], car.paint.baseColor[1], 'the car\'s paint')
  T.eq(real.repaint(e, veh, car), true, 'already wearing it')
  T.eq(#calls, 1, 'no second call for the same paint')
  config.t.recolourSoftBody = false
  T.eq(real.repaint({ vid = 10 }, veh, car), false, 'switched off')
  config.t.recolourSoftBody = true
  rawset(_G, 'core_vehicle_manager', { liveUpdateVehicleColors = function() error('boom') end })
  T.eq(real.repaint({ vid = 11 }, veh, car), false, 'an engine error is not a repaint')
  rawset(_G, 'core_vehicle_manager', nil)
end

return S
