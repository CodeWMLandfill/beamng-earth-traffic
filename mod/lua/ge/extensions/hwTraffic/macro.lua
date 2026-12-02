-- hwTraffic macro: a cell transmission model (CTM) per carriageway on fixed cells, with on-ramp merges (the same
-- priority rule as the dashboard's runCTM), off-ramp diverges (FIFO node model), a point queue at the entry,
-- a capacity drop in queues, random daily capacity at bottlenecks, lane blocks, and a window that the micro model
-- owns (cells inside it take their state from the micro cars; fluxes cross its edges). Units: veh, m, s.
local config = require('hwTraffic/config')

local M = {}

local min, max, floor = math.min, math.max, math.floor

-- Create the model state for one carriageway built by corridor.buildCarriageway.
function M.newState(cw, seed)
  local c = cw.cells
  local st = { cw = cw, n = c.n, k = {}, q = {}, v = {}, upQ = 0, rampQ = {}, offQ = {}, t = 0,
    dayCap = {}, block = {}, cong = {}, windowA = nil, windowB = nil, inflowToWindow = 0, outflowFromWindow = 0,
    pendingIn = 0, served = { entry = 0, exit = 0, ramps = 0, offs = 0 }, totalIn = 0, totalOut = 0 }
  for i = 1, c.n do st.k[i], st.q[i], st.v[i], st.dayCap[i], st.block[i] = 0, 0, c.vf[i], 1.0, 0 end
  for j = 1, #cw.ramps do st.rampQ[j], st.offQ[j] = 0, 0 end
  M.drawDailyCapacity(st, seed or 1)
  return st
end

-- Random daily capacity: each bottleneck cell gets its own factor (normal, sd 5%, clipped), since real breakdown
-- varies day to day (Geistefeldt). Non-bottleneck cells get a small spread.
function M.drawDailyCapacity(st, seed)
  local s = seed % 2147483647
  if s <= 0 then s = s + 2147483646 end
  local function rnd() s = (s * 16807) % 2147483647; return s / 2147483647 end
  local function normal() local u1, u2 = max(rnd(), 1e-9), rnd(); return math.sqrt(-2 * math.log(u1)) * math.cos(2 * math.pi * u2) end
  local c = st.cw.cells
  for i = 1, st.n do
    local sd = c.bneck[i] < 1 and 0.05 or 0.02
    st.dayCap[i] = min(1.12, max(0.85, 1 + sd * normal()))
  end
end

local function lanesEff(st, i)
  local L = st.cw.cells.lanes[i]
  local b = st.block[i] or 0
  if b > 0 then L = max(0.3, L - b) end
  return L
end

-- critical density per lane (veh/m/lane) for cell i
local function kc(c, i) return c.cap[i] / c.vf[i] end

-- Congested state of cell i, with hysteresis: a cell breaks down above congestedAt x critical density and recovers
-- only below recoverAt x critical density. Without the band, 5-minute demand bursts on roads running at capacity
-- flicked cells in and out of breakdown (many 20-30 min jams); real breakdowns persist until the queue has drained.
local function isCong(st, c, i, L)
  local r = st.k[i] / L / kc(c, i)
  if st.cong[i] then return r > config.v.recoverAt end
  return r > config.v.congestedAt
end
M.isCong = isCong

function M.send(st, i)
  local c = st.cw.cells
  local L, Le = c.lanes[i], lanesEff(st, i)
  local cap = c.cap[i] * c.bneck[i] * st.dayCap[i]
  local congested = isCong(st, c, i, L)
  return min(c.vf[i] * st.k[i], cap * Le * (congested and (1 - config.v.capacityDrop) or 1))
end

function M.recv(st, i)
  local c = st.cw.cells
  local L, Le = c.lanes[i], lanesEff(st, i)
  local cap = c.cap[i] * c.bneck[i] * st.dayCap[i]
  if config.v.congestedBranch == 'measured' then
    -- Two-regime ("inverse lambda") diagram, as the detectors show it: a cell flowing freely takes up to its
    -- capacity; a congested cell takes w * (kj - k) with the congested branch fitted to PeMS D8 (w and kj from
    -- config). That branch does not meet the free-flow one at capacity: queues sit at ~30 veh/km/lane and ~55 km/h,
    -- not the ~44 and ~39 km/h a closed triangle forces (docs/CALIBRATION.md, "Why jams lasted too long").
    if not isCong(st, c, i, L) then return cap * Le end
    local kj = config.v.jamDensity_vkl / 1000
    return max(0, min(cap * Le, config.v.queueWave_kmh / 3.6 * (kj * L - st.k[i])))
  end
  local kj = kc(c, i) + c.cap[i] / c.w[i]          -- triangular FD: kj = kc + cap / w (per lane)
  return max(0, min(cap * Le, c.w[i] * (kj * L - st.k[i])))
end

-- One CTM step of dt seconds. demand = { entry = veh/s, ramps = {[j] = veh/s for on-ramps} }.
-- Cells in [windowA, windowB] are owned by the micro model: their k is set by M.setWindowDensity, the flux into
-- windowA comes from the micro model's actual accepted inflow (st.inflowToWindow, veh over the step) and the flux
-- out of windowB is the micro model's outflow (st.outflowFromWindow).
function M.step(st, dt, demand)
  local cw, c, n, k = st.cw, st.cw.cells, st.n, st.k
  local fl = st._fl or {}
  st._fl = fl
  local wa, wb = st.windowA, st.windowB
  -- entry point queue
  st.upQ = st.upQ + (demand.entry or 0) * dt
  st.totalIn = st.totalIn + (demand.entry or 0) * dt
  local r0 = M.recv(st, 1)
  if wa and wa <= 1 then r0 = math.huge end
  fl[1] = min(st.upQ / dt, r0)
  st.upQ = st.upQ - fl[1] * dt
  -- a queue that would reach far upstream of the corridor start: the excess drivers take another road (and are
  -- booked as diverted, so the conservation check still balances). Without this the hidden entry queue grows by
  -- thousands of cars in a long jam and keeps the corridor jammed for hours after demand has fallen.
  local qmax = config.v.entryQueueMax_m * c.lanes[1] * config.v.jamDensity_vkl / 1000
  if st.upQ > qmax then
    st.diverted = (st.diverted or 0) + st.upQ - qmax
    st.totalOut = st.totalOut + st.upQ - qmax
    st.upQ = qmax
  end
  if wa and wa <= 1 then st.pendingIn = st.pendingIn + fl[1] * dt end
  -- ramp lookup per cell
  local onAt, offAt = st._onAt, st._offAt
  if not onAt then
    onAt, offAt = {}, {}
    for j, r in ipairs(cw.ramps) do
      if r.kind == 'on' then onAt[r.cell] = j else offAt[r.cell] = j end
    end
    st._onAt, st._offAt = onAt, offAt
  end
  for j, r in ipairs(cw.ramps) do
    if r.kind == 'on' then
      local d = demand.ramps and demand.ramps[j] or 0
      st.rampQ[j] = st.rampQ[j] + d * dt
      st.totalIn = st.totalIn + d * dt
    end
  end
  local offOut = st._offOut or {}
  st._offOut = offOut
  -- ramps inside the micro window belong to the micro model (it spawns ramp cars and lets exiting cars leave)
  local function inWin(i) return wa and wb and i >= wa and i <= wb end
  for i = 2, n do
    local S, R = M.send(st, i - 1), M.recv(st, i)
    -- diverge at the end of cell i-1 (off-ramp in cell i-1): FIFO, the main flow is held back if the ramp is full
    local jo = not inWin(i - 1) and offAt[i - 1] or nil
    local beta = 0
    if jo then
      beta = st.cw.ramps[jo].splitNow or (st.cw.ramps[jo].split or 0.08)
      local rampCap = st.cw.ramps[jo].lanes * 1800 / 3600
      local through = (1 - beta)
      local f = S
      if through > 0 then f = min(f, R / through) end
      if beta > 0 then f = min(f, rampCap / beta) end
      S = f
      R = math.huge
    end
    local jn = not inWin(i) and onAt[i] or nil
    local flow
    if jn then
      local rs = min(st.rampQ[jn] / dt, (st.cw.ramps[jn].lanes or 1) * 1800 / 3600)
      local through = jo and S * (1 - beta) or S
      local Rr = M.recv(st, i)
      local tot = through + rs
      local inRamp
      if tot <= Rr then flow, inRamp = through, rs
      else
        local share = through / max(tot, 1e-9)
        flow, inRamp = Rr * share, Rr * (1 - share)
      end
      st.rampQ[jn] = st.rampQ[jn] - inRamp * dt
      k[i] = k[i] + inRamp * dt / c.len
      st.served.ramps = st.served.ramps + inRamp * dt
      if jo then offOut[jo] = flow / max(1 - beta, 1e-9) * beta; flow = flow end
      fl[i] = flow
    else
      if jo then
        fl[i] = S * (1 - beta)
        offOut[jo] = S * beta
      else
        fl[i] = min(S, R)
      end
    end
  end
  fl[n + 1] = M.send(st, n)
  -- the micro window: its edges carry the micro model's real fluxes
  if wa and wb then
    if wa > 1 then
      -- macro offers the window what cell wa-1 can send; the micro model takes whole cars from this offer and
      -- reports them in inflowToWindow, which is the real flux out of cell wa-1 (so nothing is counted twice).
      -- The offer is capped so a full window does not bank a burst for later.
      local want = M.send(st, wa - 1)
      st.pendingIn = min(st.pendingIn + want * dt, c.lanes[wa] * 2)
      fl[wa] = (st.inflowToWindow or 0) / dt
      st.inflowToWindow = 0
    end
    if wb < n then
      fl[wb + 1] = (st.outflowFromWindow or 0) / dt
      st.outflowFromWindow = 0
    else
      fl[n + 1] = 0          -- the window reaches the corridor end: the micro model books its own exits
    end
  end
  -- conservation update; cells inside the window are left to the micro model
  for i = 1, n do
    if not (wa and i >= wa and i <= wb) then
      local off = 0
      local jo = offAt[i]
      if jo then off = (offOut[jo] or 0) end
      local outflow = fl[i + 1] + off
      k[i] = max(0, k[i] + (fl[i] - outflow) * dt / c.len)
      if jo then st.served.offs = st.served.offs + off * dt end
    end
    local q = min(c.vf[i] * k[i], fl[i + 1])
    st.q[i] = q
    st.v[i] = k[i] > 1e-6 and min(c.vf[i], max(0.5, fl[i + 1] / k[i])) or c.vf[i]
  end
  st.totalOut = st.totalOut + fl[n + 1] * dt
  for jo in pairs(offOut) do st.totalOut = st.totalOut + (offOut[jo] or 0) * dt; offOut[jo] = 0 end
  for i = 1, n do st.cong[i] = isCong(st, c, i, c.lanes[i]) end
  st.t = st.t + dt
end

-- Vehicles currently in the model (cells + queues): used for the conservation check.
function M.vehicles(st)
  local c, sum = st.cw.cells, st.upQ
  if st.windowA and st.windowA <= 1 then sum = sum + st.pendingIn end
  for i = 1, st.n do sum = sum + st.k[i] * c.len end
  for j = 1, #st.rampQ do sum = sum + st.rampQ[j] end
  return sum
end

-- Micro model writes its own density into the cells it owns: counts[i] = cars in cell i.
function M.setWindowDensity(st, a, b, counts)
  local c = st.cw.cells
  st.windowA, st.windowB = a, b
  if not a then return end
  for i = a, b do st.k[i] = (counts[i] or 0) / c.len end
end

-- Density per lane (veh/km/lane) and speed (km/h) for overlays.
function M.cellView(st, i)
  local c = st.cw.cells
  return st.k[i] * 1000 / c.lanes[i], st.v[i] * 3.6, st.q[i] * 3600 / c.lanes[i]
end

-- Fill the cells around s with this many vehicles (used when the micro window retreats: its cars return as density).
function M.addVehicles(st, i, nveh)
  local c = st.cw.cells
  if i < 1 or i > st.n then return end
  st.k[i] = max(0, st.k[i] + nveh / c.len)
end

-- Run warm start: fast-forward the model over `hours` before `hourNow`, with demand(h) -> demand table.
-- Empty road: no cars in the cells or the queues (lane blocks and the day's capacities kept). For a fresh traffic
-- load after a jump in time (capture: a jam from one time of day must not carry into the next).
function M.empty(st)
  local c = st.cw.cells
  for i = 1, st.n do st.k[i], st.q[i], st.v[i], st.cong[i] = 0, 0, c.vf[i], false end
  for j = 1, #st.cw.ramps do st.rampQ[j], st.offQ[j] = 0, 0 end
  st.upQ, st.pendingIn, st.inflowToWindow, st.outflowFromWindow = 0, 0, 0, 0
end

-- Free-flow state for a demand: each cell gets the density that carries the flow reaching it at free-flow speed
-- (entry flow, plus on-ramps, minus off-ramp splits along the way). Warm starts begin from this at 03:00 instead of
-- an empty road: near capacity the model has two stable states (flowing / broken down), so an empty start can tip a
-- merge the other way from where a full day of history leaves it.
function M.fillFree(st, demand)
  local cw, c = st.cw, st.cw.cells
  local f = demand.entry or 0
  local onAt, offAt = {}, {}
  for j, r in ipairs(cw.ramps) do
    if r.kind == 'on' then onAt[r.cell] = j else offAt[r.cell] = j end
  end
  for i = 1, st.n do
    if onAt[i] then f = f + (demand.ramps and demand.ramps[onAt[i]] or 0) end
    local cap = c.cap[i] * c.bneck[i] * st.dayCap[i] * c.lanes[i]
    local fi = min(f, cap * 0.95)
    st.k[i] = fi / c.vf[i]
    st.v[i], st.q[i] = c.vf[i], fi
    if offAt[i] then f = f * (1 - (cw.ramps[offAt[i]].split or 0.08)) end
  end
end

function M.warmStart(st, hourNow, hours, demandAt, dt)
  dt = dt or config.v.macroStep_s
  local steps = floor(hours * 3600 / dt)
  local h0 = hourNow - hours
  for s = 1, steps do
    M.step(st, dt, demandAt(h0 + s * dt / 3600))
  end
  st.t = 0
end

return M
