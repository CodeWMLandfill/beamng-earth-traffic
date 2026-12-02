-- hwTraffic probes: the M0 probe pack, run from the debug window's Probes tab. Each probe answers one engine
-- question the design depends on, writes its result to <user folder>/settings/hwTraffic/probes/<id>_<time>.json and
-- shows a one-line verdict. Probes run as coroutines (one step per frame). Run them on an empty straight road,
-- with traffic spawned and taken over (they borrow a car from the real-car pool).
--   P1 swap spin-out A/B      wheel spin-up on/off/flipped: heading error, yaw, tyre slip after a moving teleport
--   P2 quaternion order       which relative-rotation order lands the car on the target heading
--   P3 puppet cost            frame time with 0/50/100/150 puppets in view
--   P4 AI sees TSStatic       does a real AI car brake for a puppet (a static mesh) ahead of it
--   P5 AI headway             the time gap a real AI car keeps behind the player
--   P6 driveUsingPath         a real car on our route: lane keeping, speed, route errors
--   P7 impostor cost          debug-drawer cost for 500 to 3000 impostors
--   P8 rebase                 BeamNG.Earth rebases: how far bound real cars jump against the model (passive)
--   P9 simplified mesh        can the game's vehicle meshes be used as TSStatic puppets; our own meshes' facing
--   P10 near tier             can a pool car be shown with no physics: switched-off car unhidden, engine methods,
--                             the car's own model files as a static mesh (screenshots of each stage)
local config = require('hwTraffic/config')
local diag = require('hwTraffic/diag')
local world = require('hwTraffic/world')
local real = require('hwTraffic/real')
local puppets = require('hwTraffic/puppets')
local cars = require('hwTraffic/cars')
local geo = require('hwTraffic/geo')

local M = {}

M.results = {}       -- id -> { verdict, data, t }
M.running = nil      -- { id, co, log = {} }
M.rebases = {}

local S                -- main's state, set in update
local slips, primes, ais = {}, {}, {}
M.aiReports = ais      -- for the debug window / logs

