-- hwTraffic fleet: our own pool of real vehicles (0.6). The game's traffic spawner never makes semis and picks its
-- own mix, so a swap often had no stand-in of the right kind. When the mod is on and a corridor is loaded, the fleet
-- spawns config.POOL (every look the model draws, a semi with its trailer included) one vehicle at a time out of
-- sight; real.adopt parks each one. Turning the mod off deletes them (real.release) and fleet.reset starts over.
-- 0.8: the cars are the game's simplified traffic configs (simple_traffic + a .pc per kind, M.pickSimple), the same
-- model LOD 0 draws; full models only as a fallback and for the semi.
-- Engine calls (UNVERIFIED, all pcall'd): core_vehicles.getModel(name), core_vehicles.spawnNewVehicle(name,
-- { pos, rot, autoEnterVehicle = false, config = 'vehicles/<model>/<config>.pc' }), be:enterVehicle(0, veh) if the
-- spawn took the player out of their car.
local config = require('hwTraffic/config')
local diag = require('hwTraffic/diag')
local paints = require('hwTraffic/paints')
local world = require('hwTraffic/world')
local real = require('hwTraffic/real')

local M = {}

M.state = 'idle'      -- 'idle' | 'spawning' | 'ready'
M.queue = {}
M.items = {}          -- what was planned: { variant, model, trailerModel, vid, trailerVid, err }
M.stats = { spawned = 0, failed = 0, missingModels = 0 }

local function cv() return rawget(_G, 'core_vehicles') end

local function modelExists(name)
  local c = cv()
  if not c or not c.getModel then return false end
  local ok, md = pcall(c.getModel, name)
  return ok and type(md) == 'table' and next(md) ~= nil
end

local function pickModel(list)
  for _, m in ipairs(list or {}) do if modelExists(m) then return m end end
  return nil
end

