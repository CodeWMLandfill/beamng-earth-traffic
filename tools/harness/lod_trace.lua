-- LOD-cycle trace (Aidan, 2026-12-03: "run cars through all their different LOD states including soft body to find
-- out the weaknesses in the LOD shifting system"). One chunk for the harness `lua {code}` command.
--   install (default)  wraps fade.update (called once a frame by main) with a per-frame sampler. Changes nothing
--                      the mod does; only reads. Run again to clear the log.
--   __hwtLodSummary()  (a second chunk: "return __hwtLodSummary()") counts and the worst events.
-- Per frame, for every model car within R m of the player, which looks draw it:
--   R  soft body (car.vid)   L0  LOD 0 static   L1f  LOD 1 made from LOD 0   L1  LOD 1 lookalike   L2  nothing above
--   (the far box / lights, drawn by the debug drawer: no per-car record)
-- plus ghosts (statics of the car still fading out). Each look's position and heading are taken as an offset from the
-- model car's own pose (micro.pose), so a car that moves is not a jump; a change of that offset across a LOD change is.
-- Events:
--   change   the look changed: from, to, dist, speed, jump_m (offset change), yaw_deg, z_m, frame ms
--   gap      a car inside LOD 1 range drawn by nothing for a frame or more after being drawn (a blink)
--   double   two solid looks (no fade) at once for longer than DOUBLE_S
--   flap     the look changed back within FLAP_S (A -> B -> A)
local R = 450
local DOUBLE_S = 0.8          -- a ghost stays solid under the look fading in for fade_s (0.5 s) by design
local FLAP_S = 1.0
local P = function(n) return package.loaded['hwTraffic/' .. n] end
local fade, micro, near, pup = P('fade'), P('micro'), P('nearmodels'), P('puppets')
local main = rawget(_G, 'hwTraffic_main')
if not (fade and micro and main) then return { err = 'mod not loaded' } end
local T = { events = {}, n = { change = 0, gap = 0, double = 0, flap = 0, frames = 0, samples = 0 },
  pairs = {}, last = {}, worst = {}, t0 = os.clock(), maxFrameAtChange = 0 }
rawset(_G, '__hwtLod', T)

local function vehPose(vid)
  local v = be:getObjectByID(vid)
  if not v then return nil end
  local ok, bb = pcall(function() return v:getSpawnWorldOOBB() end)
  local c = ok and bb and bb:getCenter() or v:getPosition()
  local d = v:getDirectionVector()
  return c.x, c.y, c.z, d.x, d.y
end

local function look(car, levels)
  if car.vid then
    local x, y, z, dx, dy = vehPose(car.vid)
    if x then return 'R', x, y, z, dx, dy, 1 end
  end
  local L0 = levels and levels[1] and levels[1].byCar[car]
  if L0 and not L0.hidden and L0.x then return 'L0', L0.x, L0.y, L0.z, L0.dx, L0.dy, L0.a or 1 end
  local L1f = levels and levels[2] and levels[2].byCar[car]
  if L1f and not L1f.hidden and L1f.x then return 'L1f', L1f.x, L1f.y, L1f.z, L1f.dx, L1f.dy, L1f.a or 1 end
  local L1 = pup and pup.byCar[car]
  if L1 and not L1.hidden and L1.x then return 'L1', L1.x, L1.y, L1.z, L1.dx, L1.dy, L1.a or 1 end
  return 'L2'
end

local function ghostsOf(levels)
  local g = {}
  for _, L in ipairs(levels or {}) do for it, car in pairs(L.ghosts or {}) do if not it.hidden then g[car] = (g[car] or 0) + 1 end end end
  for it, car in pairs(pup and pup.ghosts or {}) do if not it.hidden then g[car] = (g[car] or 0) + 1 end end
  return g
end

local finish, measure
local function keepWorst(ev)
  local w = T.worst[ev.kind] or {}
  T.worst[ev.kind] = w
  w[#w + 1] = ev
  table.sort(w, function(a, b) return (a.sev or 0) > (b.sev or 0) end)
  if #w > 12 then w[#w] = nil end
end

-- per pair: count, how many moved more than 0.5 m / 2 m (offset against the model car), the largest
T.jumps = {}
finish = function(ev)
  keepWorst(ev)
  local j = T.jumps[ev.pair] or { n = 0, over05 = 0, over2 = 0, yaw10 = 0, max = 0 }
  T.jumps[ev.pair] = j
  j.n = j.n + 1
  if ev.jump_m then
    if ev.jump_m > 0.5 then j.over05 = j.over05 + 1 end
    if ev.jump_m > 2 then j.over2 = j.over2 + 1 end
    if (ev.yaw_deg or 0) > 10 then j.yaw10 = j.yaw10 + 1 end
    if ev.jump_m > j.max then j.max = ev.jump_m end
  end
end
measure = function(ev, p, st)
  local j = math.sqrt((st.ox - p.ox) ^ 2 + (st.oy - p.oy) ^ 2)
  ev.jump_m = math.floor(j * 100) / 100
  ev.z_m = math.floor((st.oz - p.oz) * 100) / 100
  -- signed along the model car's heading (+ ahead of it, - behind)
  if st.myaw then
    ev.along_m = math.floor(((st.ox - p.ox) * math.sin(st.myaw) + (st.oy - p.oy) * math.cos(st.myaw)) * 100) / 100
  end
  local dy_ = math.abs((st.yaw - p.yaw + math.pi) % (2 * math.pi) - math.pi)
  ev.yaw_deg = math.floor(math.deg(dy_) * 10) / 10
  ev.sev = j + math.abs(ev.z_m) + dy_ * 5
  finish(ev)
end

local lastClock = os.clock()
local function sample()
  local S = main.S
  if not (S and S.W) then return end
  local now = os.clock()
  local frameMs = (now - lastClock) * 1000
  lastClock = now
  T.n.frames = T.n.frames + 1
  local pv = be:getPlayerVehicle(0)
  if not pv then return end
  local pp = pv:getPosition()
  local levels = near and near.levels
  local ghosts = ghostsOf(levels)
  local seen = {}
  for _, id in ipairs(S.W.cor.order) do
    local ms = S.W.mic[id]
    for _, c in ipairs(ms.cars) do
      if not c.pinned or c.tier == 'real' then
        local mx, my, mz, mdx, mdy = micro.pose(ms, c, S.W.alpha)
        if mx then
          local d = math.sqrt((mx - pp.x) ^ 2 + (my - pp.y) ^ 2)
          if d < R then
            seen[c] = true
            T.n.samples = T.n.samples + 1
            local k, x, y, z, dx, dy, a = look(c, levels)
            local st = { k = k, t = now, d = d, v = c.v, g = ghosts[c] or 0, a = a, tier = c.tier }
            if x then
              st.ox, st.oy, st.oz = x - mx, y - my, (mz and z and (z - mz)) or 0
              st.yaw = math.atan2(dx or 0, dy or 0)
              st.myaw = mdx and math.atan2(mdx, mdy) or nil
            end
            local p = T.last[c]
            if p and p.pend and k == p.k then
              if st.ox and math.sqrt(st.ox ^ 2 + st.oy ^ 2) <= 50 then measure(p.pend.ev, p.pend, st)
              elseif now - p.pend.t < 1.0 then st.pend = p.pend
              else p.pend.ev.arrive = 'not within 1 s'; finish(p.pend.ev) end
            end
            if p then
              if p.k ~= k then
                T.n.change = T.n.change + 1
                local key = p.k .. '>' .. k
                T.pairs[key] = (T.pairs[key] or 0) + 1
                local ev = { kind = 'change', pair = key, t = now - T.t0, id = c.id, d = math.floor(d), v = math.floor((c.v or 0) * 3.6),
                  frameMs = math.floor(frameMs * 10) / 10, ghosts = st.g, alpha = a and math.floor(a * 100) / 100 }
                if p.ox and st.ox then
                  -- a soft body read in the frame it is teleported from the parked pool still reports the pool
                  -- spot (km away): measured once it has arrived (within TELE_S), like checkers._physical
                  if k == 'R' and math.sqrt(st.ox ^ 2 + st.oy ^ 2) > 50 then
                    st.pend = { ox = p.ox, oy = p.oy, oz = p.oz, yaw = p.yaw, ev = ev, t = now }
                  else
                    measure(ev, p, st)
                  end
                elseif not st.pend then
                  finish(ev)
                end
                if frameMs > T.maxFrameAtChange then T.maxFrameAtChange = frameMs end
                -- flap: back to what it was within FLAP_S
                if p.prevK == k and p.changedT and now - p.changedT < FLAP_S then
                  T.n.flap = T.n.flap + 1
                  keepWorst({ kind = 'flap', pair = p.prevK .. '>' .. p.k .. '>' .. k, t = now - T.t0, id = c.id, d = math.floor(d),
                    held_s = math.floor((now - p.changedT) * 100) / 100, sev = FLAP_S - (now - p.changedT) })
                end
                st.prevK, st.changedT = p.k, now
              else
                st.prevK, st.changedT = p.prevK, p.changedT
              end
              -- gap: drawn by a static or soft body last frame, now by nothing, while close enough for LOD 1
              if k == 'L2' and p.k ~= 'L2' and d < 250 and st.g == 0 then
                T.n.gap = T.n.gap + 1
                keepWorst({ kind = 'gap', from = p.k, t = now - T.t0, id = c.id, d = math.floor(d), tier = c.tier, sev = 250 - d })
              end
              -- double: a solid look plus a solid ghost for too long
              if st.g > 0 and (a or 1) >= 0.99 then
                st.dblT = p.dblT or now
                if now - st.dblT > DOUBLE_S and not p.dblLogged then
                  T.n.double = T.n.double + 1
                  st.dblLogged = true
                  keepWorst({ kind = 'double', look = k, t = now - T.t0, id = c.id, d = math.floor(d), ghosts = st.g, sev = 1 })
                end
                st.dblLogged = st.dblLogged or p.dblLogged
              end
            end
            T.last[c] = st
          end
        end
      end
    end
  end
  for c in pairs(T.last) do if not seen[c] then T.last[c] = nil end end
end

if not rawget(_G, '__hwtLodOrig') then rawset(_G, '__hwtLodOrig', fade.update) end
local orig = rawget(_G, '__hwtLodOrig')
fade.update = function(dt, ...)
  local r = orig(dt, ...)
  local ok, err = pcall(sample)
  if not ok then T.err = tostring(err) end
  return r
end

rawset(_G, '__hwtLodSummary', function()
  local T_ = rawget(_G, '__hwtLod')
  return { n = T_.n, pairs = T_.pairs, jumps = T_.jumps, worst = T_.worst, err = T_.err, maxFrameAtChange = math.floor(T_.maxFrameAtChange),
    secs = math.floor(os.clock() - T_.t0) }
end)
return { installed = true }