local function now() return world.now() end
local function wait(n) for _ = 1, n or 1 do coroutine.yield() end end
local function note(fmt, ...) local m = string.format(fmt, ...); M.running.log[#M.running.log + 1] = m; diag.log('I', 'probe', '%s', m) end

local function playerFrame()
  local pv = world.playerVehicle()
  if not pv then error('no player vehicle') end
  local p, v, d = world.vehPose(pv)
  local dir = vec3(d.x, d.y, 0):normalized()
  local right = vec3(dir.y, -dir.x, 0)
  return pv, p, dir, right, v:length()
end

local function ground(p) local g = world.groundZ(p.x, p.y, p.z + 3); return vec3(p.x, p.y, g or p.z) end

-- borrow a pool vehicle: active, reset, out of the tier logic
local function borrow()
  if not real.taken then real.takeover() end
  local e
  for _, x in ipairs(real.pool) do if x.state == 'standby' then e = x; break end end
  if not e then
    for _, x in ipairs(real.pool) do if x.state == 'parked' then e = x; break end end
    if not e then error('no free vehicle: spawn traffic in the game first (it gives the cars to borrow)') end
    real.arm(e)
    local t0 = now()
    while e.state ~= 'standby' and now() - t0 < 3 do coroutine.yield() end
  end
  e.state = 'probe'
  return e, world.getObj(e.vid)
end

local function giveBack(e) if e and e.state == 'probe' then real.park(e) end end

local function headingErr(veh, dir)
  local d = veh:getDirectionVector()
  local l = math.sqrt(d.x * d.x + d.y * d.y)
  return math.deg(math.acos(math.max(-1, math.min(1, (d.x * dir.x + d.y * dir.y) / math.max(l, 1e-6)))))
end

local function save(id, verdict, data)
  local t = os.date('%Y%m%d_%H%M%S')
  M.results[id] = { verdict = verdict, data = data, t = t }
  world.writeJson(world.userPath('probes/' .. id .. '_' .. t .. '.json'), { id = id, verdict = verdict, data = data,
    version = config.VERSION, log = M.running and M.running.log })
  diag.event('probe', { id = id, verdict = verdict })
end

-- ------------------------------------------------------------------ P1
local function swapTrial(e, veh, speed, opts)
  local _, p, dir, right = playerFrame()
  local target = ground(p + dir * 70 + right * (opts.lateral or 0))
  real.teleVel(veh, target, dir, speed, real.clearOf(e, veh))
  veh:queueLuaCommand(string.format('if hwTrafficVE then hwTrafficVE.prime(%.3f, %s, %s, %s, true) end', speed,
    opts.gear and tostring(opts.gear) or 'nil', opts.flip and 'true' or 'false', opts.spin and 'true' or 'false'))
  veh:queueLuaCommand('ai.setMode("stop")')
  local tr = { maxHead = 0, peakYaw = 0, slips = {}, settle = nil }
  local lastYaw, t0 = nil, now()
  slips[e.vid] = {}
  for f = 1, 150 do
    coroutine.yield()
    local d = veh:getDirectionVector()
    local yaw = math.deg(math.atan2(d.y, d.x))
    if lastYaw and f > 1 then
      local dy = (yaw - lastYaw + 180) % 360 - 180
      tr.peakYaw = math.max(tr.peakYaw, math.abs(dy) / math.max(1e-3, S.frameMs / 1000))
    end
    lastYaw = yaw
    tr.maxHead = math.max(tr.maxHead, headingErr(veh, dir))
    local vAlong = veh:getVelocity():dot(dir)
    if not tr.settle and math.abs(vAlong - speed) < 0.7 and f > 2 then tr.settle = now() - t0 end
    if f == 2 or f == 5 or f == 10 or f == 30 then veh:queueLuaCommand(string.format('if hwTrafficVE then hwTrafficVE.slip("f%d") end', f)) end
  end
  tr.slips = slips[e.vid]
  tr.prime = primes[e.vid]
  tr.spun = tr.maxHead > 30
  real.teleVel(veh, ground(p + dir * 70 + vec3(0, 0, 400)), dir, 0, 0)
  wait(5)
  return tr
end

local function P1()
  local e, veh = borrow()
  local variants = { { name = 'spin', spin = true }, { name = 'spin flipped', spin = true, flip = true },
    { name = 'no spin', spin = false }, { name = 'spin + gear 1', spin = true, gear = 1 } }
  local out = {}
  for _, vr in ipairs(variants) do
    local rows = {}
    for k = 1, 3 do
      note('P1 %s trial %d', vr.name, k)
      rows[k] = swapTrial(e, veh, 25, { spin = vr.spin, flip = vr.flip, gear = vr.gear, lateral = -3.6 })
    end
    local spun, settle, n, s5 = 0, 0, 0, 0
    for _, r in ipairs(rows) do
      if r.spun then spun = spun + 1 end
      if r.settle then settle, n = settle + r.settle, n + 1 end
      s5 = s5 + ((r.slips and r.slips.f5) or 0)
    end
    out[#out + 1] = { variant = vr.name, spun = spun, trials = #rows, settle_s = n > 0 and settle / n or nil,
      slipF5 = s5 / #rows, rows = rows }
  end
  giveBack(e)
  local best = out[1]
  for _, r in ipairs(out) do
    if r.spun < best.spun or (r.spun == best.spun and (r.slipF5 or 99) < (best.slipF5 or 99)) then best = r end
  end
  local verdict = string.format('best: %s (spun %d/%d, slip@5f %.2f m/s); flipped spun %d/3, no spin %d/3', best.variant,
    best.spun, best.trials, best.slipF5 or -1, out[2].spun, out[3].spun)
  if best.variant == 'spin flipped' then config.t.swapFlipSpin = true; verdict = verdict .. ' -> flip turned ON' end
  save('P1', verdict, out)
end

-- ------------------------------------------------------------------ P2
local function P2()
  local e, veh = borrow()
  local res = {}
  for _, order in ipairs({ 1, 2 }) do
    config.t.quatOrder = order
    local errs = {}
    for k = 1, 3 do
      local _, p, dir = playerFrame()
      local ang = math.rad(90 * k)
      local tdir = vec3(dir.x * math.cos(ang) - dir.y * math.sin(ang), dir.x * math.sin(ang) + dir.y * math.cos(ang), 0)
      real.teleVel(veh, ground(p + dir * 60), tdir, 0, real.clearOf(e, veh))
      wait(4)
      errs[k] = headingErr(veh, tdir)
    end
    local m = (errs[1] + errs[2] + errs[3]) / 3
    res[order] = { errs = errs, mean = m }
    note('P2 order %d: mean heading error %.1f deg', order, m)
  end
  local best = res[1].mean <= res[2].mean and 1 or 2
  config.t.quatOrder = best
  giveBack(e)
  save('P2', string.format('order %d lands on target (%.1f vs %.1f deg); set as default', best, res[best].mean,
    res[3 - best].mean), res)
end

-- ------------------------------------------------------------------ P3
local function avgFrame(sec)
  local t0, n, sum = now(), 0, 0
  while now() - t0 < sec do coroutine.yield(); n = n + 1; sum = sum + S.frameMs end
  return sum / math.max(1, n)
end

local function P3()
  local _, p, dir, right = playerFrame()
  local fake = {}
  local rows = {}
  local base = avgFrame(2)
  for _, N in ipairs({ 50, 100, 150 }) do
    for i = #fake + 1, N do
      local c = cars.newCar(cars.rng(i), false)
      local row, col = math.floor((i - 1) / 5), (i - 1) % 5
      c.px, c.py = p.x + dir.x * (25 + row * 9) + right.x * (col - 2) * 3.7, p.y + dir.y * (25 + row * 9) + right.y * (col - 2) * 3.7
      fake[i] = c
    end
    local set = {}
    for i = 1, N do set[fake[i]] = true end
    local poseOf = function(c) return c.px, c.py, (world.groundZ(c.px, c.py, p.z + 3) or p.z), dir.x, dir.y end
    local t0, n, sum, ours = now(), 0, 0, 0
    while now() - t0 < 3 do
      local a = now()
      puppets.update(set, poseOf, world.camera(), false, S.frame)
      ours = ours + (now() - a) * 1000
      coroutine.yield()
      n, sum = n + 1, sum + S.frameMs
    end
    rows[#rows + 1] = { puppets = N, frameMs = sum / n, deltaMs = sum / n - base, updateMs = ours / n, objects = puppets.stats.objects }
    note('P3 %d puppets: frame %.2f ms (+%.2f), update %.3f ms', N, sum / n, sum / n - base, ours / n)
  end
  puppets.update({}, function() end, nil, false, 0)
  save('P3', string.format('150 puppets: +%.2f ms frame, %.3f ms our update (base %.2f ms)', rows[3].deltaMs,
    rows[3].updateMs, base), { base = base, rows = rows, createMs = puppets.stats.createMs })
end

-- ------------------------------------------------------------------ P4
local function P4()
  local e, veh = borrow()
  local _, p, dir, right = playerFrame()
  local lane = right * -7.3          -- two lanes left of the player: keep it away from you
  local obstacle = cars.newCar(cars.rng(3), false)
  local op = ground(p + dir * 160 + lane)
  obstacle.px, obstacle.py, obstacle.pz = op.x, op.y, op.z
  local set = { [obstacle] = true }
  local poseOf = function(c) return c.px, c.py, c.pz, dir.x, dir.y end
  real.teleVel(veh, ground(p + dir * 40 + lane), dir, 18, real.clearOf(e, veh))
  veh:queueLuaCommand('if hwTrafficVE then hwTrafficVE.prime(18, nil, ' .. tostring(config.t.swapFlipSpin) .. ', true, true) end')
  veh:queueLuaCommand('ai.setMode("traffic"); ai.setAvoidCars("on"); ai.setSpeedMode("set"); ai.setSpeed(18)')
  local minGap, minV, t0 = math.huge, math.huge, now()
  while now() - t0 < 12 do
    puppets.update(set, poseOf, world.camera(), false, S.frame)
    coroutine.yield()
    local q = veh:getPosition()
    local gap = (op - q):dot(dir) - 2.4 - 2.4
    minGap = math.min(minGap, gap)
    if gap < 40 then minV = math.min(minV, veh:getVelocity():length()) end
  end
  puppets.update({}, function() end, nil, false, 0)
  giveBack(e)
  local sees = minGap > 0 and minV < 3
  save('P4', sees and string.format('YES: the AI stopped %.1f m before the puppet', minGap)
    or string.format('NO: the AI drove into the puppet (closest gap %.1f m, slowest %.1f m/s near it): our speed cap must do it', minGap, minV),
    { minGap = minGap, minSpeedNear = minV })
end

-- ------------------------------------------------------------------ P5
local function P5()
  local e, veh = borrow()
  local pv, p, dir, _, sp = playerFrame()
  if sp < 15 then error('drive at 60+ km/h on a straight road, then start P5') end
  real.teleVel(veh, ground(p - dir * 35), dir, sp, real.clearOf(e, veh))
  veh:queueLuaCommand(string.format('if hwTrafficVE then hwTrafficVE.prime(%.2f, nil, %s, true, true) end', sp, tostring(config.t.swapFlipSpin)))
  veh:queueLuaCommand(string.format('ai.setMode("chase"); ai.setTargetObjectID(%d); ai.setAvoidCars("on")', pv:getId()))
  local gaps, t0 = {}, now()
  while now() - t0 < 25 do
    coroutine.yield()
    local a, b = veh:getPosition(), pv:getPosition()
    local v = veh:getVelocity():length()
    if now() - t0 > 5 and v > 5 then gaps[#gaps + 1] = ((b - a):length() - 4.6) / v end
  end
  giveBack(e)
  table.sort(gaps)
  local med = gaps[math.floor(#gaps / 2) + 1] or -1
  save('P5', string.format('AI time gap behind the player: median %.2f s, 10%% %.2f s (model T = %.2f s)', med,
    gaps[math.max(1, math.floor(#gaps * 0.1))] or -1, config.v.T_s), { gaps = gaps })
end

-- ------------------------------------------------------------------ P6
local function P6()
  if not (S.W and S.onCorridor) then error('load a corridor and drive on it first') end
  local e, veh = borrow()
  local cw = S.cor.cways[S.playerCw]
  local s0 = S.player.s + 80
  local lane = 0
  local x, y, z, dx, dy = geo.sample(cw.line, s0, require('hwTraffic/micro').laneLat(cw, lane, s0))
  local dir = vec3(dx, dy, 0)
  real.teleVel(veh, ground(vec3(x, y, z)), dir, 22, real.clearOf(e, veh))
  veh:queueLuaCommand(string.format('if hwTrafficVE then hwTrafficVE.prime(22, nil, %s, true, true) end', tostring(config.t.swapFlipSpin)))
  local fake = { s = s0, lane = 0, v = 22, len = 4.6, v0f = 1 }
  local probeE = { vid = e.vid, car = fake, routeT = -1e9 }
  local lat, n, maxLat, speeds, t0 = 0, 0, 0, {}, now()
  while now() - t0 < 25 do
    real.route(probeE, cw, false)
    coroutine.yield()
    local c = world.vehCentre(veh)
    local s, l = geo.project(cw.line, c.x, c.y, fake.s, 200)
    if s then
      fake.s = s
      local err = math.abs(l - require('hwTraffic/micro').laneLat(cw, fake.lane, s))
      lat, n, maxLat = lat + err, n + 1, math.max(maxLat, err)
    end
    speeds[#speeds + 1] = veh:getVelocity():length()
  end
  giveBack(e)
  local vmean = 0
  for _, v in ipairs(speeds) do vmean = vmean + v end
  vmean = vmean / math.max(1, #speeds)
  save('P6', string.format('route %s; mean lane error %.2f m (max %.1f), mean speed %.1f km/h, %d route calls',
    probeE.routeErr and ('ERROR ' .. probeE.routeErr) or 'ok', lat / math.max(n, 1), maxLat, vmean * 3.6, real.stats.routeCalls),
    { meanLatErr = lat / math.max(n, 1), maxLatErr = maxLat, meanSpeed = vmean, routeErr = probeE.routeErr })
end

-- ------------------------------------------------------------------ P7
local function P7()
  local _, p, dir, right = playerFrame()
  local base = avgFrame(2)
  local rows = {}
  for _, N in ipairs({ 500, 1000, 2000, 3000 }) do
    local t0, n, sum, ours = now(), 0, 0, 0
    while now() - t0 < 3 do
      local a = now()
      for i = 1, N do
        local d = 50 + (i % 300) * 30
        local q = p + dir * d + right * ((math.floor(i / 300) % 6) - 3) * 3.7
        if i % 2 == 0 then world.drawSphere(q.x, q.y, q.z + 0.8, 0.5, { 0.3, 0.3, 0.3, 1 })
        else world.drawBox(q.x, q.y, q.z, dir.x, dir.y, 4.6, 1.9, 1.5, { 0.3, 0.3, 0.35, 1 }) end
      end
      ours = ours + (now() - a) * 1000
      coroutine.yield()
      n, sum = n + 1, sum + S.frameMs
    end
    rows[#rows + 1] = { n = N, frameMs = sum / n, deltaMs = sum / n - base, drawMs = ours / n }
    note('P7 %d impostors: draw %.2f ms, frame +%.2f ms', N, ours / n, sum / n - base)
  end
  -- a cap that keeps the draw under 0.6 ms
  local perItem = rows[#rows].drawMs / rows[#rows].n
  local cap = math.floor(0.6 / math.max(perItem, 1e-6))
  save('P7', string.format('%.1f us per impostor: about %d fit in 0.6 ms (3000 cost %.2f ms draw, +%.2f ms frame)',
    perItem * 1000, cap, rows[4].drawMs, rows[4].deltaMs), { base = base, rows = rows, suggestedCap = cap })
end

-- ------------------------------------------------------------------ P8 (passive)
local function P8()
  note('P8 is passive: drive on the corridor with real cars around; every BeamNG.Earth rebase is logged here')
  local t0 = now()
  while now() - t0 < 120 do coroutine.yield() end
  local worst = 0
  for _, r in ipairs(M.rebases) do worst = math.max(worst, r.maxJump or 0) end
  save('P8', string.format('%d rebases in 2 min, worst real-car jump vs model %.2f m', #M.rebases, worst), { rebases = M.rebases })
end

-- ------------------------------------------------------------------ P9
local function P9()
  local _, p, dir, right = playerFrame()
  local cands = {}
  local ok, list = pcall(function() return FS:findFiles('/vehicles/', '*.dae', -1, false, false) end)
  if ok and list then
    for _, f in ipairs(list) do
      local lf = f:lower()
      if lf:find('simple') or lf:find('traffic') or lf:find('lod') then cands[#cands + 1] = f end
      if #cands >= 12 then break end
    end
  end
  for _, b in ipairs(cars.BODIES) do cands[#cands + 1] = puppets.SHAPE_DIR .. b.name .. '.dae' end
  local g = scenetree.findObject('hwTrafficProbe') or (function()
    local gg = createObject('SimGroup'); gg.canSave = false; gg:registerObject('hwTrafficProbe'); scenetree.MissionGroup:addObject(gg); return gg
  end)()
  local rows, objs = {}, {}
  for i, shape in ipairs(cands) do
    local t = hptimer and hptimer()
    local o = createObject('TSStatic')
    o:setField('shapeName', 0, shape)
    o:setField('collisionType', 0, 'None')
    o.useInstanceRenderData, o.canSave = true, false
    o:registerObject('')
    g:addObject(o)
    local q = ground(p + dir * (20 + (i - 1) * 8) + right * 7.3)
    local rot = quatFromDir(vec3(dir.x, dir.y, 0), vec3(0, 0, 1))
    o:setPosRot(q.x, q.y, q.z, rot.x, rot.y, rot.z, rot.w)
    local ms = t and t:stop() or nil
    local size = -1
    pcall(function() local b = o:getWorldBox(); local ex = b:getExtents(); size = math.max(ex.x, ex.y, ex.z) end)
    rows[#rows + 1] = { shape = shape, loaded = size > 0.3, size = size, createMs = ms }
    objs[#objs + 1] = { o = o, q = q }
  end
  -- show for 15 s with an arrow: the arrow points where the puppets drive; a mesh facing the other way needs puppetFlip
  local t0 = now()
  while now() - t0 < 15 do
    for _, x in ipairs(objs) do
      world.drawLine(x.q.x, x.q.y, x.q.z + 2.5, x.q.x + dir.x * 4, x.q.y + dir.y * 4, x.q.z + 2.5, { 1, 1, 0, 1 })
    end
    coroutine.yield()
  end
  for _, x in ipairs(objs) do x.o:delete() end
  local okN, game = 0, 0
  for i, r in ipairs(rows) do if r.loaded then okN = okN + 1; if i <= #rows - #cars.BODIES then game = game + 1 end end end
  save('P9', string.format('%d of %d meshes loaded as TSStatic (%d of the game\'s vehicle meshes); check the yellow arrows: puppets must face them',
    okN, #rows, game), { rows = rows })
end

-- ------------------------------------------------------------------ P10
-- The near tier question (0.5.2): can the real in-game model of a pool car be shown without its physics? BeamNG
-- documents no per-vehicle physics pause, and a switched-off (setActive 0) car is hidden too. This tries what is left
-- and takes a screenshot of each stage, so the answer is in the files even if nobody watched:
--   a) the car switched on, standing 18 m ahead (reference look + frame time)
--   b) the engine methods on the vehicle object whose names hint at physics, freezing, sleep, LOD or hiding
--   c) switched off, then setHidden(false): still visible? frame time?
--   d) each of the car model's own .dae files as a TSStatic at the same spot (the car's look, without physics?)
local function frameAvg(sec)
  local t0, n, sum = now(), 0, 0
  while now() - t0 < sec do coroutine.yield(); n = n + 1; sum = sum + (S.frameMs or 0) end
  return n > 0 and sum / n or 0
end

local function P10()
  local capture = require('hwTraffic/capture')
  local e, veh = borrow()
  local _, p, dir, right = playerFrame()
  local at = ground(p + dir * 18 - right * 3.65)
  local stamp = os.date('%Y%m%d_%H%M%S')
  local shots = {}
  local function shot(tag)
    local f = 'settings/hwTraffic/probes/P10_' .. stamp .. '_' .. tag
    local ok = capture.screenshot(f)
    shots[#shots + 1] = { stage = tag, file = f, ok = ok }
    wait(3)
  end
  local label = ''
  local function show(sec)
    local t0 = now()
    while now() - t0 < sec do
      world.drawText(at.x, at.y, at.z + 3, 'P10 ' .. label, { 1, 1, 0, 1 })
      coroutine.yield()
    end
  end
  local data = { model = e.model, stages = {} }
  -- a) switched on
  real.teleVel(veh, at, dir, 0, real.clearOf(e, veh))
  veh:queueLuaCommand('ai.setMode("disabled")')
  label = 'a: real car, physics on'
  show(2)
  data.stages.active = { frameMs = frameAvg(2) }
  shot('a_active')
  -- b) methods
  local names = {}
  pcall(function()
    local mt = getmetatable(veh)
    local seen = {}
    local function scan(t, depth)
      if type(t) ~= 'table' or seen[t] or depth > 4 then return end
      seen[t] = true
      for k, val in pairs(t) do
        if type(k) == 'string' then
          local lk = k:lower()
          if lk:find('phys') or lk:find('freez') or lk:find('sleep') or lk:find('activ') or lk:find('hid')
            or lk:find('lod') or lk:find('static') or lk:find('render') or lk:find('simul') then names[#names + 1] = k end
        end
        if k == '__index' or k == '___getset' or type(val) == 'table' then scan(val, depth + 1) end
      end
    end
    scan(mt, 0)
  end)
  table.sort(names)
  data.methods = names
  note('P10 methods: %s', table.concat(names, ', '))
  -- c) switched off, then unhidden
  pcall(function() veh:setActive(0) end)
  wait(10)
  local function hiddenState()
    local okH, h = pcall(function() return veh:isHidden() end)
    if okH then return tostring(h) end
    local okF, f = pcall(function() return veh.hidden end)
    return okF and tostring(f) or '?'
  end
  data.stages.inactive = { hiddenAfterOff = hiddenState() }
  local okU, errU = pcall(function() veh:setHidden(false) end)
  wait(30)
  data.stages.inactive.unhideCall = okU and 'ok' or tostring(errU)
  data.stages.inactive.hiddenAfterUnhide = hiddenState()
  label = 'c: switched off + unhidden: visible?'
  show(1.5)
  data.stages.inactive.frameMs = frameAvg(2)
  shot('c_off_unhidden')
  -- d) the model's own files as static meshes
  local files = {}
  pcall(function() files = FS:findFiles('/vehicles/' .. tostring(e.model) .. '/', '*.dae', -1, false, false) or {} end)
  data.daeCount = #files
  data.statics = {}
  local g = scenetree.findObject('hwTrafficProbe') or (function()
    local gg = createObject('SimGroup'); gg.canSave = false; gg:registerObject('hwTrafficProbe'); scenetree.MissionGroup:addObject(gg); return gg
  end)()
  local rot = quatFromDir(vec3(dir.x, dir.y, 0), vec3(0, 0, 1))
  for i = 1, math.min(4, #files) do
    local row = { file = files[i] }
    local okS, errS = pcall(function()
      local t = hptimer and hptimer()
      local o = createObject('TSStatic')
      o:setField('shapeName', 0, files[i])
      o:setField('collisionType', 0, 'None')
      o.useInstanceRenderData, o.canSave = true, false
      o:registerObject('')
      g:addObject(o)
      o:setPosRot(at.x, at.y, at.z, rot.x, rot.y, rot.z, rot.w)
      row.createMs = t and t:stop() or nil
      pcall(function() local b = o:getWorldBox(); local ex = b:getExtents(); row.size = { ex.x, ex.y, ex.z } end)
      label = 'd' .. i .. ': ' .. files[i]:match('[^/]+$') .. ' as a static mesh'
      show(1.5)
      shot('d' .. i .. '_static')
      o:delete()
    end)
    if not okS then row.err = tostring(errS) end
    data.statics[#data.statics + 1] = row
  end
  -- back to the pool
  pcall(function() veh:setActive(1) end)
  wait(5)
  giveBack(e)
  data.shots = shots
  local nStatic = 0
  for _, r in ipairs(data.statics) do if r.size and math.max(r.size[1], r.size[2], r.size[3]) > 0.3 then nStatic = nStatic + 1 end end
  save('P10', string.format('model %s: %d engine methods matched; switched-off car hidden=%s after unhide; '
    .. '%d of %d model files load as static meshes. Send the screenshots (probes folder) to judge the look',
    tostring(e.model), #names, data.stages.inactive.hiddenAfterUnhide, nStatic, #data.statics), data)
end

M.list = {
  { id = 'P1', name = 'Swap spin-out A/B', fn = P1, needs = 'traffic' },
  { id = 'P2', name = 'Quaternion order', fn = P2, needs = 'traffic' },
  { id = 'P3', name = 'Puppet cost', fn = P3 },
  { id = 'P4', name = 'AI sees TSStatic', fn = P4, needs = 'traffic' },
  { id = 'P5', name = 'AI headway (drive 60+ km/h)', fn = P5, needs = 'traffic' },
  { id = 'P6', name = 'driveUsingPath on corridor', fn = P6, needs = 'corridor' },
  { id = 'P7', name = 'Impostor cost', fn = P7 },
  { id = 'P8', name = 'Rebase watch (2 min)', fn = P8 },
  { id = 'P9', name = 'Simplified mesh as TSStatic', fn = P9 },
  { id = 'P10', name = 'Near tier: car without physics (stand still)', fn = P10, needs = 'traffic' },
}

function M.start(id)
  if M.running then return false, 'probe ' .. M.running.id .. ' is running' end
  for _, p in ipairs(M.list) do
    if p.id == id then
      M.running = { id = id, co = coroutine.create(p.fn), log = {}, t0 = now() }
      M.results[id] = { verdict = 'running...' }
      return true
    end
  end
  return false, 'unknown probe'
end

function M.cancel()
  if M.running then M.results[M.running.id] = { verdict = 'cancelled' }; M.running = nil end
  for _, e in ipairs(real.pool) do if e.state == 'probe' then real.park(e) end end
end

function M.update(dt, state)
  S = state
  local r = M.running
  if not r then return end
  local ok, err = coroutine.resume(r.co)
  if not ok then
    M.results[r.id] = { verdict = 'ERROR: ' .. tostring(err) }
    diag.log('E', 'probe', '%s: %s', r.id, tostring(err))
    M.running = nil
    for _, e in ipairs(real.pool) do if e.state == 'probe' then real.park(e) end end
  elseif coroutine.status(r.co) == 'dead' then
    M.running = nil
  end
end

function M.onSlip(vid, tag, slip) slips[vid] = slips[vid] or {}; slips[vid][tag] = slip end
function M.onPrime(vid, text) primes[vid] = text end
function M.onAiReport(vid, tag, mode) ais[vid] = { tag = tag, mode = mode } end
function M.onReset() end

-- P8: after a rebase, how far bound real cars sit from their model lane (next frames)
function M.onRebase(info, state)
  local rec = { t = now(), lat = info and info.lat, lon = info and info.lon, purpose = info and info.purpose, maxJump = 0 }
  M.rebases[#M.rebases + 1] = rec
  if #M.rebases > 50 then table.remove(M.rebases, 1) end
  if state and state.W then
    for _, e in ipairs(real.pool) do
      if e.state == 'bound' and e.car then
        local veh = world.getObj(e.vid)
        local ms = state.W.mic[e.car.cwId]
        if veh and ms then
          local c = world.vehCentre(veh)
          local s = geo.project(ms.cw.line, c.x, c.y)
          if s then rec.maxJump = math.max(rec.maxJump, math.abs(s + e.car.len / 2 - e.car.s)) end
        end
      end
    end
  end
end

return M
