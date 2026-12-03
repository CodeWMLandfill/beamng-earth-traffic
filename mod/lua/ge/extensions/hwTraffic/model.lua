-- hwTraffic model: runs the whole traffic model for a corridor, with no engine calls. The macro model (CTM) of
-- every carriageway steps every macroStep_s; the micro model steps at microHz inside a window around a centre s
-- that the engine gives per carriageway (the player's projection, or the camera's). Demand comes from the
-- corridor's data tier and the model clock (hour of day, day type). main.lua and the offline tests both drive it.
local config = require('hwTraffic/config')
local corridor = require('hwTraffic/corridor')
local macro = require('hwTraffic/macro')
local micro = require('hwTraffic/micro')

local M = {}

-- opts: { hour = 0..24 (model clock start), dayType = 'weekday'|'saturday'|'sunday', seed }
function M.new(cor, opts)
  opts = opts or {}
  local W = { cor = cor, mac = {}, mic = {}, t = 0, hour0 = opts.hour or 8, dayType = opts.dayType or 'weekday',
    accMacro = 0, accMicro = 0, alpha = 1, steps = { macro = 0, micro = 0 }, seed = opts.seed or 7 }
  M.seedNoise(W, W.seed)
  for k, id in ipairs(cor.order) do
    local cw = cor.cways[id]
    M.fitCapacity(cw)
    W.mac[id] = macro.newState(cw, (opts.seed or 7) * 31 + k)
    W.mic[id] = micro.new(cw, (opts.seed or 7) * 131 + k)
  end
  return W
end

-- A road that the data says carries more than our capacity could serve must have more capacity: busy detector
-- stations in PeMS D8 carry 30000+ veh/day per lane, which at a 6% peak hour is more than a 2160 veh/h/lane road
-- with 0.87 merges can pass, and the model would sit jammed from the morning peak to midnight. So when the weekday
-- peak hour of the entry demand (per lane) is above what the narrowest merge passes, every cell's capacity is raised
-- so that peak lands at capFitTarget of it (a short peak jam, as on real busy roads), by at most capFitMax.
function M.fitCapacity(cw)
  local v = config.v
  if cw.capFit or not v.capFitTarget or v.capFitTarget <= 0 then return end
  local peak = 0
  for h = 0, 23 do
    local f = corridor.entryFlow(cw, h + 0.5, 'weekday', config.t.forceDataTier)
    peak = math.max(peak, f)
  end
  local c = cw.cells
  -- each road gets its own headroom (fixed per road: a hash of its id and length, uniform with sd capFitSpread), so
  -- busy roads are not all set exactly at capacity: one identical margin made every one of them flick in and out of
  -- breakdown in 20-30 minute bursts; real busy roads range from "always flows" to "jams every peak"
  local hsh = math.floor(cw.line and cw.line.length or 0)
  for ch in tostring(cw.id):gmatch('.') do hsh = (hsh * 31 + ch:byte()) % 1000003 end
  local u = ((hsh * 7919) % 1000003) / 1000003
  local headroom = 1 + (v.capFitSpread or 0) * 1.732 * (2 * u - 1)
  local need = peak / (c.lanes[1] or 1) / (v.capacity_vhl / 3600 * v.mergeCapFactor * v.capFitTarget) * headroom
  local scale = math.max(1, math.min(v.capFitMax, need))
  cw.capFit = scale
  if scale > 1 then for i = 1, c.n do c.cap[i] = c.cap[i] * scale end end
end

function M.hour(W) return (W.hour0 + W.t / 3600) % 24 end

-- Demand noise, calibrated on PeMS D8 (docs/CALIBRATION.md): within an hour, 5-minute counts at free-flowing
-- detectors scatter exactly as Poisson arrivals do (CV 6.1% measured, 6.4% Poisson; 15-minute CV 3.6%, so the
-- 5-minute blocks are independent); from one weekday to the next the same hour's volume varies by ~5% (sd). So each
-- model day draws one demand level for the corridor, and every 5 minutes of model time each source (entry, on-ramps)
-- draws a new Poisson-sized multiplier. The scatter is held over the block: per-step (2 s) scatter would make every
-- 200 m cell flicker over critical density and jam the whole road.
function M.seedNoise(W, seed)
  local s = (seed or 7) * 7919 % 2147483647
  if s <= 0 then s = s + 2147483646 end
  W.rngS = s
  W.dayFactor = math.max(0.85, math.min(1.15, 1 + config.v.demandDaySd * M.normal(W)))
  W.noise = {}
