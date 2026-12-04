-- Adversarial contact stress (Aidan, 2026-12-04: "the player must NEVER touch a model car"). Runs the whole mod
-- (hwTraffic_main) frame by frame on the fake engine (engine_stub.lua) while a scripted player tries to drive into model
-- cars: very fast in lanes and on both shoulders, wrong way, weaving, sudden swerves, reversing, stopped in a lane,
-- teleports and resets into traffic, frame hitches, slow binds, a physics cap of 1-10.
--
-- The oracle reads only what the engine was told to draw, never the mod's own bookkeeping: every TSStatic that is not
-- hidden, placed by its last setPosRot (position + rotation), its object box (getObjBox) and scale, and every box the
-- debug drawer drew (impostors). Those boxes against the player's oriented box, in 3D, with no padding. The objects
-- posed in frame f are tested against the player swept from his pose in f to his pose in f + 1 (he keeps moving while
-- the frame the mod posed is drawn; sub-steps of 0.4 m). A model overlapping him is a FAIL frame, unless a soft body
-- sits on that model (the cross-fade of a swap: he touches the soft body), for at most COVER_MAX_S per object.
-- Contrarian pass on the harness (2026-12-04, 14 findings) folded in: LOD 0 drawn (simple_traffic fixture), swept
-- one-frame lag, impostor boxes, long-car gate, time-limited cover, cap from active vehicles, per-car vanish,
-- random/lost resets, bind pose noise, no-protection twins (a scenario only counts if its twin fails).
--
-- run(P) -> result table. One scenario per Lua state (tools/stress_contact.py runs them in parallel).
local R = {}

local function yawFwd(q)
  -- stub quatFromDir: +Y maps to dir; yaw = 2 atan2(qz, qw); forward = (-sin yaw, cos yaw)
  local yaw = 2 * math.atan2(q.z or 0, q.w or 1)
  return -math.sin(yaw), math.cos(yaw)
end

-- oriented 2D boxes {cx, cy, fx, fy (unit forward), hl (half length), hw (half width), z0, z1}
local function sepAxis(a, b, ax, ay)
  local function proj(o)
    local c = o.cx * ax + o.cy * ay
    local r = o.hl * math.abs(o.fx * ax + o.fy * ay) + o.hw * math.abs(-o.fy * ax + o.fx * ay)
    return c - r, c + r
  end
  local a0, a1 = proj(a); local b0, b1 = proj(b)
  return a1 <= b0 or b1 <= a0
end
function R.overlap(a, b)
  if a.z1 and b.z1 and (a.z1 <= b.z0 or b.z1 <= a.z0) then return false end
  for _, o in ipairs({ a, b }) do
    if sepAxis(a, b, o.fx, o.fy) or sepAxis(a, b, -o.fy, o.fx) then return false end
  end
  return true
end
-- penetration depth along the best separating axis (metres): how far into him
function R.depth(a, b)
  local best = math.huge
  for _, o in ipairs({ a, b }) do
    for _, ax in ipairs({ { o.fx, o.fy }, { -o.fy, o.fx } }) do
      local function proj(q)
        local c = q.cx * ax[1] + q.cy * ax[2]
        local r = q.hl * math.abs(q.fx * ax[1] + q.fy * ax[2]) + q.hw * math.abs(-q.fy * ax[1] + q.fx * ax[2])
        return c - r, c + r
      end
      local a0, a1 = proj(a); local b0, b1 = proj(b)
      best = math.min(best, math.min(a1 - b0, b1 - a0))
    end
  end
  return best
end

function R.vehBox(v)
  local h = v.half or { 0.95, 2.3, 0.75 }
  local d = v.dir
  local n = math.sqrt(d.x * d.x + d.y * d.y)
  return { cx = v.pos.x, cy = v.pos.y, fx = d.x / n, fy = d.y / n, hl = h[2], hw = h[1], z0 = v.pos.z - h[3], z1 = v.pos.z + h[3] }
