-- Jitter probe (owner 2026-12-04: "LOD models jitter frame to frame"). One chunk for the harness `lua {code}`
-- command, MODE set by the suite:
--   install  wraps fade.update (the last thing the mod does each frame after posing every model) with a sampler: for
--            every LOD 0 / LOD 1 object within RANGE_M of the player, where the mod put it this frame (item x, y, z:
--            what setPosRot was given, or the old spot when the pixel skip held it), relative to the player car.
--            A car moving smoothly moves by about the same amount each frame (scaled by the frame time): the error is
--            e = d_k - d_(k-1) x dt_k / dt_(k-1) (d = this frame's move). World e is the object's own unsteadiness;
--            relative e is what the eye sees beside the player. Split along / across / up the car's heading.
--   reset    clears the counts (start of a phase)
--   summary  percentiles (m) and the share of samples over 2 cm / 5 cm
local MODE = '%s'
local RANGE_M = 80
local P = function(n) return package.loaded['hwTraffic/' .. n] end
local fade, puppets, nearmodels = P('fade'), P('puppets'), P('nearmodels')
local main = rawget(_G, 'hwTraffic_main')
if not (fade and puppets and nearmodels and main and main.S) then return { err = 'mod not loaded' } end
local function fresh()
  return { frames = 0, n = 0, wAlong = {}, wAcross = {}, wUp = {}, rAlong = {}, rAcross = {}, rUp = {}, px = {}, hist = {},
    dts = {} }
end
local function pct(t, q)
  if #t == 0 then return nil end
  table.sort(t)
  return math.floor(t[math.max(1, math.min(#t, math.floor(#t * q + 0.5)))] * 10000 + 0.5) / 10000
end
local function over(t, x)
  if #t == 0 then return nil end
  local k = 0
  for _, v in ipairs(t) do if v > x then k = k + 1 end end
  return math.floor(k / #t * 1000 + 0.5) / 10
end
if MODE == 'trace' then
  -- per-frame trace of the nearest LOD car (pose inputs and what was set) for 400 frames
  local model, micro = P('model'), P('micro')
  local Tr = { rows = {}, n = 0 }
  rawset(_G, '__hwtJTrace', Tr)
  if not rawget(_G, '__hwtJTraceModel') then rawset(_G, '__hwtJTraceModel', model.update) end
  local mOrig = rawget(_G, '__hwtJTraceModel')
  model.update = function(W, dt, ...)
    Tr.mdt = dt
    return mOrig(W, dt, ...)
  end
  if not rawget(_G, '__hwtJTraceFade') then rawset(_G, '__hwtJTraceFade', fade.update) end
  local fOrig = rawget(_G, '__hwtJTraceFade')
  fade.update = function(dt, ...)
    local r = fOrig(dt, ...)
    pcall(function()
      if Tr.n >= 400 then return end
      local S = main.S
      local pv = be:getPlayerVehicle(0)
      local pp = pv:getPosition()
      local best, bd, bit
      if not Tr.car then
        for car, it in pairs(nearmodels.levels[1].byCar) do
          if it.x then
            local d = (it.x - pp.x) ^ 2 + (it.y - pp.y) ^ 2
            if d < 3600 and (car.v or 0) > 15 and (not bd or d < bd) then best, bd, bit = car, d, it end
          end
        end
        Tr.car = best
      end
      local car = Tr.car
      if not car then return end
      local it = nearmodels.levels[1].byCar[car]
      if not it then Tr.car = nil; return end
      Tr.n = Tr.n + 1
      Tr.rows[Tr.n] = { dt, Tr.mdt or -1, S.W.alpha, S.W.steps.micro, car.s, car.sPrev, car.v, it.x, it.y, it.z, pp.x, pp.y,
        os.clock() }
      Tr.mdt = nil
    end)
    return r
  end
  return { tracing = true }
elseif MODE == 'tracedump' then
  local Tr = rawget(_G, '__hwtJTrace')
  if not Tr then return { err = 'no trace' } end
  local out = {}
  for i, r in ipairs(Tr.rows) do
    local t = {}
    for k, v in ipairs(r) do t[k] = string.format('%%.5f', v) end
    out[i] = table.concat(t, ',')
  end
  return { n = Tr.n, rows = out }
elseif MODE == 'install' or MODE == 'reset' then
  local J = fresh()
  rawset(_G, '__hwtJitter', J)
  if MODE == 'reset' then return { reset = true } end
  local function sample(dt)
    local pv = be:getPlayerVehicle(0)
    if not pv or not dt or dt <= 0 then return end
    local J1 = rawget(_G, '__hwtJitter')
    J1.frames = J1.frames + 1
    if #J1.dts < 4000 then J1.dts[#J1.dts + 1] = dt end
    local pp = pv:getPosition()
    local wmod = P('world')
    local cam = wmod and wmod.camera and wmod.camera() or { x = pp.x, y = pp.y, z = pp.z + 2 }
    local seen = {}
    local function one(car, it, lvl)
      if not it.x or it.hidden or it.fadeDir then return end
      local dx, dy = it.x - pp.x, it.y - pp.y
      if dx * dx + dy * dy > RANGE_M * RANGE_M then return end
      seen[car] = true
      local h = J1.hist[car]
      if not h or h.lvl ~= lvl then h = { lvl = lvl }; J1.hist[car] = h end
      -- shift the history: 1 = now, 2 = last frame, 3 = the one before
      h[3], h[2] = h[2], h[1]
      h[1] = { x = it.x, y = it.y, z = it.z, px = pp.x, py = pp.y, pz = pp.z, dt = dt, hx = it.dx or 1, hy = it.dy or 0 }
      local a, b, c = h[1], h[2], h[3]
      if not (b and c) or b.dt <= 0 then return end
      local k = a.dt / b.dt
      if k < 0.5 or k > 2 then return end          -- a hitch: not the model's doing
      local function err(ax, ay, az, bx, by, bz, cx, cy, cz)
        return (ax - bx) - (bx - cx) * k, (ay - by) - (by - cy) * k, (az - bz) - (bz - cz) * k
      end
      local ex, ey, ez = err(a.x, a.y, a.z, b.x, b.y, b.z, c.x, c.y, c.z)
      local rx, ry, rz = err(a.x - a.px, a.y - a.py, a.z - a.pz, b.x - b.px, b.y - b.py, b.z - b.pz,
        c.x - c.px, c.y - c.py, c.z - c.pz)
      local hn = math.sqrt(a.hx * a.hx + a.hy * a.hy)
      if hn < 1e-6 then return end
      local ux, uy = a.hx / hn, a.hy / hn
      local n = J1.n + 1
      if n > 60000 then return end
      J1.n = n
      J1.wAlong[n], J1.wAcross[n], J1.wUp[n] = math.abs(ex * ux + ey * uy), math.abs(-ex * uy + ey * ux), math.abs(ez)
      J1.rAlong[n], J1.rAcross[n], J1.rUp[n] = math.abs(rx * ux + ry * uy), math.abs(-rx * uy + ry * ux), math.abs(rz)
      -- on screen: the relative error in pixels at this distance from the camera (1080p, 60 deg: 1663 px per rad)
      local dc = math.sqrt((a.x - cam.x) ^ 2 + (a.y - cam.y) ^ 2 + (a.z - cam.z) ^ 2)
      J1.px[n] = math.sqrt(rx * rx + ry * ry + rz * rz) * 1663 / math.max(dc, 3)
    end
    for car, it in pairs(puppets.byCar) do one(car, it, 1) end
    for li, L in ipairs(nearmodels.levels) do for car, it in pairs(L.byCar) do one(car, it, li == 1 and 0 or 10 + li) end end
    for car in pairs(J1.hist) do if not seen[car] then J1.hist[car] = nil end end
  end
  -- the model (and the game's physics, the player's car with it) moves by the SIM time of the frame, which differs
  -- from the real frame time by up to 30 %%: the smoothness is judged against the sim time (trace 2026-12-04)
  local model = P('model')
  if not rawget(_G, '__hwtJitterModel') then rawset(_G, '__hwtJitterModel', model.update) end
  local mOrig = rawget(_G, '__hwtJitterModel')
  model.update = function(W, mdt, ...)
    local J2 = rawget(_G, '__hwtJitter')
    if J2 then J2.mdt = mdt end
    return mOrig(W, mdt, ...)
  end
  if not rawget(_G, '__hwtJitterOrig') then rawset(_G, '__hwtJitterOrig', fade.update) end
  local orig = rawget(_G, '__hwtJitterOrig')
  fade.update = function(dt, ...)
    local r = orig(dt, ...)
    local J3 = rawget(_G, '__hwtJitter')
    local simDt = J3 and J3.mdt
    if J3 then J3.mdt = nil end
    local ok, err = true, nil
    if simDt and simDt > 0 then ok, err = pcall(sample, simDt) end
    if not ok then rawget(_G, '__hwtJitter').err = tostring(err) end
    return r
  end
  return { installed = true }
else
  local J = rawget(_G, '__hwtJitter')
  if not J then return { err = 'not installed' } end
  local out = { frames = J.frames, samples = J.n, err = J.err, dtP50 = pct(J.dts, 0.5), dtP95 = pct(J.dts, 0.95) }
  out.px = { p50 = pct(J.px, 0.5), p95 = pct(J.px, 0.95), p99 = pct(J.px, 0.99), over1 = over(J.px, 1), over3 = over(J.px, 3) }
  for _, key in ipairs({ 'wAlong', 'wAcross', 'wUp', 'rAlong', 'rAcross', 'rUp' }) do
    out[key] = { p50 = pct(J[key], 0.5), p95 = pct(J[key], 0.95), p99 = pct(J[key], 0.99), over2cm = over(J[key], 0.02),
      over5cm = over(J[key], 0.05) }
  end
  return out
end
