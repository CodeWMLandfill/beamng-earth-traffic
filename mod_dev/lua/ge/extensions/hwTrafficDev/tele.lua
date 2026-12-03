-- hwTrafficDev/tele: telemetry of what the ENGINE did, read back from the scene objects (never the model's targets
-- alone). One JSON object per line; `k` says what it is:
--   f   frame summary: frame ms, our ms per module, LOD counts
--   pl  the player car: engine position, velocity, up vector; its ref-node height is the road truth for the checkers
--   p   a LOD 1 puppet: the TSStatic's engine position + yaw, the model's target, a ray from just above the puppet
--   r   a soft-body car bound to a model car: engine position, velocity, up, yaw rate, model name, kinds
--   pk  a parked / standby pool car: engine position and speed (it should not move on its own)
--   e   a diag event (swap, tier, route, rebase, spike, ...) teed from diag.onEvent
--   m   a mark written by the runner (suite step start / end) or a rebase
--   hb  the harness heartbeat (fps, readiness) once a second
-- Cars within near_m of the player are sampled at nearHz, the rest at farHz. The cost of sampling is measured
-- and written in every `f` line (teleMs), so it can be told apart from the mod's own cost.
local M = {}
local function clock() return (os.clockhp or os.clock)() end

M.on = false
M.file = nil
M.opts = { near_m = 300, nearHz = 10, farHz = 1 }
M.stats = { lines = 0, ms = 0 }

local accNear, accFar = 0, 0
local prevYaw = {}           -- vid -> { yaw, t }
local hooked = nil