end

-- a drawn TSStatic's world box from what the engine holds
function R.objBox(o)
  if not (o.pos and o.q) then return nil end
  local fx, fy = yawFwd(o.q)
  local bb = o:getObjBox()
  local sx, sy, sz = 1, 1, 1
  if o.scale then sx, sy, sz = o.scale.x or 1, o.scale.y or 1, o.scale.z or 1 end
  local mn, mx = bb.minExtents, bb.maxExtents
  local lcx, lcy = (mn.x + mx.x) / 2 * sx, (mn.y + mx.y) / 2 * sy
  local hw, hl = (mx.x - mn.x) / 2 * sx, (mx.y - mn.y) / 2 * sy
  if hl <= 0 then return nil end
  -- local +X -> (fy, -fx), +Y -> (fx, fy)
  local cx = o.pos.x + lcx * fy + lcy * fx
  local cy = o.pos.y - lcx * fx + lcy * fy
  return { cx = cx, cy = cy, fx = fx, fy = fy, hl = hl, hw = hw, z0 = o.pos.z + mn.z * sz, z1 = o.pos.z + mx.z * sz }
end

local COVER_MAX_S = 1.2

local function lerpBox(a, b, u)
  local fx, fy = a.fx + (b.fx - a.fx) * u, a.fy + (b.fy - a.fy) * u
  local n = math.sqrt(fx * fx + fy * fy); if n < 1e-6 then fx, fy, n = a.fx, a.fy, 1 end
  return { cx = a.cx + (b.cx - a.cx) * u, cy = a.cy + (b.cy - a.cy) * u, fx = fx / n, fy = fy / n, hl = a.hl, hw = a.hw,
    z0 = a.z0 + (b.z0 - a.z0) * u, z1 = a.z1 + (b.z1 - a.z1) * u }
end