-- The game's simplified traffic models (0.8, "soft body" = the traffic models, Aidan 2026-12-02). The catalogue maps
-- each body slot value of config.SIMPLE_MODEL (parts.simple_traffic_model in its .pc files, without the
-- 'simple_traffic_' prefix) to its config names, sorted, minus the parked twins and special vehicles
-- (config.SIMPLE_SKIP). Read once from the player's install. readPc(path) -> table is injectable for tests.
M.catalogue = nil
function M.buildCatalogue(names, readPc)
  local cat = {}
  local prefix = config.SIMPLE_MODEL .. '_'
  for _, name in ipairs(names) do
    local skip = false
    local lname = name:lower()
    for _, w in ipairs(config.SIMPLE_SKIP) do if lname:find(w, 1, true) then skip = true; break end end
    if not skip then
      local pc = readPc(name)
      local body = type(pc) == 'table' and type(pc.parts) == 'table' and pc.parts[config.SIMPLE_MODEL .. '_model']
      if type(body) == 'string' and body ~= '' then
        if body:sub(1, #prefix) == prefix then body = body:sub(#prefix + 1) end
        cat[body] = cat[body] or {}
        table.insert(cat[body], name)
      end
    end
  end
  for _, l in pairs(cat) do table.sort(l) end
  return cat
end

local function catalogue()
  if M.catalogue then return M.catalogue end
  local dir = '/vehicles/' .. config.SIMPLE_MODEL .. '/'
  local names = {}
  for _, f in ipairs(world.findFiles(dir, '*.pc')) do
    local n = f:match('([^/]+)%.pc$')
    if n then names[#names + 1] = n end
  end
  M.catalogue = M.buildCatalogue(names, function(n) return world.readJson(dir .. n .. '.pc') end)
  local nb = 0
  for _ in pairs(M.catalogue) do nb = nb + 1 end
  diag.log('I', 'fleet', 'simplified traffic models: %d configs found, %d bodies', #names, nb)
  return M.catalogue
end

-- The config of the simplified model for the k-th vehicle of a kind: its bodies' configs in turn (k = 1 the first
-- body's first config, k = 2 the second body's first, ...), so a kind with several vehicles shows several models.
function M.pickSimple(bodies, k, cat)
  if not bodies or #bodies == 0 or not config.t.simplePool then return nil end
  cat = cat or catalogue()
  local avail = {}
  for _, b in ipairs(bodies) do if cat[b] and #cat[b] > 0 then avail[#avail + 1] = cat[b] end end
  if #avail == 0 then return nil end
  k = math.max(1, k or 1)
  local list = avail[(k - 1) % #avail + 1]
  local round = math.floor((k - 1) / #avail)
  return list[round % #list + 1]
end

-- How many of each kind for a pool of `total` vehicles (config.v.poolSize): one of each kind first, the rest by the
-- shares in config.POOL (largest remainder). Returns { [POOL index] = n }.
function M.counts(total)
  local P = config.POOL
  -- owner 2026-12-04: no semis for now (config.t.semis): the one tractor + trailer in the pool was yanked between
  -- model semis 110 m apart, and players drove through semis swapped in too late
  local function off(k) return k.trailer and not config.t.semis end
  local nOn = 0
  for _, k in ipairs(P) do if not off(k) then nOn = nOn + 1 end end
  total = math.max(nOn, math.floor(total or config.v.poolSize or 24))
  local base = 0
  for _, k in ipairs(P) do if not off(k) then base = base + k.n end end
  local out, rem, used = {}, {}, 0
  for i, k in ipairs(P) do
    if off(k) then
      out[i], rem[i] = 0, -1
    else
      local want = k.n * total / base
      out[i] = math.max(1, math.floor(want))
      rem[i] = want - math.floor(want)
      used = used + out[i]
    end
  end
  local order = {}
  for i = 1, #P do if not off(P[i]) then order[#order + 1] = i end end
  table.sort(order, function(a, b) if rem[a] ~= rem[b] then return rem[a] > rem[b] end return P[a].n > P[b].n end)
  local j = 1
  while used < total do out[order[j]] = out[order[j]] + 1; used = used + 1; j = j % #order + 1 end
  while used > total do
    -- too many after the one-of-each floor: take from the kinds with the most
    local big
    for i = 1, #P do if out[i] > 1 and (not big or out[i] > out[big]) then big = i end end
    if not big then break end
    out[big] = out[big] - 1; used = used - 1
  end
  return out
end

-- The spawn list for config.v.poolSize.
function M.plan()
  local out = {}
  local n = M.counts(config.v.poolSize)
  for i, k in ipairs(config.POOL) do
    for j = 1, n[i] do
      out[#out + 1] = { variant = k.variant, models = k.models, trailer = k.trailer, bodies = k.bodies, k = j }
    end
  end
  return out
end

function M.start()
  if M.state ~= 'idle' then return end
  M.queue = M.plan()
  M.items = {}
  M.state = 'spawning'
  M.lastT = -1e9
  diag.log('I', 'fleet', 'spawning our pool: %d vehicles', #M.queue)
  -- the factory paints of every pool model: model cars born from now on wear one of them (paints.lua)
  local names = { 'simple_traffic' }   -- the game's traffic models: the widest factory set
  for _, k in ipairs(config.POOL) do for _, m in ipairs(k.models or {}) do names[#names + 1] = m end end
  local n = paints.loadFromGame(names)
  diag.log('I', 'fleet', 'paints: %d factory paints from %d models (%d of %d colour families from the game)', n,
    paints.stats.models, paints.stats.familiesFromGame, #paints.FAMILIES)
end

-- out of sight: 1.5 km to the side of the player, 500 m up, spread out (each is parked by real.adopt at once)
local function hiddenSpot(i)
  local pv = world.playerVehicle()
  local p = pv and pv:getPosition() or vec3(0, 0, 0)
  return vec3(p.x - 1500 - (i % 5) * 30, p.y - 1500 - math.floor(i / 5) * 30, p.z + 500)
end

local function spawn(name, pos, cfg)
  local c = cv()
  if not c or not c.spawnNewVehicle then return nil, 'core_vehicles.spawnNewVehicle missing' end
  local opts = { pos = pos, rot = quat(0, 0, 0, 1), autoEnterVehicle = false }
  if cfg then opts.config = 'vehicles/' .. name .. '/' .. cfg .. '.pc' end
  local ok, veh = pcall(c.spawnNewVehicle, name, opts)
  if not ok then return nil, tostring(veh) end
  if not veh then return nil, 'spawn returned nothing' end
  return veh
end

local function spawnOne(it)
  local rec = { variant = it.variant }
  M.items[#M.items + 1] = rec
  rec.config = M.pickSimple(it.bodies, it.k)
  if rec.config then rec.model = config.SIMPLE_MODEL else rec.model = pickModel(it.models) end
  if not rec.model then
    rec.err = 'none of these models is installed: ' .. table.concat(it.models or {}, ', ')
    M.stats.missingModels = M.stats.missingModels + 1
    diag.log('W', 'fleet', '%s: %s', it.variant, rec.err)
    return
  end
  local player = world.playerVehicle()
  local pos = hiddenSpot(#M.items)
  local veh, err = spawn(rec.model, pos, rec.config)
  if not veh then
    rec.err = err
    M.stats.failed = M.stats.failed + 1
    diag.log('W', 'fleet', 'spawning %s (%s) failed: %s', rec.model, it.variant, tostring(err))
    return
  end
  rec.vid = veh:getID()
  local trailerVid
  if it.trailer then
    rec.trailerModel = pickModel(it.trailer)
    if rec.trailerModel then
      local tr = spawn(rec.trailerModel, pos + vec3(0, -20, 0))
      if tr then trailerVid = tr:getID(); rec.trailerVid = trailerVid end
    end
    if not trailerVid then rec.err = 'no trailer: the tractor stands in as a semi without one' end
  end
  -- a spawn must never take the player out of their own car
  if player and world.playerVehicle() ~= player then
    pcall(function() be:enterVehicle(0, player) end)
    diag.log('W', 'fleet', 'spawn of %s switched the player car; switched back', rec.model)
  end
  local e = real.adopt(rec.vid, { variant = it.variant, trailer = trailerVid, config = rec.config })
  if e then e.planned = it.variant end
  M.stats.spawned = M.stats.spawned + 1
  diag.event('fleetSpawn', { variant = it.variant, model = rec.model, config = rec.config, vid = rec.vid,
    trailer = rec.trailerModel })
end

-- every frame while the mod is on and a corridor is loaded. covered: the loading screen is up (main.lua, the level
-- start): one spawn a frame, nobody is driving
function M.update(now, covered)
  if M.state == 'idle' then M.start() end
  if M.state ~= 'spawning' then return end
  if not covered and now - (M.lastT or -1e9) < config.v.poolSpawnGap_s then return end
  M.lastT = now
  local it = table.remove(M.queue, 1)
  if it then spawnOne(it) end
  if #M.queue == 0 then
    M.state = 'ready'
    diag.log('I', 'fleet', 'pool ready: %d spawned, %d failed, %d kinds missing', M.stats.spawned, M.stats.failed,
      M.stats.missingModels)
  end
end

-- A new pool size while the pool exists: spawn the kinds that are short, delete free vehicles of kinds that are
-- over (bound ones stay until they are parked; the next resize or respawn catches them).
function M.resize()
  if M.state == 'idle' or M.state == 'released' then return end
  local want = M.counts(config.v.poolSize)
  local have, free = {}, {}
  for i in ipairs(config.POOL) do have[i], free[i] = 0, {} end
  local idx = {}
  for i, k in ipairs(config.POOL) do idx[k.variant] = i end
  for _, e in ipairs(real.pool) do
    local i = e.own and idx[e.planned]
    if i then
      have[i] = have[i] + 1
      if e.state == 'parked' then free[i][#free[i] + 1] = e end
    end
  end
  -- what is still queued counts as had
  for _, it in ipairs(M.queue) do local i = idx[it.variant]; if i then have[i] = have[i] + 1 end end
  local added, removed = 0, 0
  for i, k in ipairs(config.POOL) do
    for _ = have[i] + 1, want[i] do
      M.queue[#M.queue + 1] = { variant = k.variant, models = k.models, trailer = k.trailer, bodies = k.bodies, k = have[i] + 1 }
      added = added + 1
    end
    local extra = have[i] - want[i]
    for q = #M.queue, 1, -1 do
      if extra <= 0 then break end
      if M.queue[q].variant == k.variant then table.remove(M.queue, q); extra = extra - 1; removed = removed + 1 end
    end
    while extra > 0 and #free[i] > 0 do
      real.remove(table.remove(free[i]))
      extra = extra - 1
      removed = removed + 1
    end
  end
  if #M.queue > 0 then M.state = 'spawning' end
  diag.log('I', 'fleet', 'pool size %d: %d to spawn, %d removed', config.v.poolSize, added, removed)
end

-- after real.release deleted our vehicles (mod off, level end): spawn again next time
function M.reset()
  M.state, M.queue, M.items = 'idle', {}, {}
  M.catalogue = nil
  M.stats = { spawned = 0, failed = 0, missingModels = 0 }
end

-- counts per look in the pool, for the settings and debug windows: { variant name -> { total, free } }
function M.summary()
  local out = {}
  for _, e in ipairs(real.pool) do
    local n = e.variant and e.variant.name or '?'
    local r = out[n] or { total = 0, free = 0 }
    out[n] = r
    r.total = r.total + 1
    if e.state == 'parked' or e.state == 'standby' then r.free = r.free + 1 end
  end
  return out
end

return M