-- JSON with enough digits: diag.json writes '%.4g', which at z ~ 100 m is 0.1 m steps (and at s ~ 7000 m, 1 m). Those
-- steps made every steadily climbing puppet look like it bounced (gate run 2026-12-02). Same format, '%.10g'
local function enc(v)
  local t = type(v)
  if t == 'number' then
    if v ~= v or v == math.huge or v == -math.huge then return 'null' end
    if v == math.floor(v) and math.abs(v) < 1e15 then return string.format('%d', v) end
    return string.format('%.10g', v)
  elseif t == 'string' then return (string.format('%q', v):gsub('\\\n', '\\n'))
  elseif t == 'boolean' then return tostring(v)
  elseif t == 'table' then
    local parts = {}
    if #v > 0 then
      for i = 1, #v do parts[i] = enc(v[i]) end
      return '[' .. table.concat(parts, ',') .. ']'
    end
    local keys = {}
    for k in pairs(v) do keys[#keys + 1] = tostring(k) end
    table.sort(keys)
    for _, k in ipairs(keys) do
      parts[#parts + 1] = string.format('%q', k) .. ':' .. enc(v[k] == nil and v[tonumber(k)] or v[k])
    end
    return '{' .. table.concat(parts, ',') .. '}'
  end
  return 'null'
end
local function L(name) return package.loaded['hwTraffic/' .. name] end
local function r2(x) return x and math.floor(x * 100 + 0.5) / 100 or nil end
local function r3(x) return x and math.floor(x * 1000 + 0.5) / 1000 or nil end

-- a vehicle's ride height (position z minus the bottom of its spawn bounding box). The mod has world.vehRefClear
-- from 0.7.2 on; older builds (the checker gate runs 0.7.1, --mod-from) do not, so the same rule is kept here
local function refClear(veh)
  local w = L('world')
  if w and w.vehRefClear then return w.vehRefClear(veh) end
  local ok, c = pcall(function()
    local bb = veh:getSpawnWorldOOBB()
    return veh:getPosition().z - (bb:getCenter().z - bb:getHalfExtents().z)
  end)
  if ok and c and c > 0.05 and c < 2.5 then return c end
  return nil
end

function M.write(t)
  if not M.file then return end
  M.file:write(enc(t), '\n')
  M.stats.lines = M.stats.lines + 1
end

function M.mark(name, data)
  if not M.file then return end
  local t = { k = 'm', t = clock(), name = name }
  for k, v in pairs(data or {}) do if k ~= 'key' and k ~= 'cmd' and t[k] == nil then t[k] = v end end
  M.write(t)
end

-- tee the mod's structured events into the stream (re-hooked after a reload, which replaces diag)
local function hook()
  local diag = L('diag')
  if not diag or (hooked == diag and diag.onEvent) then return end
  local prev = diag.onEvent
  diag.onEvent = function(ev)
    if M.on then
      local t = { k = 'e', t = clock() }
      for k, v in pairs(ev) do if t[k] == nil or k == 't' then t[k == 't' and 'mt' or k] = v end end
      t.t = clock()
      M.write(t)
    end
    if prev then prev(ev) end
  end
  hooked = diag
end

function M.start(path, opts)
  M.stop()
  for k, v in pairs(opts or {}) do if M.opts[k] ~= nil then M.opts[k] = v end end
  M.file = (M.openAny or io.open)(path, 'a')   -- openAny: set by the harness (real path, else the virtual one)
  if not M.file then return { ok = false, err = 'cannot open ' .. tostring(path) } end
  M.on, M.path = true, path
  M.stats = { lines = 0, ms = 0 }
  accNear, accFar = 1e9, 1e9
  hooked = nil
  hook()
  M.mark('record', { near_m = M.opts.near_m, nearHz = M.opts.nearHz, farHz = M.opts.farHz })
  return { ok = true, path = path }
end

function M.stop()
  local n = M.stats.lines
  if M.file then M.file:close() end
  M.file, M.on = nil, false
  return { ok = true, lines = n }
end

local function vec(o, name)
  local ok, v = pcall(function() return o[name](o) end)
  if ok and v then return v end
  return nil
end

local function rayDown(x, y, z)
  local ok, h = pcall(function() return be:getSurfaceHeightBelow(vec3(x, y, z)) end)
  if ok and h and h > -1e5 then return h end
  return nil
end

local function yawOf(d) return math.atan2(d.x, d.y) end

-- one sample of everything; near = true for the near set only, far = true for the far set
function M.sample(S, near, far)
  local world, puppets, real = L('world'), L('puppets'), L('real')
  if not world or not S then return end
  local t = clock()
  local px, py = 0, 0
  local veh = world.playerVehicle()
  if veh and near then
    local p, v, d, u = vec(veh, 'getPosition'), vec(veh, 'getVelocity'), vec(veh, 'getDirectionVector'),
      vec(veh, 'getDirectionVectorUp')
    if p then
      px, py = p.x, p.y
      local clear = refClear(veh)
      M.write({ k = 'pl', t = t, x = r3(p.x), y = r3(p.y), z = r3(p.z), vx = v and r2(v.x), vy = v and r2(v.y),
        vz = v and r2(v.z), ux = u and r3(u.x), uy = u and r3(u.y), uz = u and r3(u.z), yaw = d and r3(yawOf(d)),
        clear = r3(clear), road = clear and r3(p.z - clear) or nil, ray = r3(rayDown(p.x, p.y, p.z + 1)),
        cw = S.playerCw, s = S.player and r2(S.player.s), lane = S.player and S.player.lane })
    end
  elseif veh then
    local p = vec(veh, 'getPosition')
    if p then px, py = p.x, p.y end
  end
  if not S.W then return end
  local near2 = M.opts.near_m ^ 2
  local cwOfCar = {}
  for _, id in ipairs(S.W.cor.order) do
    for _, c in ipairs(S.W.mic[id].cars) do cwOfCar[c] = id end
  end
  -- LOD 1 puppets: engine pose of the TSStatic
  if puppets then
    for car, it in pairs(puppets.byCar) do
      if not it.hidden then
        local o = scenetree.findObjectById(it.id)
        local p = o and vec(o, 'getPosition')
        if p then
          local isNear = (p.x - px) ^ 2 + (p.y - py) ^ 2 <= near2
          if (isNear and near) or (not isNear and far) then
            local fwd = vec(o, 'getDirectionVector') or vec(o, 'getForwardVector')
            M.write({ k = 'p', t = t, id = car.id, cw = cwOfCar[car], s = r2(car.s), lane = car.lane, v = r2(car.v),
              x = r3(p.x), y = r3(p.y), z = r3(p.z), yaw = fwd and r3(yawOf(fwd)), tz = r3(it.z),
              ray = r3(rayDown(p.x, p.y, p.z + 0.5)), near = isNear or nil })
          end
        end
      end
    end
  end
  -- soft-body cars
  if real then
    for _, e in ipairs(real.pool) do
      local o = world.getObj(e.vid)
      local p = o and vec(o, 'getPosition')
      if p then
        local isNear = (p.x - px) ^ 2 + (p.y - py) ^ 2 <= near2
        if e.state == 'bound' and e.car then
          if (isNear and near) or (not isNear and far) then
            local v, d, u = vec(o, 'getVelocity'), vec(o, 'getDirectionVector'), vec(o, 'getDirectionVectorUp')
            local yaw = d and yawOf(d)
            local pr = prevYaw[e.vid]
            -- a pool vehicle bound to another model car was somewhere else (parked) a moment ago: no yaw rate across
            -- the swap (contrarian pass 2026-12-02)
            if pr and pr.car ~= e.car.id then pr = nil end
            local yr
            if yaw and pr and t > pr.t then
              local dy = (yaw - pr.yaw + math.pi) % (2 * math.pi) - math.pi
              yr = dy / (t - pr.t)
            end
            if yaw then prevYaw[e.vid] = { yaw = yaw, t = t, car = e.car.id } end
            local clear = e.refClear or refClear(o)
            e.refClear = clear
            M.write({ k = 'r', t = t, vid = e.vid, id = e.car.id, cw = cwOfCar[e.car], s = r2(e.car.s), lane = e.car.lane,
              mv = r2(e.car.v), x = r3(p.x), y = r3(p.y), z = r3(p.z), vx = v and r2(v.x), vy = v and r2(v.y),
              vz = v and r2(v.z), ux = u and r3(u.x), uy = u and r3(u.y), uz = u and r3(u.z), yaw = yaw and r3(yaw),
              yawRate = yr and r3(yr), clear = r3(clear), ray = r3(rayDown(p.x, p.y, p.z + 1)), model = e.model,
              kind = e.variant and e.variant.name, body = e.body, carBody = e.car.body,
              carKind = e.car.look and e.car.look.name or nil, near = isNear or nil })
          end
        elseif far then
          local v = vec(o, 'getVelocity')
          M.write({ k = 'pk', t = t, vid = e.vid, state = e.state, x = r2(p.x), y = r2(p.y), z = r2(p.z),
            speed = v and r2(math.sqrt(v.x ^ 2 + v.y ^ 2 + v.z ^ 2)), model = e.model })
        end
      end
    end
  end
end

function M.frame(S)
  local diag = L('diag')
  local mods = {}
  if diag then for name, tm in pairs(diag.timers) do mods[name] = r3(tm.last or 0) end end
  local n = { real = 0, puppet = 0, micro = 0 }
  if S and S.W then
    for _, id in ipairs(S.W.cor.order) do
      for _, c in ipairs(S.W.mic[id].cars) do if n[c.tier] then n[c.tier] = n[c.tier] + 1 end end
    end
  end
  local imp = L('impostors')
  M.write({ k = 'f', t = clock(), frameMs = S and r2(S.frameMs), ours = diag and r3(diag.frame.ours),
    mods = mods, real = n.real, puppet = n.puppet, micro = n.micro, impostors = imp and imp.stats.drawn or nil,
    teleMs = r3(M.stats.lastMs), rebasing = L('world') and L('world').rebasing() and true or nil })
end

function M.update(dt, S)
  if not M.on then return end
  hook()
  accNear, accFar = accNear + dt, accFar + dt
  local near = accNear >= 1 / M.opts.nearHz
  local far = accFar >= 1 / M.opts.farHz
  if not near and not far then return end
  local t0 = clock()
  if near then accNear = 0 end
  if far then accFar = 0 end
  local ok, err = pcall(M.sample, S, near, far)
  if not ok then M.write({ k = 'err', t = clock(), err = tostring(err) }) end
  if near then pcall(M.frame, S) end
  M.stats.lastMs = (clock() - t0) * 1000
  M.stats.ms = M.stats.ms + M.stats.lastMs
end

return M
