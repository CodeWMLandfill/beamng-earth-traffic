-- hwTrafficDev/autopilot: the player car drives itself along the loaded corridor at highway speed, for bug hunting
-- while moving (Aidan, 2026-12-03: "find bugs while the player is moving, a very different gameplay state").
-- The game's traffic AI ('traffic' mode) left the freeway at the first exit on Earth, so the player gets what our
-- real cars get: ai.driveUsingPath on game road-graph nodes that lie on our carriageway, 150..1500 m ahead, planned
-- again when 600 m are left. A plain lane keeper on our own line, not a driving model.
-- Each second one line goes to runs/<run>/drive.jsonl: where the player is on the corridor, speed, cars near the
-- player on each carriageway, drawn counts, corridor moves / reloads, so pops, empty roads and reloads show up.
local M = {}
M.on, M.file, M.speed = false, nil, 29
local acc, planT, wpEnd, lastKey = 0, -1e9, nil, nil
local P = function(n) return package.loaded['hwTraffic/' .. n] end

local function S() local m = rawget(_G, 'hwTraffic_main'); return m and m.S end

-- 'pursuit' (default since 2026-12-03 drive 3: the game AI on BeamNG.Earth drifted off I-90 even with good waypoints):
-- our own lane keeper. Each frame: steer toward a point LOOK m ahead on the lane centre of our line (pure pursuit),
-- throttle / brake on the speed error. Needs no road graph, so gaps and graph quirks do not stop the test drive.
-- 'ai': the game AI on road-graph waypoints, as before.
M.mode = 'pursuit'
local integ = 0
local function pursue(veh, S1, dt)
  local geo, micro = P('geo'), P('micro')
  local cw = S1.cor.cways[S1.playerCw]
  local vel = veh:getVelocity()
  local v = math.sqrt(vel.x ^ 2 + vel.y ^ 2)
  local lane = math.max(0, math.min((S1.player.lane or 0), 3))
  M.lane = M.lane or lane
  local look = math.max(18, v * 1.3)
  local sT = math.min(cw.line.length - 1, S1.player.s + look)
  -- shoulder driving (owner 2026-12-03: "I often drive faster than traffic in the shoulder"): a virtual lane just
  -- outside the right edge ('right') or the median edge ('left'), at the set speed, no car following
  local latT
  if M.chaos then
    -- contact stress (Aidan, 2026-12-04: "do anything you can to break this"): 'weave' sweeps from the median
    -- shoulder to the right shoulder and back every 6 s; 'swerve' rides the right shoulder and darts into a random
    -- lane for 0.8-1.8 s every 1.5-4.5 s
    local nl = math.max(1, math.floor(micro.lanesSmooth(cw, sT) + 0.5))
    local r, l = micro.laneLat(cw, -1, sT), micro.laneLat(cw, nl, sT)
    local tw = (P('world') and P('world').now() or os.clock())
    if M.chaos == 'weave' then
      latT = (r + l) / 2 + (r - l) / 2 * math.sin(tw * 2 * math.pi / 6)
    else
      M.sw = M.sw or { next = tw + 1, untilT = -1 }
      if tw >= M.sw.next then
        M.sw.untilT = tw + 0.8 + math.random()
        M.sw.next = M.sw.untilT + 1.5 + 3 * math.random()
        M.sw.lat = micro.laneLat(cw, math.random(0, nl - 1), sT)
      end
      latT = tw < M.sw.untilT and M.sw.lat or r
    end
  elseif M.shoulder then
    local nl = math.max(1, math.floor(micro.lanesSmooth(cw, sT) + 0.5))
    latT = micro.laneLat(cw, M.shoulder == 'right' and -1 or nl, sT)   -- lane 0 is the rightmost
  else
    latT = micro.laneLat(cw, M.lane, sT)
  end
  local lf = P('lanefix')
  if lf and lf.map then latT = lf.map(cw, sT, latT) end      -- the game's lanes, as the cars are drawn
  local x, y = geo.sample(cw.line, sT, latT)
  local p = veh:getPosition()
  local d = veh:getDirectionVector()
  local tx, ty = x - p.x, y - p.y
  local ang = math.atan2(d.x * ty - d.y * tx, d.x * tx + d.y * ty)    -- > 0: the point is to the left
  local steer = math.max(-1, math.min(1, -M.steerGain * ang))
  -- car following (I-405 drive 2026-12-03: the test car drove into the back of a queue and rolled): the nearest
  -- model car ahead in our lane sets a speed that keeps 1.5 s + 8 m behind it
  local vT, gapMin = M.speed, nil
  for _, c in ipairs((M.shoulder or M.ram or M.chaos) and {} or S1.W.mic[S1.playerCw].cars) do
    if c ~= S1.player and c.lane == M.lane and c.s > S1.player.s then
      local gap = c.s - (c.len or 4.6) / 2 - (S1.player.s + 2.4)
      if not gapMin or gap < gapMin then gapMin = gap; M.leadV = c.v end
    end
  end
  if gapMin then
    local want = v * 1.5 + 8
    if gapMin < want * 2 then vT = math.max(0, math.min(M.speed, (M.leadV or 0) + (gapMin - want) * 0.4)) end
  end
  M.gap = gapMin
  -- overnight 2026-12-04 (long-i405): the test car stood 20 minutes behind a wreck in its lane. Held up nearly
  -- stopped for 10 s: move one lane over (left if it can, else right)
  if gapMin and gapMin < 15 and v < 1 then
    M.heldT = (M.heldT or 0) + (dt or 0)
    if M.heldT > 10 then
      local micro2 = P('micro')
      local n = math.max(1, math.floor(micro2.lanesSmooth(cw, S1.player.s) + 0.5))
      M.lane = (M.lane + 1 < n) and M.lane + 1 or math.max(0, M.lane - 1)
      M.heldT, M.laneMoves = 0, (M.laneMoves or 0) + 1
    end
  else
    M.heldT = 0
  end
  local err = vT - v
  integ = math.max(-5, math.min(5, integ + err * (dt or 0)))
  local u = 0.15 * err + 0.03 * integ
  local thr, brk = math.max(0, math.min(1, u)), math.max(0, math.min(1, -u * 0.6))
  if gapMin and gapMin < 6 then thr, brk = 0, 1 end
  veh:queueLuaCommand(string.format('input.event("steering", %.4f, 2); input.event("throttle", %.3f, 2); '
    .. 'input.event("brake", %.3f, 2)', steer, thr, brk))
  M.lastAng = ang
