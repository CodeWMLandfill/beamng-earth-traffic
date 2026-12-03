-- hwTraffic fleet: our own pool of real vehicles (0.6). The game's traffic spawner never makes semis and picks its
-- own mix, so a swap often had no stand-in of the right kind. When the mod is on and a corridor is loaded, the fleet
-- spawns config.POOL (every look the model draws, a semi with its trailer included) one vehicle at a time out of
-- sight; real.adopt parks each one. Turning the mod off deletes them (real.release) and fleet.reset starts over.
-- Engine calls (UNVERIFIED, all pcall'd): core_vehicles.getModel(name), core_vehicles.spawnNewVehicle(name,
-- { pos, rot, autoEnterVehicle = false }), be:enterVehicle(0, veh) if the spawn took the player out of their car.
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

-- How many of each kind for a pool of `total` vehicles (config.v.poolSize): one of each kind first, the rest by the
-- shares in config.POOL (largest remainder). Returns { [POOL index] = n }.
function M.counts(total)
  local P = config.POOL
  total = math.max(#P, math.floor(total or config.v.poolSize or 17))
  local base = 0
  for _, k in ipairs(P) do base = base + k.n end
  local out, rem, used = {}, {}, 0
  for i, k in ipairs(P) do
    local want = k.n * total / base
    out[i] = math.max(1, math.floor(want))
    rem[i] = want - math.floor(want)
    used = used + out[i]
  end
  local order = {}
  for i = 1, #P do order[i] = i end
  table.sort(order, function(a, b) if rem[a] ~= rem[b] then return rem[a] > rem[b] end return P[a].n > P[b].n end)
  local j = 1
  while used < total do out[order[j]] = out[order[j]] + 1; used = used + 1; j = j % #P + 1 end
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
    for _ = 1, n[i] do out[#out + 1] = { variant = k.variant, models = k.models, trailer = k.trailer } end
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

local function spawn(name, pos)
  local c = cv()
  if not c or not c.spawnNewVehicle then return nil, 'core_vehicles.spawnNewVehicle missing' end
  local ok, veh = pcall(c.spawnNewVehicle, name, { pos = pos, rot = quat(0, 0, 0, 1), autoEnterVehicle = false })
  if not ok then return nil, tostring(veh) end
  if not veh then return nil, 'spawn returned nothing' end
  return veh
end

local function spawnOne(it)
  local rec = { variant = it.variant }
  M.items[#M.items + 1] = rec
  rec.model = pickModel(it.models)
  if not rec.model then
    rec.err = 'none of these models is installed: ' .. table.concat(it.models or {}, ', ')
    M.stats.missingModels = M.stats.missingModels + 1
    diag.log('W', 'fleet', '%s: %s', it.variant, rec.err)
    return
  end
  local player = world.playerVehicle()
  local pos = hiddenSpot(#M.items)
  local veh, err = spawn(rec.model, pos)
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
  local e = real.adopt(rec.vid, { variant = it.variant, trailer = trailerVid })
  if e then e.planned = it.variant end
  M.stats.spawned = M.stats.spawned + 1
  diag.event('fleetSpawn', { variant = it.variant, model = rec.model, vid = rec.vid, trailer = rec.trailerModel })
end

-- every frame while the mod is on and a corridor is loaded
function M.update(now)
  if M.state == 'idle' then M.start() end
  if M.state ~= 'spawning' then return end
  if now - (M.lastT or -1e9) < config.v.poolSpawnGap_s then return end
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
      M.queue[#M.queue + 1] = { variant = k.variant, models = k.models, trailer = k.trailer }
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