end

local function rnd(W)
  W.rngS = (W.rngS * 16807) % 2147483647
  return W.rngS / 2147483647
end

function M.normal(W)
  local u1, u2 = math.max(rnd(W), 1e-9), rnd(W)
  return math.sqrt(-2 * math.log(u1)) * math.cos(2 * math.pi * u2)
end

-- demand table for macro.step at a given hour (mean flows: the debug window shows these)
function M.demand(W, cw, hour)
  local entry, tier = corridor.entryFlow(cw, hour, W.dayType, config.t.forceDataTier)
  local df = W.dayFactor or 1
  local ramps = {}
  for j, r in ipairs(cw.ramps) do
    if r.kind == 'on' then ramps[j] = corridor.rampFlow(cw, r, hour, W.dayType, entry) * df
    else r.splitNow = corridor.offSplit(r) end
  end
  return { entry = entry * df, ramps = ramps, tier = tier }
end

-- the demand a macro step actually feeds in: the mean demand times this 5-minute block's arrival scatter
local BLOCK_S = 300
local function mul(W, nz, key, f)
  local m = nz[key]
  if not m then
    m = math.max(0.5, math.min(1.5, 1 + M.normal(W) / math.sqrt(math.max(f * BLOCK_S, 1))))
    nz[key] = m
  end
  return f * m
end

function M.stepDemand(W, cw, hour)
  local d = M.demand(W, cw, hour)
  if not config.v.demandPoisson then return d end
  local block = math.floor(hour * 3600 / BLOCK_S)
  local nz = W.noise[cw.id]
  if not nz or nz.block ~= block then nz = { block = block }; W.noise[cw.id] = nz end
  d.entry = mul(W, nz, 'e', d.entry)
  for j, f in pairs(d.ramps) do d.ramps[j] = mul(W, nz, j, f) end
  return d
end

-- How much model time a warm start runs: from the last warmFrom_h (03:00, the quietest hour of every day type in
-- PeMS: no jam survives it) up to now, at least warmMin_h (time to fill the corridor at free-flow speed), at most
-- warmMax_h. A fixed warmStart_h > 0 overrides it. Measured in docs/CALIBRATION.md: a fixed 1.5 h misses the evening
-- jam whenever it started more than ~1.5 h before the player arrived.
function M.warmHours(hNow)
  local v = config.v
  if v.warmStart_h and v.warmStart_h > 0 then return v.warmStart_h end
  local h = (hNow - v.warmFrom_h) % 24
  return math.max(v.warmMin_h, math.min(v.warmMax_h, h))
end

