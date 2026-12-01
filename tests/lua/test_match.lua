-- 0.6: the stand-in for a model car is chosen by look (match.lua), the semi included (our own pool, fleet.lua).
-- Aidan, 2026-12-01: "a semi-truck gets replaced with a pickup truck ... or sedan gets replaced with a pickup truck".
local S = {}

local function V(name)
  for _, v in ipairs(require('hwTraffic/shapes').VARIANTS) do if v.name == name then return v end end
end
local function entry(name, state, extra)
  local v = V(name)
  local e = { variant = v, len = v.len, height = v.height, state = state or 'standby' }
  for k, x in pairs(extra or {}) do e[k] = x end
  return e
end
local function car(name, extra)
  local v = V(name)
  local c = { id = 1, variant = v, len = v.len, body = v.body }
  for k, x in pairs(extra or {}) do c[k] = x end
  return c
end

function S.classify_from_style_then_size()
  local match = require('hwTraffic/match')
  T.eq(match.classify({ style = 'Semi Truck', len = 6.6, height = 3.8 }).variant.name, 'truck', 'semi by style')
  T.eq(match.classify({ style = 'Pickup', len = 5.6, height = 1.9 }).variant.name, 'pickup', 'pickup by style')
  T.eq(match.classify({ style = 'Minivan', len = 5.0, height = 1.75 }).variant.name, 'van_mini', 'minivan by style')
  T.eq(match.classify({ style = 'Wagon', len = 4.8, height = 1.45 }).variant.name, 'sedan_wagon', 'wagon by style')
  T.eq(match.classify({ style = 'Sedan', len = 5.3, height = 1.44 }).variant.name, 'sedan_full', 'long sedan by size')
  local k = match.classify({ len = 4.7, height = 1.85 })
  T.eq(k.body, 2, 'no style: tall car is an SUV')
  T.eq(k.by, 'size', 'marked as a size guess')
  T.eq(match.classify({ len = 18, height = 4 }).body, 5, 'no style: 18 m is a semi')
  T.eq(match.classify({ variant = 'van' }).variant.name, 'van', 'given variant kept')
end

function S.semi_never_swaps_with_anything_else()
  local match = require('hwTraffic/match')
  local pool = { entry('sedan'), entry('pickup'), entry('van') }
  local e, k = match.best(car('truck'), pool, true)
  T.eq(e, nil, 'no stand-in for a semi, even forced')
  T.eq(k, math.huge, 'cost never')
  T.eq(match.best(car('sedan'), { entry('truck') }, true), nil, 'no semi for a sedan, even forced')
  local semi = entry('truck')
  T.eq(match.best(car('truck'), { entry('sedan'), semi }), semi, 'the semi for the semi')
end

function S.best_prefers_same_look_and_waits_without_one()
  local match = require('hwTraffic/match')
  local sedan, wagon, pickup = entry('sedan'), entry('sedan_wagon'), entry('pickup')
  T.eq(match.best(car('sedan'), { pickup, wagon, sedan }), sedan, 'same variant first')
  T.eq(match.best(car('sedan'), { pickup, wagon }), wagon, 'same type next')
  local e, k, why = match.best(car('sedan'), { pickup })
  T.eq(e, nil, 'sedan does not become a pickup')
  T.ok(k > require('hwTraffic/config').v.matchMaxCost, 'cost above the limit: ' .. k)
  T.eq(why, 'no close match', 'reason')
  T.eq(match.best(car('sedan'), { pickup }, true), pickup, 'forced: a pickup beats a ghost the player drives through')
  T.eq(match.best(car('suv'), { entry('van_mini'), entry('sedan') }).variant.name, 'van_mini', 'SUV: minivan is nearer than a sedan')
  -- standby (instant) wins a tie with parked; the one that stood in last time wins a near-tie
  local a, b = entry('sedan', 'parked'), entry('sedan', 'standby')
  T.eq(match.best(car('sedan'), { a, b }), b, 'standby before parked')
  local c1 = car('sedan', { id = 7 })
  local p1, p2 = entry('sedan', 'standby'), entry('sedan', 'standby', { lastCar = 7 })
  T.eq(match.best(c1, { p1, p2 }), p2, 'same stand-in as last time')
  T.eq(match.best(car('sedan'), { entry('sedan', 'bound'), entry('sedan', 'lost') }), nil, 'busy vehicles are not free')
end

function S.paint_breaks_ties()
  local match = require('hwTraffic/match')
  local red, white = entry('sedan', 'standby', { color = { 0.5, 0.06, 0.06 } }), entry('sedan', 'standby', { color = { 0.92, 0.92, 0.92 } })
  T.eq(match.best(car('sedan', { color = { 0.9, 0.9, 0.9 } }), { red, white }), white, 'white car for a white car')
end