end
M.steerGain = 2.0

local function plan(veh, S1, force)
  local geo, ground, config = P('geo'), P('ground'), P('config')
  if not (S1 and S1.onCorridor and S1.playerCw and S1.player) then return 'off corridor' end
  local cw = S1.cor.cways[S1.playerCw]
  local s0 = S1.player.s
  if not force and wpEnd and s0 < wpEnd - 600 then return nil end
  local ok, m = pcall(map.getMap)
  if not ok or not m or not m.nodes then return 'no road graph' end
  local wps, seen = {}, {}
  local halfW = 2 * config.v.laneWidth_m + 3
  local lastS
  local ng = P('navgap')
  local gapS = ng and ng.first(cw, s0, s0 + 1500)
  for d = 150, 1500, 150 do
    local s = math.min(cw.line.length - 5, s0 + d)
    if gapS and s > gapS - 20 then break end
    local x, y, z = geo.sample(cw.line, s, 0)
    local zr = ground.at(cw, s) or z
    local ok2, n1, n2 = pcall(map.findClosestRoad, vec3(x, y, zr + 1))
    if ok2 and n1 and n2 then
      local best, bs
      for _, n in ipairs({ n1, n2 }) do
        local node = m.nodes[n]
        if node and node.pos and math.abs(node.pos.z - zr) < 4 then
          local ns, nlat = geo.project(cw.line, node.pos.x, node.pos.y, s, 200)
          if ns and math.abs(nlat) < halfW and ns > s0 + 40 and (not bs or ns > bs) then best, bs = n, ns end
        end
      end
      if best and not seen[best] then seen[best] = true; wps[#wps + 1] = string.format('%q', best); lastS = bs end
    end
    if s >= cw.line.length - 5 then break end
  end
  if #wps == 0 then return 'no nodes ahead' end
  local key = table.concat(wps, ',')
  wpEnd = lastS
  if key == lastKey and not force then return nil end
  lastKey = key
  veh:queueLuaCommand(string.format('ai.driveUsingPath({wpTargetList = {%s}, driveInLane = "on", avoidCars = "on", '
    .. 'routeSpeed = %.2f, routeSpeedMode = "limit", aggression = 0.3})', key, M.speed))
  return 'planned ' .. #wps
end

-- Launch (owner 2026-12-03, watching the test: "it held up a lot of traffic first", "crashed into a car as it turned
-- into the road"): the car is put straight into a lane at the drive speed, in the biggest gap of model cars within
-- 300 m of where it stands, so it joins the flow instead of pulling out of the shoulder in front of it.
local function launch(veh, S1, v)
  local geo, micro, ground, real = P('geo'), P('micro'), P('ground'), P('real')
  if not (S1 and S1.cor and S1.playerCw and S1.player and S1.W) then return nil, 'not on the corridor' end
  local cw = S1.cor.cways[S1.playerCw]
  local cars = S1.W.mic[S1.playerCw].cars
  local nl = math.max(1, math.floor(micro.lanesSmooth(cw, S1.player.s) + 0.5))
  local best
  for lane = math.min(1, nl - 1), 0, -1 do
    local ss = {}
    for _, c in ipairs(cars) do
      if c.lane == lane and math.abs(c.s - S1.player.s) < 600 then
        ss[#ss + 1] = c.s
        -- a soft body's body can be metres from its model place: keep 25 m clear of it (load-i405 2026-12-03: the
        -- test car was set down onto one and stuck on its bonnet for the whole drive)
        if c.vid then ss[#ss + 1], ss[#ss + 2] = c.s - 25, c.s + 25 end
      end
    end
    ss[#ss + 1], ss[#ss + 2] = S1.player.s - 600, S1.player.s + 600
    table.sort(ss)
    for i = 1, #ss - 1 do
      local mid = (ss[i] + ss[i + 1]) / 2
      local gap = ss[i + 1] - ss[i]
      if math.abs(mid - S1.player.s) < 300 and (not best or gap > best.gap) then best = { lane = lane, s = mid, gap = gap } end
    end
  end
  if not best then return nil, 'no gap' end
  -- at the speed of the car ahead in that lane, not the drive speed (load-i405 2026-12-03: launched at 105 km/h into
  -- a 37 m gap of a jam, into the car ahead within a second)
  local ahead
  for _, c in ipairs(cars) do
    if c.lane == best.lane and c.s > best.s and (not ahead or c.s < ahead.s) then ahead = c end
  end
  if ahead and ahead.s - best.s < 300 then v = math.min(v, math.max(0, ahead.v or 0)) end
  local x, y, z, dx, dy = geo.sample(cw.line, best.s, micro.laneLat(cw, best.lane, best.s))
  local zr = ground.at(cw, best.s) or ground.near(cw, best.s) or z
  local ok, err = pcall(real.teleVel, veh, vec3(x, y, zr), vec3(dx, dy, 0):normalized(), v, 0.6)
  if not ok then return nil, tostring(err) end
  pcall(real.prime, veh, v)                       -- a gear for the speed, as a swapped-in car gets
  M.lane = best.lane
  return { lane = best.lane, s = math.floor(best.s), gap = math.floor(best.gap), v = math.floor(v * 3.6) }
end

function M.start(path, openAny, speed_kmh, doLaunch, shoulder, ram, chaos)
  M.stop()
  M.ram = ram
  M.chaos, M.sw = chaos, nil
  M.file = (openAny or io.open)(path, 'a')
  M.on, M.speed, acc, planT, wpEnd, lastKey = true, (speed_kmh or 105) / 3.6, 0, -1e9, nil, nil
  M.stats = { plans = 0, offT = 0, lastWhy = nil }
  M.lane, integ = nil, 0
  M.shoulder = shoulder
  local world = P('world')
  local veh = world and world.playerVehicle()
  if veh and M.mode == 'pursuit' then pcall(function() veh:queueLuaCommand('ai.setMode("disabled")') end) end
  local placed, why
  if doLaunch and veh and not shoulder then placed, why = launch(veh, S(), M.speed) end
  return { ok = M.file ~= nil, path = path, mode = M.mode, launch = placed or why }
end

function M.stop()
  if M.file then M.file:close() end
  M.file, M.on = nil, false
  local world = P('world')
  local veh = world and world.playerVehicle()
  if veh then pcall(function() veh:queueLuaCommand('ai.setMode("disabled"); input.event("steering", 0, 2); '
    .. 'input.event("throttle", 0, 2); input.event("brake", 0, 2)') end) end
  return { ok = true, stats = M.stats }
end

local enc = function(v) return require('hwTraffic/diag').json(v) end

-- Swap watch (owner 2026-12-03: "I don't want the swap from soft body to simulated cars causing weird traffic
-- anomalies"). Every frame, model cars within 400 m of the player: seconds of hard braking (< -3 m/s2) and seconds
-- of following, split by what they follow (a soft body, the player, a model car); each soft body's speed against
-- the model cars in its lane within 150 m; and each swap's speed then and 3 s later. Summed per second into the
-- drive line as `sw`, read by drive_report.py. Measures only.
local SW_R, SW_HARD, SW_FOLLOW = 400, -3, 80
local swAcc, swTrack, swSeen = nil, {}, 0
local function swReset() swAcc = { exp = { real = 0, player = 0, model = 0 }, hard = { real = 0, player = 0, model = 0 },
  dv = 0, dv2 = 0, dvn = 0, dvMax = 0, cv = 0, cv2 = 0, cvn = 0, sep = 0, blown = 0 } end
local swSep = {}
function M.swapWatch(S1, veh, dt, t)
  if not (S1.W and S1.cor) or dt <= 0 then return end
  if not swAcc then swReset() end
  local geo = P('geo')
  local pos = veh:getPosition()
  for _, id in ipairs(S1.cor.order) do
    local ms = S1.W.mic[id]
    local sP = geo.project(S1.cor.cways[id].line, pos.x, pos.y)
    if sP and ms then
      -- own lane lists (micro.sortLanes refills the model's ms.by: no side effects on the model)
      local by = {}
      for _, c in ipairs(ms.cars) do
        local l = by[c.lane]
        if not l then l = {}; by[c.lane] = l end
        l[#l + 1] = c
      end
      for _, l in pairs(by) do table.sort(l, function(a, b) return a.s < b.s end) end
      swAcc.sep = swAcc.sep + ((ms.stats.separated or 0) - (swSep[id] or ms.stats.separated or 0))
      swSep[id] = ms.stats.separated or 0
      for _, arr in pairs(by) do
        for i, c in ipairs(arr) do
          if math.abs(c.s - sP) < SW_R then
            local lead = arr[i + 1]
            if not c.pinned and lead and lead.s - c.s < SW_FOLLOW then
              local k = lead == S1.player and 'player' or lead.tier == 'real' and 'real' or 'model'
              swAcc.exp[k] = swAcc.exp[k] + dt
              if (c.acc or 0) < SW_HARD then swAcc.hard[k] = swAcc.hard[k] + dt end
            end
            -- own speed minus the model cars in the lane within 150 m: for soft bodies, and as the control the same
            -- for model cars (a car in a queue reads slow either way)
            -- a soft body over 70 m/s is a physics blow-up (a crash), counted apart, not a speed
            if c.tier == 'real' and c.v > 70 then swAcc.blown = swAcc.blown + dt
            elseif c.tier == 'real' or not c.pinned then
              local sum, n = 0, 0
              for _, o in ipairs(arr) do
                if o ~= c and not o.pinned and math.abs(o.s - c.s) < 150 then sum, n = sum + o.v, n + 1 end
              end
              if n >= 2 then
                local d = c.v - sum / n
                if c.tier == 'real' then
                  swAcc.dv, swAcc.dv2, swAcc.dvn = swAcc.dv + d * dt, swAcc.dv2 + d * d * dt, swAcc.dvn + dt
                  if math.abs(d) > math.abs(swAcc.dvMax) then swAcc.dvMax = d end
                else
                  swAcc.cv, swAcc.cv2, swAcc.cvn = swAcc.cv + d * dt, swAcc.cv2 + d * d * dt, swAcc.cvn + dt
                end
              end
            end
          end
        end
      end
    end
  end
  -- swaps: speed at the swap and 3 s later, by car id
  local real = P('real')
  local sw = real and real.swaps
  if sw then
    if #sw < swSeen then swSeen = 0 end
    for i = swSeen + 1, #sw do
      local r = sw[i]
      swTrack[#swTrack + 1] = { dir = r.dir, car = r.car, v0 = r.v, t0 = t, tier = r.tier }
    end
    swSeen = #sw
  end
end
local function swFind(S1, id)
  for _, cid in ipairs(S1.cor.order) do
    for _, c in ipairs(S1.W.mic[cid].cars) do if c.id == id then return c end end
  end
end
local function swFlush(S1, t)
  if not swAcc then return nil end
  local out = { exp = {}, hard = {} }
  for k, v in pairs(swAcc.exp) do out.exp[k] = math.floor(v * 10) / 10; out.hard[k] = math.floor(swAcc.hard[k] * 10) / 10 end
  if swAcc.dvn > 0 then
    local m = swAcc.dv / swAcc.dvn
    out.dv = math.floor(m * 36) / 10
    out.dvSd = math.floor(math.sqrt(math.max(0, swAcc.dv2 / swAcc.dvn - m * m)) * 36) / 10
    out.dvMax = math.floor(swAcc.dvMax * 36) / 10
    out.dvT = math.floor(swAcc.dvn * 10) / 10
  end
  if swAcc.cvn > 0 then
    local m = swAcc.cv / swAcc.cvn
    out.cv = math.floor(m * 36) / 10
    out.cvSd = math.floor(math.sqrt(math.max(0, swAcc.cv2 / swAcc.cvn - m * m)) * 36) / 10
    out.cvT = math.floor(swAcc.cvn * 10) / 10
  end
  out.sep = swAcc.sep
  out.blown = math.floor(swAcc.blown * 10) / 10
  local keep, done = {}, {}
  for _, r in ipairs(swTrack) do
    if t - r.t0 >= 3 then
      local c = S1.W and swFind(S1, r.car)
      done[#done + 1] = { dir = r.dir, car = r.car, tier = r.tier, v0 = r.v0 and math.floor(r.v0 * 36) / 10,
        v3 = c and math.floor(c.v * 36) / 10, now = c and c.tier }
    else keep[#keep + 1] = r end
  end
  swTrack = keep
  if #done > 0 then out.swaps = done end
  swReset()
  return out
end

function M.update(dtReal)
  if not M.on then return end
  local world = P('world')
  local veh = world and world.playerVehicle()
  local S1 = S()
  if not veh or not S1 then return end
  local t = world.now()
  if M.mode == 'pursuit' then
    if S1.onCorridor and S1.playerCw and S1.player then
      pursue(veh, S1, dtReal)
      M.stats.lastWhy = 'pursuit'
    else
      veh:queueLuaCommand('input.event("throttle", 0, 2); input.event("brake", 0.5, 2)')
      M.stats.lastWhy = 'off corridor'
    end
  end
  -- a gap in the game's road graph (a bridge BeamNG.Earth left out, navgap.lua) right ahead: the AI cannot drive it
  -- (2026-12-03 the test car left I-90 there), so the car is put across it at its speed, the way it would come out
  local ng = P('navgap')
  if M.mode == 'ai' and ng and S1.onCorridor and S1.playerCw and S1.player and (not M.hopT or t - M.hopT > 3) then
    local cw = S1.cor.cways[S1.playerCw]
    local g = ng.first(cw, S1.player.s, S1.player.s + 40)
    if g then
      local st = ng.state[cw.id]
      local i = math.floor(g / ng.STEP)
      while st and st.bad[i] and i < math.floor(g / ng.STEP) + 80 do i = i + 1 end
      local sOut = (i + 1) * ng.STEP
      local geo, ground, real = P('geo'), P('ground'), P('real')
      local lat = P('micro').laneLat(cw, math.max(0, S1.player.lane or 0), sOut)
      local x, y, z, dx, dy = geo.sample(cw.line, sOut, lat)
      local zr = ground.at(cw, sOut) or ground.near(cw, sOut) or z
      local vel = veh:getVelocity()
      local v = math.sqrt(vel.x ^ 2 + vel.y ^ 2)
      pcall(real.teleVel, veh, vec3(x, y, zr), vec3(dx, dy, 0):normalized(), v, 0.6)
      M.hopT, M.stats.hops = t, (M.stats.hops or 0) + 1
      M.stats.lastWhy = string.format('hopped a road-graph gap %d-%d m', g, sOut)
      planT, wpEnd, lastKey = -1e9, nil, nil
      return
    end
  end
  if M.mode == 'ai' and t - planT > 2 then
    planT = t
    local why = plan(veh, S1, false)
    if why then M.stats.lastWhy = why; if why:sub(1, 7) == 'planned' then M.stats.plans = M.stats.plans + 1 end end
  end
  M.swapWatch(S1, veh, dtReal or 0, t)
  acc = acc + (dtReal or 0)
  if acc < 1 or not M.file then return end
  acc = 0
  local vel = veh:getVelocity()
  local line = { k = 'dr', t = math.floor(t * 100) / 100, onC = S1.onCorridor and 1 or 0, cw = S1.playerCw,
    s = S1.player and math.floor(S1.player.s), lane = S1.player and S1.player.lane,
    v = math.floor(math.sqrt(vel.x ^ 2 + vel.y ^ 2) * 3.6), why = M.stats.lastWhy, cor = S1.cor and S1.cor.name,
    ang = M.lastAng and math.floor(math.deg(M.lastAng) * 10) / 10, gap = M.gap and math.floor(M.gap) }
  local pos = veh:getPosition()
  line.x, line.y, line.z = math.floor(pos.x), math.floor(pos.y), math.floor(pos.z * 10) / 10
  if S1.W and S1.cor then
    local geo = P('geo')
    local per = {}
    for _, id in ipairs(S1.cor.order) do
      local cw = S1.cor.cways[id]
      local sP, lat = geo.project(cw.line, pos.x, pos.y)
      local n1, n3, ahead = 0, 0, 0
      if sP then
        for _, c in ipairs(S1.W.mic[id].cars) do
          local d = math.abs(c.s - sP)
          if d < 1000 then n1 = n1 + 1 end
          if d < 300 then n3 = n3 + 1 end
        end
      end
      per[#per + 1] = { id = id, n1k = n1, n300 = n3, lat = lat and math.floor(lat * 10) / 10, len = math.floor(cw.line.length) }
      ahead = ahead
    end
    line.cw_ = per
    line.sw = swFlush(S1, t)
  end
  local nm, pp, imp, st = P('nearmodels'), P('puppets'), P('impostors'), P('stream')
  line.near = nm and nm.stats.shown
  line.pup = pp and pp.stats and pp.stats.shown
  line.imp = imp and imp.stats and imp.stats.drawn
  line.impView = imp and imp.stats and imp.stats.inView
  line.impCull = imp and imp.stats and imp.stats.culled
  line.impRange = imp and imp.stats and imp.stats.range
  line.moves, line.reloads = st and st.stats.moves, st and st.stats.reloads
  -- soft-body crashes: damage of each of our bound cars (map.objects[vid].damage), new damage since last second
  local real = P('real')
  local mo = rawget(_G, 'map') and map.objects
  if real and mo then
    M.dmg = M.dmg or {}
    local hits, bound = {}, 0
    for _, e in ipairs(real.pool) do
      local o = mo[e.vid]
      if e.state == 'bound' then bound = bound + 1 end
      if o and o.damage then
        local prev = M.dmg[e.vid]
        if e.state == 'bound' and prev and o.damage - prev > 50 then
          hits[#hits + 1] = { vid = e.vid, dmg = math.floor(o.damage - prev), car = e.car and e.car.id, lane = e.car and e.car.lane,
            v = e.car and math.floor(e.car.v * 3.6) }
        end
        M.dmg[e.vid] = o.damage
      end
    end
    line.bound = bound
    if #hits > 0 then line.crash = hits end
  end
  local g = P('ground')
  if g then local n, e = g.summary(); line.gEst = n > 0 and math.floor(e / n * 100) or nil end
  M.file:write(enc(line), '\n')
  M.file:flush()
end

return M