-- Fast-forward the macro model so the player starts in warm traffic. hours: nil = M.warmHours (the default).
-- fresh: start from an empty road (a jump in time), else continue from the current state.
-- The part older than warmCoarseAfter_h runs at warmStep_s (still inside the CTM's CFL limit), the last part at the
-- live macro step, so a 20 h warm start costs about what 9 h did at the live step.
function M.warmStart(W, hours, fresh)
  local v = config.v
  local hNow = M.hour(W)
  local auto = hours == nil and not (config.v.warmStart_h and config.v.warmStart_h > 0)
  hours = hours or M.warmHours(hNow)
  local t0 = os.clock()
  for _, id in ipairs(W.cor.order) do
    local cw = W.cor.cways[id]
    local st = W.mac[id]
    if fresh then
      macro.empty(st)
      -- an auto warm start begins at the quiet hour: start from its free-flow state rather than an empty road
      if auto then macro.fillFree(st, M.demand(W, cw, (hNow - hours) % 24)) end
    end
    local fine = math.min(hours, v.warmCoarseAfter_h)
    local coarse = hours - fine
    local h = hNow - hours
    local dtc = math.min(v.warmStep_s, 0.85 * cw.cells.len / math.max(cw.cells.vf[1], 1))
    for _, part in ipairs({ { coarse, dtc }, { fine, v.macroStep_s } }) do
      local dt = part[2]
      local steps = math.floor(part[1] * 3600 / dt + 0.5)
      for k = 1, steps do
        h = h + dt / 3600
        macro.step(st, dt, M.stepDemand(W, cw, h % 24))
        -- W.warmYield: stream.lua warms new road in slices over several frames (called in a coroutine)
        if W.warmYield and k % 25 == 0 then W.warmYield() end
      end
    end
    st.t = 0
  end
  W.warmed = { hours = hours, ms = (os.clock() - t0) * 1000 }
  return W.warmed
end

-- Drop a carriageway's micro window: its cars go back to macro density (k already holds their count).
function M.clearWindow(W, id, env)
  local ms, st = W.mic[id], W.mac[id]
  if not ms.wa then return end
  micro.settleFlux(ms, st)
  local keep = {}
  for _, c in ipairs(ms.cars) do
    if c.pinned and c.tier ~= 'real' then keep[#keep + 1] = c
    elseif env and env.onRemove then env.onRemove(c, 'window') end
  end
  ms.cars = keep
  ms.ghost, ms.eased = {}, {}
  if ms.wa <= 1 then st.upQ = st.upQ + st.pendingIn end
  st.pendingIn, st.inflowToWindow, st.outflowFromWindow = 0, 0, 0
  ms.wa, ms.wb, ms.sA, ms.sB = nil, nil, nil, nil
  st.windowA, st.windowB = nil, nil
end

-- env = { centre = { [cwId] = s or nil }, playerS = { [cwId] = s }, canSpawnAt, onRemove }
function M.update(W, dt, env)
  local v, tg = config.v, config.t
  env = env or {}
  dt = dt * v.timeScale
  W.t = W.t + dt
  -- macro
  if not tg.freezeMacro then
    W.accMacro = W.accMacro + dt
    local guard = 0
    while W.accMacro >= v.macroStep_s and guard < 5 do
      W.accMacro = W.accMacro - v.macroStep_s
      guard = guard + 1
      local h = M.hour(W)
      for _, id in ipairs(W.cor.order) do
        local cw = W.cor.cways[id]
        macro.step(W.mac[id], v.macroStep_s, M.stepDemand(W, cw, h))
      end
      W.steps.macro = W.steps.macro + 1
    end
    if guard >= 5 then W.accMacro = 0 end
  end
  -- micro
  local mdt = 1 / v.microHz
  local doStep = not tg.freezeMicro or tg.stepOnce
  if doStep then
    W.accMicro = W.accMicro + (tg.freezeMicro and mdt or dt)
    local guard = 0
    while W.accMicro >= mdt and guard < 3 do
      W.accMicro = W.accMicro - mdt
      guard = guard + 1
      for _, id in ipairs(W.cor.order) do
        local ms, st = W.mic[id], W.mac[id]
        local sc = env.centre and env.centre[id]
        if sc then
          local opp = env.playerCw and env.playerCw ~= id
          local rs = config.rangeScale()
          local ahead = (opp and v.opposingWindow_m or v.window_m) * rs
          local behind = (opp and v.opposingWindow_m or v.windowBehind_m) * rs
          micro.setWindow(ms, st, sc, ahead, behind, nil,
            { playerS = env.playerS and env.playerS[id], onRemove = env.onRemove, canSpawnAt = env.canSpawnAt,
              noSpawnNear = env.noSpawnNear })
          micro.step(ms, st, mdt, { playerS = env.playerS and env.playerS[id], onRemove = env.onRemove,
            canSpawnAt = env.canSpawnAt, noSpawnNear = env.noSpawnNear })
        elseif ms.wa then
          M.clearWindow(W, id, env)
        end
      end
      W.steps.micro = W.steps.micro + 1
    end
    if guard >= 3 then W.accMicro = 0 end
    tg.stepOnce = false
  end
  W.alpha = math.min(1, W.accMicro / mdt)
end

-- Conservation per carriageway: in - out - inside (should stay ~0; fractional ghosts make it non-integer)
function M.balance(W, id)
  local st = W.mac[id]
  -- cars that crossed a window edge since the last macro step are booked twice (inflow) or not yet (outflow)
  local pending = (st.outflowFromWindow or 0) - (st.inflowToWindow or 0)
  return st.totalIn - st.totalOut - macro.vehicles(st) - pending
end

-- every model car with its carriageway, for the tier logic and the debug tools
function M.allCars(W, out)
  out = out or {}
  local n = 0
  for _, id in ipairs(W.cor.order) do
    for _, c in ipairs(W.mic[id].cars) do n = n + 1; out[n] = c end
  end
  for i = n + 1, #out do out[i] = nil end
  return out
end

return M