-- the swap itself: real.bind picks by look, the model car takes the real car's look, a semi lands with its trailer
function S.bind_adopts_look_and_places_the_trailer()
  local E = require('engine_stub')
  local config = require('hwTraffic/config')
  local real = require('hwTraffic/real')
  local model = require('hwTraffic/model')
  local corridor = require('hwTraffic/corridor')
  local micro = require('hwTraffic/micro')
  local fleet = require('hwTraffic/fleet')
  local cw = T.straightCorridor(8000, 3, {})
  local cor = corridor.new('m', 'm')
  corridor.add(cor, cw)
  local W = model.new(cor, { hour = 3, seed = 1 })
  local ms = W.mic[cw.id]
  E.player = E.newVehicle(vec3(500, 0, 0.5), vec3(1, 0, 0), 0)
  config.v.poolSpawnGap_s = 0
  for _ = 1, 40 do E.frame = E.frame + 1; fleet.update(E.frame) end
  T.eq(fleet.state, 'ready', 'pool spawned')
  T.eq(#real.pool, 17, 'pool size')
  for _, e in ipairs(real.pool) do T.eq(e.state, 'parked', 'parked out of sight') end
  local semi
  for _, e in ipairs(real.pool) do if e.trailer then semi = e end end
  T.ok(semi and semi.variant.name == 'truck', 'semi classified')
  T.near(semi.len, 6.6 + 14.6 - config.v.semiOverlap_m, 0.01, 'tractor + trailer length')
  T.near(require('hwTraffic/cars').truckLen, semi.len, 0.01, 'new model semis as long as ours')
  local poseOf = function(c) return micro.pose(ms, c, 1) end
  -- a sedan
  local c = { id = 501, s = 2000, sPrev = 2000, lat = 0, latPrev = 0, len = 4.75, lane = 1, v = 27, v0f = 1, variant = V('sedan'),
    color = { 0.1, 0.1, 0.1 } }
  micro.addPinned(ms, c); c.pinned = nil
  local ok = real.bind(c, cw, poseOf)
  for _ = 1, 4 do
    E.frame = E.frame + 1
    for _, v in pairs(E.vehicles) do if v.resetAt and E.frame >= v.resetAt then v.resetAt = nil; real.onVehicleResetted(v.id) end end
  end
  T.ok(ok and c.vid, 'sedan bound')
  T.eq(real.byVid[c.vid].variant.body, 1, 'a sedan-type car stands in for a sedan')
  T.ok(c.color ~= nil and c.color[1] == 0.5, 'the model car takes the real car\'s paint (puppet matches later)')
  -- a semi
  local t = { id = 502, s = 4000, sPrev = 4000, lat = 0, latPrev = 0, len = 16.5, lane = 0, v = 24, v0f = 1,
    variant = V('truck'), truck = true }
  micro.addPinned(ms, t); t.pinned = nil
  real.bind(t, cw, poseOf)
  for _ = 1, 4 do
    E.frame = E.frame + 1
    for _, v in pairs(E.vehicles) do if v.resetAt and E.frame >= v.resetAt then v.resetAt = nil; real.onVehicleResetted(v.id) end end
  end
  T.eq(t.vid, semi.vid, 'the semi stands in for the model semi')
  T.near(t.len, semi.len, 0.01, 'model semi takes the real length')
  local tractor, trailer = E.vehicles[semi.vid], E.vehicles[semi.trailer.vid]
  T.ok(trailer.active and tractor.active, 'both awake')
  T.near(tractor.pos.x, 4000 - semi.tractorLen / 2, 0.5, 'tractor at the front')
  T.near(trailer.pos.x, 4000 - semi.len + semi.trailer.len / 2, 0.5, 'trailer behind it')
  T.near(trailer.vel:length(), 24, 0.01, 'trailer at speed')
  local hitched
  for _, cmd in ipairs(tractor.cmds) do if cmd:find('couple%(true%)') then hitched = true end end
  T.ok(hitched, 'trailer hitched')
  -- a sedan model car with only a semi free: waits (no swap), counted
  local n0 = real.stats.noMatch
  local only = {}
  for _, e in ipairs(real.pool) do if e.state ~= 'bound' and e.variant.body ~= 5 then e.state = 'lost'; only[#only + 1] = e end end
  local c2 = { id = 503, s = 3000, sPrev = 3000, lat = 0, latPrev = 0, len = 4.7, lane = 2, v = 27, v0f = 1, variant = V('sedan') }
  T.eq(real.bind(c2, cw, poseOf), false, 'no swap')
  T.eq(real.stats.noMatch, n0 + 1, 'counted as no match')
  for _, e in ipairs(only) do e.state = 'parked' end
  -- demote the semi: unhitched and parked with its trailer
  real.unbind(t)
  T.eq(semi.state, 'parked', 'semi parked')
  T.ok(not trailer.active, 'trailer parked too')
end

-- standby goes to the kinds that are about to be needed
function S.standby_follows_what_comes_next()
  local E = require('engine_stub')
  local config = require('hwTraffic/config')
  local real = require('hwTraffic/real')
  local fleet = require('hwTraffic/fleet')
  real.release(); fleet.reset()
  E.player = E.newVehicle(vec3(0, 0, 0.5), vec3(0, 1, 0), 0)
  config.v.poolSpawnGap_s = 0
  for _ = 1, 40 do E.frame = E.frame + 1; fleet.update(E.frame) end
  local wants = { car('truck', { id = 1, tier = 'puppet' }), car('van', { id = 2, tier = 'puppet' }) }
  for _ = 1, 120 do
    E.frame = E.frame + 1
    for _, v in pairs(E.vehicles) do if v.resetAt and E.frame >= v.resetAt then v.resetAt = nil; real.onVehicleResetted(v.id) end end
    real.update(2, wants)
  end
  local ready = {}
  for _, e in ipairs(real.pool) do if e.state == 'standby' then ready[#ready + 1] = e.variant.name end end
  table.sort(ready)
  T.eq(table.concat(ready, ','), 'truck,van', 'the semi and the van are on standby')
end

return S
