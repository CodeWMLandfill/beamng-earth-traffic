-- Contact probe v2 (Aidan, 2026-12-04: the player must NEVER touch a model car; "do anything you can to break this").
-- One chunk for the harness `lua {code}` command; MODE set by the suite:
--   install  wraps fade.update (the end of the mod's frame). Every frame: every model object that is shown (puppets,
--            LOD 0 / LOD 1 near models and their fading ghosts, read from the objects' own pose as last set, not the
--            traffic model) and every impostor box the debug drawer drew, against the player's oriented box from
--            getSpawnWorldOOBB. No padding, 3D (height ranges). The objects posed last frame are also tested against
--            the player swept from his pose then to his pose now (he moves while that frame is drawn).
--            A model overlapping him is a FAIL unless a soft body sits on it (a swap's cross-fade), for at most 1.2 s.
--            Also: soft-body contacts, physics cap, a model within 15 m hidden with nothing there (vanish).
--   summary  counts and the first failures
-- Differences from phase_probe.lua (contrarian on the harness, 2026-12-04): phase_probe tested micro.pose (the mod's
-- model) with a fixed 4.4 x 1.8 m box; this tests what is drawn, LOD 0 and ghosts included, with one frame of lag.
local MODE = '%s'
local P = function(n) return package.loaded['hwTraffic/' .. n] end
local fade, real, world, config = P('fade'), P('real'), P('world'), P('config')
local puppets, nearmodels, shapes = P('puppets'), P('nearmodels'), P('shapes')
local main = rawget(_G, 'hwTraffic_main')
if not (fade and main and main.S) then return { err = 'mod not loaded' } end
local S = main.S

local function sep(a, b, ax, ay)
  local function pr(o)
    local c = o.cx * ax + o.cy * ay
    local r = o.hl * math.abs(o.fx * ax + o.fy * ay) + o.hw * math.abs(-o.fy * ax + o.fx * ay)
    return c - r, c + r
  end
  local a0, a1 = pr(a); local b0, b1 = pr(b)
  return a1 <= b0 or b1 <= a0
end
local function overlap(a, b)
  if a.z1 and b.z1 and (a.z1 <= b.z0 or b.z1 <= a.z0) then return false end
  for _, o in ipairs({ a, b }) do
    if sep(a, b, o.fx, o.fy) or sep(a, b, -o.fy, o.fx) then return false end
  end
  return true
end
local function lerp(a, b, u)
  local fx, fy = a.fx + (b.fx - a.fx) * u, a.fy + (b.fy - a.fy) * u
  local n = math.sqrt(fx * fx + fy * fy); if n < 1e-6 then fx, fy, n = a.fx, a.fy, 1 end
  return { cx = a.cx + (b.cx - a.cx) * u, cy = a.cy + (b.cy - a.cy) * u, fx = fx / n, fy = fy / n, hl = a.hl, hw = a.hw,
    z0 = a.z0 + (b.z0 - a.z0) * u, z1 = a.z1 + (b.z1 - a.z1) * u }
end

local function vehBox(v)
  local ok, bb = pcall(function() return v:getSpawnWorldOOBB() end)
  local c, h
  if ok and bb then c, h = bb:getCenter(), bb:getHalfExtents() end
  c = c or v:getPosition()
  local d = v:getDirectionVector()
  local n = math.sqrt(d.x * d.x + d.y * d.y); if n < 1e-3 then return nil end
  -- the OOBB's half extents are in its own axes; the longest horizontal one is the length
  local hl, hw, hz = 2.3, 0.95, 0.8
  -- the spawn OOBB: x across, y along, z up (a van taller than wide keeps its height)
  if h then hl, hw, hz = math.max(h.x, h.y), math.min(h.x, h.y), h.z end
  return { cx = c.x, cy = c.y, fx = d.x / n, fy = d.y / n, hl = hl, hw = hw, z0 = c.z - hz, z1 = c.z + hz }
end

if MODE == 'install' then
  local T = { frames = 0, failFrames = 0, failCars = 0, fails = {}, seenFail = {}, worst = 0, covered = 0, doubled = 0,
    impostorFail = 0, softTouch = 0, capOver = 0, maxDriving = 0, vanish = 0, posDrift = 0, maxDrift = 0, near0 = 0,
    near1 = 0, nearImp = 0, sweptOnly = 0, errN = 0, afterJump = 0 }
  rawset(_G, '__hwtContact', T)
  local coverT, prevSnap, prevPB, wasNear = {}, nil, nil, {}
  local drawn = {}
  local lastP = { x = 0, y = 0 }
  local jumpT = -1e9
  T.clear = function() coverT, prevSnap, prevPB, wasNear = {}, nil, nil, {} end
  if not rawget(_G, '__hwtDrawBoxOrig') then rawset(_G, '__hwtDrawBoxOrig', world.drawBox) end
  local origBox = rawget(_G, '__hwtDrawBoxOrig')
  world.drawBox = function(x, y, z, dx, dy, len, width, h, c)
    local n = math.sqrt(dx * dx + dy * dy)
    -- only boxes near him, never one centred on him (the debug overlay's own player box)
    local d2 = (x - lastP.x) ^ 2 + (y - lastP.y) ^ 2
    if n > 1e-6 and d2 < 60 * 60 and d2 > 0.25 then
      drawn[#drawn + 1] = { cx = x, cy = y, fx = dx / n, fy = dy / n, hl = len / 2, hw = width / 2, z0 = z, z1 = z + (h or 1.5),
        imp = true }
    end
    return origBox(x, y, z, dx, dy, len, width, h, c)
  end
  local function itemBox(it, car, isNear)
    if not it.x or not it.dx then return nil end
    local len, wid, hgt = car and car.len, car and car.width, 1.6
    if isNear and it.box then len, wid, hgt = (it.box.len or len or 4.6) * (it.sy or 1), it.box.width or wid, it.box.height or hgt end
    if not isNear and shapes and car then
      local ok, vr = pcall(function() return puppets.variantOf and puppets.variantOf(car) end)
      if ok and vr then wid, hgt = vr.width or wid, vr.height or hgt end
    end
    len, wid = len or 4.8, wid or 1.9
    local n = math.sqrt(it.dx * it.dx + it.dy * it.dy); if n < 1e-6 then return nil end
    local z = it.z or 0
    return { cx = it.x, cy = it.y, fx = it.dx / n, fy = it.dy / n, hl = len / 2, hw = wid / 2, z0 = z, z1 = z + hgt }
  end
  local function shown(it)
    if it.hidden then return false end
    local o = scenetree.findObjectById(it.id)
    if not o then return false end
    local ok, h = pcall(function() return o:isHidden() end)
    if ok and h then return false end
    return true, o
  end
  local function collect(pc)
    local out = {}
    local tabs = {}
    if puppets then tabs[#tabs + 1] = { m = puppets, near = false } end
    for _, L in ipairs(nearmodels and nearmodels.levels or {}) do tabs[#tabs + 1] = { m = L, near = true, level = L.level } end
    for _, tb in ipairs(tabs) do
      for car, it in pairs(tb.m.byCar or {}) do
        local ok, o = shown(it)
        if ok then out[#out + 1] = { it = it, car = car, near = tb.near, level = tb.level, o = o } end
      end
      for it, car in pairs(tb.m.ghosts or {}) do
        local ok, o = shown(it)
        if ok then out[#out + 1] = { it = it, car = car, near = tb.near, level = tb.level, ghost = true, o = o } end
      end
    end
    local snap = {}
    for _, x in ipairs(out) do
      local b = itemBox(x.it, x.car, x.near)
      if b and (b.cx - pc.x) ^ 2 + (b.cy - pc.y) ^ 2 < 60 * 60 then
        b.x = x
        snap[#snap + 1] = b
        -- the engine's own position of the object against what was set (a puppet's origin is the car centre)
        if not x.near and x.o then
          local okp, op = pcall(function() return x.o:getPosition() end)
          if okp and op then
            local dd = math.sqrt((op.x - x.it.x) ^ 2 + (op.y - x.it.y) ^ 2)
            T.maxDrift = math.max(T.maxDrift, dd)
            if dd > 0.5 then T.posDrift = T.posDrift + 1 end
          end
        end
      end
    end
    for _, b in ipairs(drawn) do
      if (b.cx - pc.x) ^ 2 + (b.cy - pc.y) ^ 2 < 60 * 60 then snap[#snap + 1] = b end
    end
    return snap
  end
  local function softBoxes()
    local out, driving = {}, 0
    for _, e in ipairs(real.pool or {}) do
      if e.state == 'bound' or e.state == 'binding' then driving = driving + 1 end
      if e.vid and (e.state == 'bound' or e.state == 'binding') then
        local v = be:getObjectByID(e.vid)
        if v then local b = vehBox(v); if b then out[#out + 1] = b end end
      end
    end
    return out, driving
  end
  local function test(snap, from, to, soft, dt, now, label)
    local dist = math.sqrt((to.cx - from.cx) ^ 2 + (to.cy - from.cy) ^ 2)
    local K = math.max(1, math.min(40, math.ceil(dist / 0.4)))
    local any = false
    for _, b in ipairs(snap) do
      if (b.cx - to.cx) ^ 2 + (b.cy - to.cy) ^ 2 < (b.hl + to.hl + 1 + dist) ^ 2 then
        local hit
        for k = 0, K do if overlap(lerp(from, to, k / K), b) then hit = k; break end end
        if hit then
          local covered = false
          for _, q in ipairs(soft) do
            -- a swapped-in soft body sits 0.5-2 m from the model's place (world.lua): any soft body on the model
            if overlap(q, b) and math.abs(q.cx - b.cx) + math.abs(q.cy - b.cy) < 2.5 then covered = true; break end
          end
          local key = b.x and b.x.it or b
          if covered then
            coverT[key] = (coverT[key] or 0) + dt
            if coverT[key] > 1.2 then T.doubled = T.doubled + 1; covered = false end
          end
          if covered then T.covered = T.covered + 1
          else
            any = true
            if b.imp then T.impostorFail = T.impostorFail + 1 end
            local car = b.x and b.x.car
            local id = car and car.id or ('imp' .. math.floor(b.cx) .. ':' .. math.floor(b.cy))
            if now - jumpT < 0.5 then T.afterJump = T.afterJump + 1 end
            if not T.seenFail[id] then
              T.seenFail[id] = true; T.failCars = T.failCars + 1
              if #T.fails < 20 then
                local pv = be:getPlayerVehicle(0)
                local vel = pv and pv:getVelocity()
                T.fails[#T.fails + 1] = { t = math.floor(now * 100) / 100, how = label, phase = T.phase,
                  afterJump = (now - jumpT < 0.5) or nil, kind = b.imp and 'impostor' or
                  (b.x.near and ('lod' .. tostring(b.x.level)) or 'puppet'), ghost = b.x and b.x.ghost or nil,
                  car = car and car.id, tier = car and car.tier, cw = car and car.cwId, playerCw = S.playerCw,
                  lane = car and car.lane, pLane = S.player and S.player.lane, shoulder = S.player and S.player.shoulder,
                  kmh = vel and math.floor(math.sqrt(vel.x ^ 2 + vel.y ^ 2) * 3.6), carKmh = car and math.floor((car.v or 0) * 3.6),
                  promoting = car and car.promoting or nil, vid = car and car.vid, gaveWay = car and car.gaveWay or nil,
                  reach = car and car.reachT and math.floor(car.reachT * 100) / 100, bindFail = car and car.lastBindFail,
                  nReal = S.T and S.T.nReal, rel = { math.floor((b.cx - to.cx) * 10) / 10, math.floor((b.cy - to.cy) * 10) / 10 },
                  dz = math.floor(((b.z0 + b.z1) - (to.z0 + to.z1)) / 2 * 100) / 100 }
              end
            end
          end
        end
      end
    end
    return any
  end
  local function sample(dt)
    if not (S.W and S.cor) then return end
    local pv = be:getPlayerVehicle(0)
    if not pv then return end
    local pb = vehBox(pv)
    if not pb then return end
    lastP.x, lastP.y = pb.cx, pb.cy
    local now = world.now()
    local soft, driving = softBoxes()
    T.maxDriving = math.max(T.maxDriving, driving)
    if driving > (config.v.realSlots or 10) then T.capOver = T.capOver + 1 end
    for _, q in ipairs(soft) do if overlap(pb, q) then T.softTouch = T.softTouch + 1; break end end
    local snap = collect({ x = pb.cx, y = pb.cy })
    for i = #drawn, 1, -1 do drawn[i] = nil end
    local bad = test(snap, pb, pb, soft, dt or 0, now, 'same frame')
    if prevSnap and prevPB then
      local jump = (pb.cx - prevPB.cx) ^ 2 + (pb.cy - prevPB.cy) ^ 2 > (100 * (dt or 0.02) + 5) ^ 2
      if jump then jumpT = now end
      if not jump then
        if false then end
        local b2 = test(prevSnap, prevPB, pb, soft, 0, now, 'swept from last frame')
        if b2 and not bad then T.sweptOnly = T.sweptOnly + 1 end
        bad = bad or b2
      end
    end
    if bad then T.failFrames = T.failFrames + 1 end
    -- near counts (proof the run put model cars near him) and vanish
    local nowNear = {}
    for _, b in ipairs(snap) do
      local d2 = (b.cx - pb.cx) ^ 2 + (b.cy - pb.cy) ^ 2
      if d2 < 225 then
        if b.imp then T.nearImp = T.nearImp + 1
        elseif b.x.near and b.x.level == 0 then T.near0 = T.near0 + 1 else T.near1 = T.near1 + 1 end
        if b.x and b.x.car then nowNear[b.x.car] = b end
      end
    end
    for car, b in pairs(wasNear) do
      if not nowNear[car] and not car.vid and car.tier ~= 'real' and car.gaveWay then T.vanish = T.vanish + 1 end
    end
    wasNear = nowNear
    prevSnap, prevPB = snap, pb
    T.frames = T.frames + 1     -- counted only when the whole check ran
  end
  if not rawget(_G, '__hwtContactOrig') then rawset(_G, '__hwtContactOrig', fade.update) end
  local orig = rawget(_G, '__hwtContactOrig')
  fade.update = function(dt, ...)
    local r = orig(dt, ...)
    local ok2, err = pcall(sample, dt)
    if not ok2 then T.err = tostring(err); T.errN = T.errN + 1 end
    return r
  end
  return { installed = true }
else
  local T = rawget(_G, '__hwtContact')
  if not T then return { err = 'not installed' } end
  local out = {}
  for k, v in pairs(T) do if k ~= 'seenFail' then out[k] = v end end
  out.tiers = S.T and S.T.stats and { forced = S.T.stats.forced, gaveWay = S.T.stats.gaveWay, misses = S.T.stats.misses,
    promotions = S.T.stats.promotions } or nil
  out.real = real.stats and { binds = real.stats.binds, blocked = real.stats.blocked, failed = real.stats.failed } or nil
  out.realSlots = config.v.realSlots
  out.clear = nil
  out.valid = (T.errN == 0) and T.frames > 0 and (T.near0 + T.near1 + T.nearImp) > 0
  if MODE == 'reset' then
    for k, v in pairs(T) do if type(v) == 'number' then T[k] = 0 end end
    T.fails, T.seenFail, T.err = {}, {}, nil
    if T.clear then T.clear() end
  elseif MODE:sub(1, 6) == 'phase:' then
    T.phase = MODE:sub(7)
  end
  return out
end