-- ------------------------------------------------------------------ scenario driver
-- P = { name, seconds, fps, hitch = {p, min_s, max_s}, slots, resetDelay, tod, seed, player = function(st, t, dt, G) }
function R.run(P)
  local E = require('engine_stub')
  local shapes = require('hwTraffic/shapes')
  -- the engine keeps every object's rotation and scale (the stub kept only the position)
  local Obj = getmetatable(createObject('SimGroup'))
  Obj.setPosRot = function(self, x, y, z, qx, qy, qz, qw)
    self.pos = vec3(x, y, z); self.q = { x = qx, y = qy, z = qz, w = qw }
    E.calls.setPosRot = (E.calls.setPosRot or 0) + 1
  end
  Obj.setScale = function(self, s) self.scale = { x = s.x, y = s.y, z = s.z } end
  -- a puppet mesh (shapes.lua variant) is centred on its origin, facing +-Y, the variant's size
  local byFile = {}
  for _, vr in ipairs(shapes.VARIANTS or {}) do
    for _, f in ipairs({ vr.name .. '.dae', vr.name .. '_lod.dae' }) do byFile[f] = vr end
  end
  local baseBox = Obj.getObjBox
  Obj.getObjBox = function(self)
    local sh = self.fields.shapeName or ''
    local vr = byFile[sh:match('([^/]+)$') or '']
    if vr then
      return { minExtents = vec3(-vr.width / 2, -vr.len / 2, 0), maxExtents = vec3(vr.width / 2, vr.len / 2, vr.height) }
    end
    return baseBox(self)
  end
  local t = 0
  os.clockhp = function() return t end
  E.tod = P.tod or 0.2
  local config = require('hwTraffic/config')
  local diag = require('hwTraffic/diag')
  if not P.noLod0 then require('simple_traffic_fixture')(E, config) end
  config.t.autoLoad = false
  config.t.worldTraffic = false
  config.seed = P.seed or 7
  local main = require('hwTraffic/main')
  local real = require('hwTraffic/real')
  local micro = require('hwTraffic/micro')
  local geo = require('hwTraffic/geo')
  local world = require('hwTraffic/world')
  local drawn = {}
  local drawBox = world.drawBox
  world.drawBox = function(x, y, z, dx, dy, len, width, h, c)
    local n = math.sqrt(dx * dx + dy * dy)
    if n > 1e-6 then
      drawn[#drawn + 1] = { cx = x, cy = y, fx = dx / n, fy = dy / n, hl = len / 2, hw = width / 2, z0 = z, z1 = z + (h or 1.5) }
    end
    return drawBox(x, y, z, dx, dy, len, width, h, c)
  end
  if P.cam then P.cam(E) end
  main.onExtensionLoaded()
  if P.twin then
    local tiers = require('hwTraffic/tiers')
    config.v.giveWay_s = -1
    tiers.touchingHim = function() return false end
    require('hwTraffic/contactguard').hits = function() return false end
    P.slots = 0
  end
  if P.slots then config.v.realSlots = P.slots end
  for k, v in pairs(P.v or {}) do config.v[k] = v end
  for k, v in pairs(P.tcfg or {}) do config.t[k] = v end
  if P.patch then P.patch() end
  -- the player: a 4.6 x 1.9 m car (stub default half extents), on the NB carriageway (x = 0, +y)
  E.player = E.newVehicle(vec3(1.8, P.startY or 0, 0.5), vec3(0, 1, 0), P.startV or 27)
  E.player.half = P.playerHalf or { 0.95, 2.3, 0.75 }
  E.spawnTraffic(P.traffic or 12)
  local resetDelay = P.resetDelay or 2
  local rng0 = (P.seed or 7) * 7919 % 2147483647
  local function rand2() rng0 = (rng0 * 1103515245 + 12345) % 2147483648; return rng0 / 2147483648 end
  -- slow binds: a vehicle's reset lands resetDelay frames later (the stub: 2); {min, max} = random; resetDrop = the
  -- share of resets that never land (the game dropped it)
  local Veh = getmetatable(E.player)
  local qlc = Veh.queueLuaCommand
  Veh.queueLuaCommand = function(self, s)
    qlc(self, s)
    if s:find('requestReset') then
      local d = resetDelay
      if type(d) == 'table' then d = d[1] + math.floor(rand2() * (d[2] - d[1] + 1)) end
      self.resetAt = E.frame + d
      if P.resetDrop and self ~= E.player and rand2() < P.resetDrop then self.resetAt = nil end
    end
  end
  -- a bind does not land exactly: +-poseNoise m and a few degrees
  if P.poseNoise then
    local scp = Veh.setClusterPosRelRot
    Veh.setClusterPosRelRot = function(self, node, x, y, z, qx, qy, qz, qw)
      local k = P.poseNoise
      scp(self, node, x + (rand2() - 0.5) * 2 * k, y + (rand2() - 0.5) * 2 * k, z, qx, qy, qz + (rand2() - 0.5) * 0.06, qw)
    end
  end
  local rng = P.seed or 7
  local function rand() rng = (rng * 1103515245 + 12345) % 2147483648; return rng / 2147483648 end
  local st = { s = nil, lat = nil, v = P.startV or 27, head = 1, mode = 'free' }
  local res = { name = P.name, frames = 0, failFrames = 0, failCars = 0, worst = 0, coveredFrames = 0, events = {},
    capOver = 0, maxActive = 0, spawnInto = 0, vanishNear = 0, gaveWay = 0, doubled = 0, physTouch = 0, failNearPhys = 0,
    lod0Near = 0, lod1Near = 0, impostorNear = 0, impostorFail = 0 }
  local failObj, coverT, spawnSeen = {}, {}, {}
  local hist = {}
  res.hist = ''
  local snap, prevPB = nil, nil
  local lastPhysTouch = -math.huge
  local G = { E = E, main = main, micro = micro, geo = geo, rand = rand, config = config }
  -- warm up: drive in lane 1 at 27 m/s until the corridor is built and filled
  local built = false
  local fps = P.fps or 60
  local warm = P.warm or 20
  local total = warm + (P.seconds or 40)
  local f = 0
  local wasVisibleNear = {}
  while t < total do
    f = f + 1
    E.frame = f
    local dt = 1 / fps
    if P.hitch and rand() < P.hitch.p then dt = P.hitch.min + rand() * (P.hitch.max - P.hitch.min) end
    if P.dtJitter then dt = dt * (1 + (rand() - 0.5) * P.dtJitter) end
    E.dt = dt
    t = t + dt
    -- physics: soft bodies drive their AI speed along their heading; the player follows the script
    for _, v in pairs(E.vehicles) do
      if v.active and v ~= E.player then
        if v.ai == 'path' and v.aiSpeed then
          local sp = v.vel:length()
          local want = math.min(v.aiSpeed, 40)
          local ns = sp + math.max(-6 * dt, math.min(2 * dt, want - sp))
          v.vel = v.dir * ns
        end
        v.pos = v.pos + v.vel * dt
      end
      if v.resetAt and f >= v.resetAt then v.resetAt = nil; main.onVehicleResetted(v.id) end
    end
    local S = main.S
    local cw = S.cor and S.cor.cways.A
    if cw and not st.s then st.s = geo.project(cw.line, E.player.pos.x, E.player.pos.y); st.lat = micro.laneLat(cw, 1, st.s) end
    if cw and st.s then
      G.cw = cw
      if t < warm then
        st.s = st.s + st.v * dt
        st.lat = micro.laneLat(cw, 1, st.s); st.head = 1
      else
        P.player(st, t - warm, dt, G)
      end
      local x, y, _, dx, dy
      if st.world then x, y = st.world.x, st.world.y; dx, dy = 0, 1
      else x, y, _, dx, dy = geo.sample(cw.line, st.s, st.lat) end
      local prev = E.player.pos
      local mx, my = x - prev.x, y - prev.y
      local ml = math.sqrt(mx * mx + my * my)
      local hx, hy
      -- heading: along the motion (a swerve turns the car), backwards when reversing, the road's when stopped
      if st.teleported or ml < 0.02 or ml > 30 * dt + 5 then hx, hy = dx * st.head, dy * st.head
      elseif st.reverse then hx, hy = -mx / ml, -my / ml
      else hx, hy = mx / ml, my / ml end
      st.teleported = nil
      E.player.pos = vec3(x, y, 0.5)
      E.player.dir = vec3(hx, hy, 0)
      E.player.vel = (ml > 30 * dt + 5) and vec3(dx * st.head * st.v, dy * st.head * st.v, 0) or (E.player.pos - prev) / dt
      if st.resetNow then st.resetNow = nil; main.onVehicleResetted(E.player.id) end
    else
      E.player.pos = E.player.pos + E.player.vel * dt
    end
    if f == 30 and not built then
      if P.graph then P.graph(map.getMap().nodes) end
      built = main.buildHere(8000, 3000); assert(built, 'corridor built')
    end
    -- ---------------------------------------------------------------- oracle
    -- what the engine drew last frame (posed by the mod from his pose then) against him swept from there to here
    local pb = R.vehBox(E.player)
    local phys = {}
    for _, v in pairs(E.vehicles) do
      if v ~= E.player and v.active then phys[#phys + 1] = R.vehBox(v) end
    end
    -- a teleport: the frame drawn before it was posed for where he was; the mod gets one frame to see the jump (in
    -- game nothing can react before that), so that stale frame is not judged (contact_probe tags it as afterJump)
    local teleport = prevPB and ((pb.cx - prevPB.cx) ^ 2 + (pb.cy - prevPB.cy) ^ 2) > (60 * dt + 5) ^ 2
    if teleport then res.jumps = (res.jumps or 0) + 1 end
    if snap and t >= warm and not teleport then
      res.frames = res.frames + 1
      local from = (prevPB and not teleport) and prevPB or pb
      local dist = math.sqrt((pb.cx - from.cx) ^ 2 + (pb.cy - from.cy) ^ 2)
      local K = math.max(1, math.min(40, math.ceil(dist / 0.4)))
      -- soft-body contact (he touches a physics car): a model failing within 1 s of it is tagged
      for _, q in ipairs(phys) do if R.overlap(pb, q) then lastPhysTouch = t end end
      if lastPhysTouch == t then res.physTouch = res.physTouch + 1 end
      local failing = false
      for _, it in ipairs(snap) do
        local b = it.box
        local reach = (b.hl + pb.hl + 1 + dist) ^ 2
        if (b.cx - pb.cx) ^ 2 + (b.cy - pb.cy) ^ 2 < reach then
          local hit
          for k = 0, K do
            if R.overlap(K > 0 and lerpBox(from, pb, k / K) or pb, b) then hit = k; break end
          end
          if hit then
            local covered = false
            for _, q in ipairs(phys) do
              if R.overlap(q, b) and math.abs(q.cx - b.cx) + math.abs(q.cy - b.cy) < 1.0 then covered = true; break end
            end
            local key = it.o or it
            if covered and it.o then
              coverT[key] = (coverT[key] or 0) + dt
              if coverT[key] > COVER_MAX_S then res.doubled = res.doubled + 1; covered = false end
            end
            if covered then res.coveredFrames = res.coveredFrames + 1
            else
              failing = true
              local dep = R.depth(lerpBox(from, pb, hit / math.max(K, 1)), b)
              res.worst = math.max(res.worst, dep)
              if t - lastPhysTouch < 1 then res.failNearPhys = res.failNearPhys + 1 end
              if not it.o then res.impostorFail = res.impostorFail + 1 end
              if not failObj[key] then
                failObj[key] = true; res.failCars = res.failCars + 1
                if #res.events < 8 then
                  local w = it.why(t - warm, dep, b, pb)
                  res.events[#res.events + 1] = w
                  local cid = tonumber(w:match('car=(%d+)'))
                  if cid and hist[cid] and #res.hist < 20000 then
                    res.hist = res.hist .. 'car ' .. cid .. ':\n' .. table.concat(hist[cid], '\n') .. '\n'
                  end
                end
              end
            end
          end
        end
      end
      if failing then res.failFrames = res.failFrames + 1 end
    end
    prevPB = pb
    main.onUpdate(dt, dt, dt)
    -- per-car history near him (for triage of a failure only; never part of the verdict)
    if t >= warm - 1 and main.S.W and main.S.T and main.S.T.ctx then
      local S3, tiers = main.S, require('hwTraffic/tiers')
      local ctx = S3.T.ctx
      for cwId, ms in pairs(S3.W.mic) do
        for _, c in ipairs(ms.cars) do
          if c ~= S3.player and ctx.posOf then
            local x, y = ctx.posOf(c, cwId)
            if x and (x - E.player.pos.x) ^ 2 + (y - E.player.pos.y) ^ 2 < 625 then
              hist[c.id] = hist[c.id] or {}
              local h = hist[c.id]
              local okW, wr = pcall(tiers.worldReach, c, ctx, cwId, true)
              local dr = ''
              local nm = package.loaded['hwTraffic/nearmodels']
              for _, L in ipairs(nm and nm.levels or {}) do
                local it = L.byCar[c]
                if it and it.x then dr = dr .. string.format(' L%d=(%.2f,%.2f)%s', L.level, it.x - E.player.pos.x, it.y - E.player.pos.y, it.hidden and 'H' or '') end
              end
              local pu = package.loaded['hwTraffic/puppets']
              local it = pu and pu.byCar[c]
              if it and it.x then dr = dr .. string.format(' P=(%.2f,%.2f)%s', it.x - E.player.pos.x, it.y - E.player.pos.y, it.hidden and 'H' or '') end
              h[#h + 1] = string.format('  t=%.3f tier=%s lane=%s rel=(%.2f,%.2f) v=%.1f reach=%s gap=%s bub=%s prom=%s forced=%s gave=%s vid=%s nReal=%d touch=%s wr=%s yield=%s fail=%s pLat=%s drawn%s s=%.1f lat=%s',
                t - warm, tostring(c.tier), tostring(c.lane), x - E.player.pos.x, y - E.player.pos.y, c.v or 0,
                c.reachT and string.format('%.2f', c.reachT) or '-', c.gap and string.format('%.2f', c.gap) or '-',
                tostring(c.bubble), tostring(c.promoting), tostring(c.promoteForced), tostring(c.gaveWay), tostring(c.vid),
                S3.T.nReal or -1, tostring(tiers.touchingHim(c, ctx)), okW and string.format('%.2f', wr) or '?',
                tostring(c.yieldTo ~= nil), tostring(c.lastBindFail), S3.player.lat and string.format('%.2f', S3.player.lat) or '-', dr, c.s, c.lat and string.format('%.2f', c.lat) or '-')
              if #h > 45 then table.remove(h, 1) end
            end
          end
        end
      end
    end
    if P.trace and t - warm >= P.trace[2] and t - warm <= P.trace[3] then P.trace[4](t - warm, main.S, pb, E) end
    -- ---------------------------------------------------------------- what is drawn now (tested next frame)
    for i = #drawn, 1, -1 do drawn[i] = nil end
    if t >= warm then
      local S2 = main.S
      snap = {}
      local visNow = {}
      local nDriving, nStandby = 0, 0
      for _, e in ipairs(real.pool) do if e.state == 'standby' or e.state == 'parked' or e.state == 'arming' then nStandby = nStandby + 1 end end
      local nActive = 0
      for _, v in pairs(E.vehicles) do
        if v ~= E.player and v.active then
          nActive = nActive + 1
          -- a soft body that jumped onto him (a bind landing on him): counted once per vehicle and second
          if v.lastPos and R.overlap(pb, R.vehBox(v)) and (v.pos - v.lastPos):length() > v.vel:length() * dt + 1
            and not spawnSeen[v.id .. ':' .. math.floor(t)] then
            spawnSeen[v.id .. ':' .. math.floor(t)] = true; res.spawnInto = res.spawnInto + 1
          end
        end
        v.lastPos = vec3(v.pos)
      end
      for _, e in ipairs(real.pool) do if e.state == 'bound' or e.state == 'binding' then nDriving = nDriving + 1 end end
      res.maxActive = math.max(res.maxActive, nDriving)
      -- the cap: pool cars driving, and every active vehicle that is not held in standby
      if nDriving > config.v.realSlots or nActive - nStandby > config.v.realSlots then res.capOver = res.capOver + 1 end
      local function triage(o)
        return function(tt, dep, b, p)
          local car, ghost = nil, false
          local tabs = { package.loaded['hwTraffic/puppets'] }
          local nm = package.loaded['hwTraffic/nearmodels']
          for _, L in ipairs(nm and nm.levels or {}) do tabs[#tabs + 1] = L end
          for _, m in ipairs(tabs) do
            for c, x in pairs(m.byCar or {}) do if x.id == o.id then car = c end end
            for x, c in pairs(m.ghosts or {}) do if x.id == o.id then car = c; ghost = true end end
          end
          return string.format('t=%.2f%s depth=%.2f shape=%s rel=(%.1f,%.1f) pv=%.1f car=%s tier=%s promoting=%s vid=%s gave=%s reach=%s fail=%s nReal=%s',
            tt, ghost and ' GHOST' or '', dep, (o.fields.shapeName or ''):match('([^/]+)$') or '?', b.cx - p.cx, b.cy - p.cy,
            E.player.vel:length(), car and car.id or '?', car and car.tier or '?', tostring(car and car.promoting),
            tostring(car and car.vid), tostring(car and car.gaveWay), car and car.reachT and string.format('%.2f', car.reachT) or '-',
            tostring(car and car.lastBindFail), tostring(S2.T and S2.T.nReal))
        end
      end
      for _, o in pairs(E.objects) do
        if o.cls == 'TSStatic' and not o.hidden and o.pos then
          local b = R.objBox(o)
          if b then
            snap[#snap + 1] = { o = o, box = b, why = triage(o) }
            local d2 = (b.cx - pb.cx) ^ 2 + (b.cy - pb.cy) ^ 2
            if d2 < 15 * 15 then
              visNow[o] = b
              if not (o.fields.shapeName or ''):find('/art/shapes/hwTraffic/', 1, true) then
                res.lod0Near = res.lod0Near + 1
              else res.lod1Near = res.lod1Near + 1 end
            end
            res.minDist = math.min(res.minDist or 1e9, math.sqrt(d2))
            res.nVis = (res.nVis or 0) + 1
          end
          if not o.hidden then else coverT[o] = nil end
        elseif o.hidden then coverT[o] = nil end
      end
      for _, b in ipairs(drawn) do
        if (b.cx - pb.cx) ^ 2 + (b.cy - pb.cy) ^ 2 < 15 * 15 then res.impostorNear = res.impostorNear + 1 end
        snap[#snap + 1] = { box = b, why = function(tt, dep, bb, p)
          return string.format('t=%.2f IMPOSTOR (debug box) depth=%.2f rel=(%.1f,%.1f)', tt, dep, bb.cx - p.cx, bb.cy - p.cy) end }
      end
      -- a model within 15 m that is gone (hidden, or the object moved off to another car) with nothing drawn or driving
      -- where it was
      for o, b in pairs(wasVisibleNear) do
        local nb = visNow[o]
        if not nb or math.abs(nb.cx - b.cx) + math.abs(nb.cy - b.cy) > 4 then
          local covered = false
          for _, q in ipairs(phys) do if math.abs(q.cx - b.cx) + math.abs(q.cy - b.cy) < 3 then covered = true; break end end
          for o2, q in pairs(visNow) do if math.abs(q.cx - b.cx) + math.abs(q.cy - b.cy) < 3 then covered = true; break end end
          for _, v in pairs(E.vehicles) do
            if v ~= E.player and v.active and math.abs(v.pos.x - b.cx) + math.abs(v.pos.y - b.cy) < 3 then covered = true end
          end
          if not covered then res.vanishNear = res.vanishNear + 1 end
        end
      end
      wasVisibleNear = visNow
    end
  end
  local S = main.S
  res.stats = S.T and S.T.stats and string.format('promo %d dem %d miss %d forced %s gave %s', S.T.stats.promotions or 0,
    S.T.stats.demotions or 0, S.T.stats.misses or 0, tostring(S.T.stats.forced), tostring(S.T.stats.gaveWay)) or ''
  res.diag = string.format('near<15m: LOD0 %d LOD1 %d impostor %d | doubled %d physTouch %d failNearPhys %d impFail %d | objects %d, visible-model frames %d, nearest model %.1f m, gaveWay %s, realSlots %s',
    res.lod0Near, res.lod1Near, res.impostorNear, res.doubled, res.physTouch, res.failNearPhys, res.impostorFail,
    (function() local n = 0; for _ in pairs(E.objects) do n = n + 1 end; return n end)(), res.nVis or 0, res.minDist or -1,
    tostring(S.T and S.T.stats and S.T.stats.gaveWay), tostring(config.v.realSlots))
  res.real = string.format('binds %d slow %d blocked %d failed %s', real.stats.binds or 0, real.stats.slowBinds or 0,
    real.stats.blocked or 0, tostring(real.stats.failed))
  for name, tm in pairs(diag.timers) do
    if (tm.errors or 0) > 0 then res.luaErrors = (res.luaErrors or '') .. name .. ':' .. tm.errors .. ' ' end
  end
  return res
end

return R
