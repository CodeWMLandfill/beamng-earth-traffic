-- hwTraffic micro: car-following (IDM) and lane changing (MOBIL) for every model car inside the micro window of
-- one carriageway, ported from the Freeway Traffic Lab (dashboard/sim.js) with the same parameters. Adds what the
-- game needs: a moving window coupled to the macro cells, on-ramp (acceleration lane) and off-ramp (deceleration
-- lane) zones from the corridor, pinned cars (the player and real cars, moved by physics, seen by everyone),
-- a lateral lane-change profile for drawing, yielding, and a density cap next to the player. Pure Lua.
-- Lanes: 0 is the rightmost lane, -1 is the ramp lane right of lane 0 (only inside a ramp zone).
local config = require('hwTraffic/config')
local corridor = require('hwTraffic/corridor')
local cars = require('hwTraffic/cars')
local geo = require('hwTraffic/geo')
local lanefix = require('hwTraffic/lanefix')

local M = {}

local min, max, abs, floor, huge, sqrt = math.min, math.max, math.abs, math.floor, math.huge, math.sqrt

function M.new(cw, seed)
  return { cw = cw, cars = {}, by = {}, t = 0, r = cars.rng(seed or 7), blocks = {}, slow = {},
    sA = nil, sB = nil, wa = nil, wb = nil, ghost = {}, eased = {}, decided = {},
    stats = { lc = 0, inserted = 0, rampIn = 0, exited = 0, leftWindow = 0, spawned = 0, returned = 0,
      capped = 0, insertFail = 0, forcedMerge = 0 },
    -- semi share from the road's data (usdata demand), else config.v.truckShare
    truckShare = cw and cw.spec and cw.spec.demand and cw.spec.demand.truckShare or nil }
end

-- ------------------------------------------------------------------ geometry helpers
local function cellOf(cw, s)
  local c = cw.cells
  return max(1, min(c.n, floor(s / c.len) + 1))
end

local function lanesAt(cw, s) return cw.cells.lanes[cellOf(cw, s)] end

-- ramp zone holding s for lane -1: returns ramp, index
local function rampZone(cw, s)
  for j, r in ipairs(cw.ramps) do
    if r.kind == 'on' then
      if s >= r.s and s <= r.s + r.length then return r, j end
    else
      if s >= r.s - r.length and s <= r.s + 40 then return r, j end
    end
  end
  return nil
end
M.rampZone = rampZone

-- Lane count blended over 120 m around a cell boundary where it changes, for lateral positions only: with the
-- integer count every car jumped half a lane sideways at each change of the OSM lanes tag (seen as weaving).
local function lanesSmooth(cw, s)
  local c = cw.cells
  local k = floor(s / c.len + 0.5)
  local L = c.lanesRef or c.lanes                  -- the through lanes stay put past an auxiliary lane (corridor)
  local a, b = L[max(1, min(c.n, k))], L[max(1, min(c.n, k + 1))]
  if a == b then return a end
  local t = max(0, min(1, (s - (k * c.len - 60)) / 120))
  t = t * t * (3 - 2 * t)
  return a + (b - a) * t
end
M.lanesSmooth = lanesSmooth

-- Lateral offset of a lane at s (lane -1 is one lane right of lane 0).
-- The player passing a slow edge lane fast, near its outer side, is beside it on the shoulder even where our line
-- sits a metre or two off the game's road (in-game run 2026-12-03, I-405: the right shoulder was read as lane 0 and
-- the queue he passed was swapped in and out, 19 soft-body crashes). Called after pin for the player only.
M.PASS_MS = 8          -- faster than every car in the edge lane beside him by this much
M.PASS_U = 0.25        -- and within this many lane widths of the outer line (or past it)
function M.passingShoulder(ms, d)
  if d.shoulder or not d.u or (d.v or 0) < M.PASS_MS then return d.shoulder end
  local n = d.nLanes or 1
  local edge
  if d.u <= -0.5 + M.PASS_U then edge = 0 elseif d.u >= n - 0.5 - M.PASS_U then edge = n - 1 else return nil end
  local seen = false
  for _, c in ipairs(ms.cars) do
    if c ~= d and c.lane == edge and not c.shoulder and abs(c.s - d.s) < 30 then
      if c.v > d.v - M.PASS_MS then return nil end
      seen = true
    end
  end
  if seen then d.shoulder, d.lane = true, edge end
  return d.shoulder
end

function M.laneLat(cw, lane, s)
  return corridor.laneOffset(lane, lanesSmooth(cw, s))
end

-- ------------------------------------------------------------------ IDM
local delta = 4
local function idm(d, v, s, vl, v0)
  local acc = d.a * (1 - (v / max(v0, 0.1)) ^ delta)
  if s then
    local ss = d.s0 + max(0, v * d.T + v * (v - vl) / (2 * sqrt(d.a * d.b)))
    acc = acc - d.a * (ss / max(s, 0.1)) ^ 2
  end
  return max(acc, -9)
end
M.idm = idm

-- lane lists sorted by s
function M.sortLanes(ms)
  local by = ms.by
  for k in pairs(by) do by[k] = nil end
  for _, c in ipairs(ms.cars) do
    if not c.shoulder then                         -- a car on the shoulder is in no lane (M.pin)
      local l = by[c.lane]
      if not l then l = {}; by[c.lane] = l end
      l[#l + 1] = c
    end
  end
  for _, l in pairs(by) do table.sort(l, function(a, b) return a.s < b.s end) end
  return by
end

-- leader and follower of position s in a sorted lane list, excluding self
local function neigh(arr, s, self)
  if not arr then return nil, nil end
  local lo, hi = 1, #arr + 1
  while lo < hi do
    local m = floor((lo + hi) / 2)
    if arr[m].s <= s then lo = m + 1 else hi = m end
  end
  local lead = arr[lo]
  if lead == self then lead = arr[lo + 1] end
  local fi = lo - 1
  if arr[fi] == self then fi = fi - 1 end
  return lead, arr[fi]
end
M.neigh = neigh

local function blockAhead(ms, lane, s, range)
  local best
  for _, b in ipairs(ms.blocks) do
    if b.lane == lane and b.s1 > s and b.s0 - s < range and (not best or b.s0 < best.s0) then best = b end
  end
  return best
end

-- where lane `lane` ends ahead of s (a lane drop), within range; nil if it continues
local function laneEndAhead(ms, lane, s, range)
  if lane < 0 then return nil end
  local cw = ms.cw
  local c = cw.cells
  local i0 = cellOf(cw, s)
  local i1 = cellOf(cw, s + range)
  for i = i0, i1 do
    if c.lanes[i] <= lane then return (i - 1) * c.len end
  end
  return nil
end

local function v0At(ms, d)
  if d.slowV then return d.slowV end
  local cw = ms.cw
  local vf = cw.cells.vf[cellOf(cw, d.s)] or cw.cells.vf[1]
  local v0 = d.v0f * vf / 1.1          -- cells carry posted * 1.1; v0f spreads drivers around the posted speed
  for _, b in ipairs(ms.blocks) do
    if d.lane ~= b.lane and d.s > b.s0 - 150 and d.s < b.s1 + 50 then return v0 * 0.7 end   -- rubbernecking
  end
  return v0
end

local function laneOK(ms, lane, s)
  if lane == -1 then return rampZone(ms.cw, s) ~= nil end
  if lane < 0 or lane >= lanesAt(ms.cw, s) then return false end
  for _, b in ipairs(ms.blocks) do
    if b.lane == lane and s > b.s0 - 6 and s < b.s1 + 6 then return false end
  end
  return true
end
M.laneOK = laneOK

-- acceleration of driver d placed in lane at s with speed v
local function accIn(ms, d, lane, s, v, by, anticipate)
  local v0 = v0At(ms, d)
  local lead = neigh(by[lane], s, d)
  local gap, vl
  if lead then gap, vl = lead.s - lead.len - s, lead.v
  elseif ms.edgeV and ms.sB and lane >= 0 then
    -- past the window's downstream end the road is macro cells: when they are slow (a queue the window runs into),
    -- the first car of each lane follows a stand-in car that keeps their speed, at the gap a driver keeps at it
    gap, vl = ms.sB - s + d.s0 + ms.edgeV * d.T, ms.edgeV
  end
  -- obstacles: blocks, the end of a dropped lane, the end of an on-ramp acceleration lane
  local b = blockAhead(ms, lane, s, 1e9)
  if b then local so = max(b.s0, s + 0.5) - s; if not gap or so < gap then gap, vl = so, 0 end end
  local le = laneEndAhead(ms, lane, s, 400)
  if le then local so = max(le, s + 0.5) - s; if not gap or so < gap then gap, vl = so, 0 end end
  if lane == -1 then
    local r = rampZone(ms.cw, s)
    if r and r.kind == 'on' and s > r.s + r.length - 120 then
      local so = r.s + r.length - s
      if not gap or so < gap then gap, vl = max(so, 0.5), 0 end
    end
  end
  if anticipate and gap then
    -- reaction delay, made up for by looking ahead (Human Driver Model; traffic-lab sim.js): the driver acts on the
    -- gap and own speed it expects one delay from now
    local tau = config.v.reaction_s * config.v.anticipation
    if tau > 0 then
      gap = max(0.1, gap - (v - (vl or 0)) * tau)
      v = max(0, v + (d.acc or 0) * tau)
    end
  end
  local acc = idm(d, v, gap, vl or 0, v0)
  -- zipper: lane-0 drivers in an on-ramp zone ease off (max 1.5 m/s^2) for a ramp car just ahead of them
  -- that is still moving (> 5 m/s). Easing off for a ramp car stopped in the queue jammed lane 0 for good: lane 0
  -- stopped behind the queue, the queue never found a gap, lanes 1-2 ran on (capture feedback: "the right two
  -- lanes always fill up"; near capacity L0/L1/L2 37/22/13 cars per 400 m before, 14/13/11 after).
  if lane == 0 and by[-1] then
    local rl = neigh(by[-1], s, d)
    if rl then
      local g = rl.s - rl.len - s
      local r = rampZone(ms.cw, rl.s)
      if r and r.kind == 'on' and g > 0 and g < 60 and (not gap or g < gap) and rl.wantsIn and rl.v > 5 then
        local c = idm({ a = d.a, b = d.b, T = d.T * 0.5, s0 = d.s0 * 0.5 }, v, g, rl.v, v0)
        acc = min(acc, max(c, -1.5))
      end
    end
  end
  -- courtesy: a courteous driver eases off for a car just ahead in the next lane that must get out of its lane
  if d.courteous and lane >= 0 then
    for _, al in ipairs({ lane - 1, lane + 1 }) do
      local arr = by[al]
      if arr then
        local m = neigh(arr, s, d)
        if m and m.wantsMerge and m.wantsMerge > 0 and not m.pinned then
          local g = m.s - m.len - s
          if g > d.s0 + 1.5 and g < 45 then
            local c = idm({ a = d.a, b = d.b, T = d.T * 0.4, s0 = d.s0 * 0.5 }, v, g, m.v, v0)
            acc = min(acc, max(c, -2.5))
          end
        end
      end
    end
  end
  -- yield: a car that should be real but has no slot keeps clear of the player
  if d.yieldTo then
    local p = d.yieldTo
    if p.s > s then
      local g = p.s - p.len - s - config.v.contactGap_m * 0.5
      acc = min(acc, idm(d, v, max(g, 0.5), p.v, v0))
    end
  end
  return acc
end
M.accIn = accIn

-- ------------------------------------------------------------------ lane changes (MOBIL)
local function exitRamp(ms, d)
  if not d.exitJ then return nil end
  return ms.cw.ramps[d.exitJ]
end

local function mobil(ms, d, by)
  local v = config.v
  if d.slowV or d.pinned or d.lcT then return end
  local ex0 = d.exitJ and ms.cw.ramps[d.exitJ]
  local urgent0 = (d.wantsMerge or 0) > 0 or d.lane == -1 or (ex0 and ex0.s - d.s < 1500 and ex0.s > d.s)
  if d.lcCool > 0 and not urgent0 then return end
  local cur = d.lane
  local aCur = accIn(ms, d, cur, d.s, d.v, by)
  local ex = exitRamp(ms, d)
  local best, bestGain = nil, 0
  local opts = cur == -1 and { 0 } or { cur - 1, cur + 1 }
  local urgent = (d.wantsMerge or 0) > 0 or cur == -1 or (ex and ex.s - d.s < 1500 and ex.s > d.s)
  for _, nl in ipairs(opts) do
    local ok = laneOK(ms, nl, d.s)
    -- no going back to the lane just left (discretionary changes only): stops the left-right-left weave
    if ok and not urgent and d.lcPrevLane == nl and ms.t - (d.lcAt or -1e9) < v.lcNoReturn_s then ok = false end
    local rz = nl == -1 and rampZone(ms.cw, d.s)
    if nl == -1 and (not rz or rz.kind ~= 'off' or not ex or rz ~= ex) then ok = false end
    if cur == -1 and nl == 0 then
      local r = rampZone(ms.cw, d.s)
      if r and r.kind == 'off' then ok = false end      -- an exiting car stays out
    end
    if ok then
      local nlead, nfoll = neigh(by[nl], d.s, d)
      local gapF = nfoll and (d.s - d.len - nfoll.s) or 1e9
      local gapL = nlead and (nlead.s - nlead.len - d.s) or 1e9
      local urg = d.wantsMerge or 0
      local bSafe = v.bSafe_ms2 + 4 * urg
      if gapF >= 1 - 0.5 * urg and gapL >= 1 - 0.5 * urg then
        local aNew = accIn(ms, d, nl, d.s, d.v, by)
        local aNF, aNFnew = 0, 0
        local safe = aNew >= -bSafe
        if nfoll and safe then
          aNF = accIn(ms, nfoll, nl, nfoll.s, nfoll.v, by)
          aNFnew = idm(nfoll, nfoll.v, gapF, d.v, v0At(ms, nfoll))
          if aNFnew < -bSafe then safe = false end
          if nfoll.pinned and gapF < 8 then safe = false end      -- never cut in tight in front of the player
        end
        if safe then
          local _, ofoll = neigh(by[cur], d.s, d)
          local dOF = 0
          if ofoll then
            local aOF = accIn(ms, ofoll, cur, ofoll.s, ofoll.v, by)
            local olead = neigh(by[cur], d.s + 0.01, d)
            local sOF = olead and (olead.s - olead.len - ofoll.s) or nil
            dOF = idm(ofoll, ofoll.v, sOF, olead and olead.v or 0, v0At(ms, ofoll)) - aOF
          end
          local bias
          local blk = blockAhead(ms, cur, d.s, 400)
          local le = laneEndAhead(ms, cur, d.s, 600)
          if cur == -1 then
            local r = rampZone(ms.cw, d.s)
            bias = 2 + 4 * max(0, (d.s - r.s) / r.length)                      -- must merge
          elseif nl == -1 then
            bias = 5                                                            -- take the exit
          elseif blk then
            bias = 3 + 3 * max(0, 1 - (blk.s0 - d.s) / 400)                     -- leave a blocked lane
          elseif le then
            bias = (nl < cur) and (3 + 3 * max(0, 1 - (le - d.s) / 600)) or -5  -- leave a dropped lane
          elseif blockAhead(ms, nl, d.s, 400) or laneEndAhead(ms, nl, d.s, 600) then
            bias = -5
          elseif ex and ex.s - d.s < 1500 and ex.s > d.s then
            bias = nl < cur and (1.5 + 3 * (1 - (ex.s - d.s) / 1500)) or -3     -- get right for the exit
          else
            local rz0 = rampZone(ms.cw, d.s + 100)
            if rz0 and rz0.kind == 'on' and cur == 0 and nl == 1 and by[-1] and #by[-1] > 0 then
              bias = v.courtesy                                                 -- make room for merging cars
            elseif rz0 and rz0.kind == 'on' and nl == 0 then
              bias = -v.courtesy
            else
              bias = nl < cur and v.keepRight or -v.keepRight
            end
          end
          local gain = aNew - aCur + v.politeness * (aNFnew - aNF + dOF) + bias - v.lcThreshold
            - ((d.v > 18 and cur ~= -1) and v.passThreshold or 0)
          if gain > bestGain then bestGain, best = gain, nl end
        end
      end
    end
  end
  if best then
    d.lcFrom = d.lat
    d.lcT = 0
    d.lcDir = best < cur and 1 or -1        -- +1 = moving right
    d.lcPrevLane, d.lcAt = cur, ms.t
    d.lane = best
    -- the next discretionary change only after this one is done plus a pause (randomised per driver)
    d.lcCool = v.laneChangeDur_s + v.lcCooldown_s * (0.7 + 0.6 * (d.lcPhase or 0.5))
    if cur ~= -1 then ms.stats.lc = ms.stats.lc + 1 end
    return true
  end
end

-- ------------------------------------------------------------------ spawning
-- Driver decides at spawn which downstream off-ramp (if any) it takes within the window's look-ahead.
local function decideExit(ms, d)
  local r = ms.r
  for j, ramp in ipairs(ms.cw.ramps) do
    if ramp.kind == 'off' and ramp.s > d.s + 150 and ramp.s < d.s + 3000 then
      local split = ramp.splitNow or ramp.split or 0.08
      if r() < split then d.exitJ = j end
      return
    end
  end
end

-- place a new car at s in lane if the equilibrium gap allows; returns the car or nil
local function tryInsert(ms, lane, s, vIns, bunched, by, car)
  -- the roll is always drawn (same random sequence with semis on or off); config.t.semis off: no semis (owner 2026-12-04)
  local semi = ms.r() < (ms.truckShare or config.v.truckShare)
  local d = car or cars.newCar(ms.r, semi and config.t.semis)
  vIns = min(vIns or 25, v0At(ms, { s = s, v0f = d.v0f, lane = lane }) * 0.95)
  local arr = by[lane]
  local lead, foll = neigh(arr, s, nil)
  if lead then
    local gap = lead.s - lead.len - s
    vIns = min(vIns, lead.v)
    if gap < d.s0 + vIns * d.T * (bunched and 0.9 or 1.05) then return nil end
  end
  if foll then
    local gap = s - d.len - foll.s
    if gap < foll.s0 + foll.v * foll.T * 0.6 then return nil end
  end
  d.s, d.sPrev, d.lane, d.v = s, s, lane, max(0, vIns); d.kPrev = nil
  d.lat = M.laneLat(ms.cw, lane, s)
  d.latPrev = d.lat
  d.born = ms.t
  d.cwId = ms.cw.id
  ms.cars[#ms.cars + 1] = d
  if arr then
    table.insert(arr, d)
    table.sort(arr, function(a, b) return a.s < b.s end)
  else by[lane] = { d } end
  decideExit(ms, d)
  return d
end
M.tryInsert = tryInsert

-- cars entering the window at its upstream edge (from macro) and from on-ramps inside the window
local function insertArrivals(ms, st, by, env)
  local v = config.v
  local cw = ms.cw
  local sA = ms.sA or 0
  local vIn = st and st.v[max(1, (ms.wa or 1) - 1)] or 25
  local tries = 0
  while st and st.pendingIn >= 1 and tries < 3 do
    tries = tries + 1
    -- the lane with the most space at the entry
    local bestL, bestS = 0, -1
    for l = 0, lanesAt(cw, sA + 1) - 1 do
      local lead = neigh(by[l], sA, nil)
      local sp = lead and (lead.s - lead.len - sA) or 1e9
      if sp > bestS then bestS, bestL = sp, l end
    end
    local d = tryInsert(ms, bestL, sA + 0.5, vIn, ms.r() < 0.3, by)
    if not d then ms.stats.insertFail = ms.stats.insertFail + 1; break end
    st.pendingIn = st.pendingIn - 1
    st.inflowToWindow = (st.inflowToWindow or 0) + 1
    ms.stats.inserted = ms.stats.inserted + 1
  end
  -- on-ramps inside the window: whole cars from the macro ramp queue
  if st then
    for j, r in ipairs(cw.ramps) do
      if r.kind == 'on' and ms.sA and r.s >= ms.sA and r.s < ms.sB and (st.rampQ[j] or 0) >= 1 then
        if not env or not env.canSpawnAt or env.canSpawnAt(cw, r.s, -1) then
          local d = tryInsert(ms, -1, r.s + 1, 0.75 * v.v0_ms, false, by)
          if d then
            d.wantsIn = true
            st.rampQ[j] = st.rampQ[j] - 1
            st.served.ramps = st.served.ramps + 1
            ms.stats.rampIn = ms.stats.rampIn + 1
          end
        end
      end
    end
  end
end

-- ------------------------------------------------------------------ window (coupling with the macro cells)
local function countCells(ms)
  local cnt = ms._cnt or {}
  ms._cnt = cnt
  for i = ms.wa or 1, ms.wb or 0 do cnt[i] = ms.ghost[i] or 0 end
  local cw = ms.cw
  for _, c in ipairs(ms.cars) do
    if not c.pinned or c.tier == 'real' then
      local i = cellOf(cw, c.s)
      if cnt[i] then cnt[i] = cnt[i] + 1 end
    end
  end
  return cnt
end

-- The macro cells inside the window take their density from the micro cars (+ ghosts).
local function macroSetWindow(ms, st)
  local cnt = countCells(ms)
  local c = ms.cw.cells
  st.windowA, st.windowB = ms.wa, ms.wb
  for i = ms.wa, ms.wb do st.k[i] = (cnt[i] or 0) / c.len end
end
M.macroSetWindow = macroSetWindow

-- Spawn the cars of macro cell i into the micro window (cell just entered the window).
local function spawnCell(ms, st, i, by, env, fresh)
  local cw = ms.cw
  local c = cw.cells
  local n = st.k[i] * c.len
  local whole = floor(n + 0.5)
  local lanes = c.lanes[i]
  local s0 = (i - 1) * c.len
  local vCell = st.v[i] or 25
  -- density cap next to the player: cars over the cap stay as invisible ghosts in the cell
  local capN = huge
  if config.t.densityCap and env and env.playerS and abs(s0 + c.len / 2 - env.playerS) < config.v.densityCapZone_m + c.len then
    capN = floor(config.v.densityCap_vkl * c.len / 1000 * lanes)
  end
  local spawnN = min(whole, capN)
  if whole > spawnN then ms.stats.capped = ms.stats.capped + whole - spawnN end
  local perLane = spawnN / lanes
  local placed = 0
  for l = 0, lanes - 1 do
    local nl = floor(perLane + (l < spawnN - floor(perLane) * lanes and 1 or 0))
    for k = 1, nl do
      local s = s0 + (k - 0.5 + (ms.r() - 0.5) * 0.6) * c.len / max(nl, 1)
      -- after the first load (main.lua, env.noSpawnNear): nothing appears near the camera; the car stays a ghost
      -- in its cell and the traffic around drives into the gap (owner 2026-12-03: "it should ease in")
      -- only in a window that opens (fresh): cells entering at the edge of a moving window spawn as before
      if fresh and env and env.noSpawnNear and env.noSpawnNear(cw, s) then
        ms.stats.eased = (ms.stats.eased or 0) + 1
        ms.eased[i] = (ms.eased[i] or 0) + 1
      else
        local d = tryInsert(ms, l, s, vCell, true, by)
        if d then placed = placed + 1 end
      end
    end
  end
  -- cars over the cap, cars that did not fit and the fractional rest stay as ghosts (conservation)
  ms.ghost[i] = n - placed
  ms.stats.spawned = ms.stats.spawned + placed
end

-- Cars that crossed the window edges since the last macro step are booked into the neighbour cells now (before
-- the window moves, since the macro step would otherwise apply them to the wrong cells).
function M.settleFlux(ms, st)
  local c = ms.cw.cells
  if ms.wa and ms.wa > 1 and (st.inflowToWindow or 0) ~= 0 then
    st.k[ms.wa - 1] = max(0, st.k[ms.wa - 1] - st.inflowToWindow / c.len)
  end
  if ms.wb and ms.wb < c.n and (st.outflowFromWindow or 0) ~= 0 then
    st.k[ms.wb + 1] = st.k[ms.wb + 1] + st.outflowFromWindow / c.len
  end
  st.inflowToWindow, st.outflowFromWindow = 0, 0
end

-- Move the window so it covers [sCenter - behind, sCenter + ahead], snapped to whole macro cells.
function M.setWindow(ms, st, sCenter, ahead, behind, _by, env)
  local cw = ms.cw
  local c = cw.cells
  local L = cw.line.length
  local wa = max(1, floor(max(0, sCenter - behind) / c.len) + 1)
  local wb = min(c.n, floor(min(L, sCenter + ahead) / c.len) + 1)
  if wa == ms.wa and wb == ms.wb then return false end
  local oa, ob = ms.wa, ms.wb
  -- leaving cells: their cars become macro density (k already equals the micro count, see setWindowDensity)
  if oa then
    local keep = {}
    for _, car in ipairs(ms.cars) do
      local i = cellOf(cw, car.s)
      if car.pinned or (i >= wa and i <= wb) then keep[#keep + 1] = car
      else
        ms.stats.returned = ms.stats.returned + 1
        if env and env.onRemove then env.onRemove(car, 'window') end
      end
    end
    ms.cars = keep
    for i = oa, ob do if i < wa or i > wb then ms.ghost[i], ms.eased[i] = nil, nil end end
  end
  -- the entry queue: a window at the corridor start holds real queued cars in pendingIn
  if st then
    M.settleFlux(ms, st)
    if oa and oa <= 1 and wa > 1 then st.upQ = st.upQ + st.pendingIn; st.pendingIn = 0
    elseif (not oa or oa > 1) and wa <= 1 then st.pendingIn = 0 end
  end
  ms.wa, ms.wb = wa, wb
  ms.sA, ms.sB = (wa - 1) * c.len, wb * c.len
  local by = M.sortLanes(ms)
  if st then
    for i = wa, wb do
      if not oa or i < oa or i > ob then spawnCell(ms, st, i, by, env, not oa) end
    end
    macroSetWindow(ms, st)
  end
  return true
end


-- ------------------------------------------------------------------ step
-- env: { playerS, player (pinned car or nil), canSpawnAt(cw, s, lane), onRemove(car, why) }
function M.step(ms, st, dt, env)
  local v = config.v
  local cw = ms.cw
  ms.t = ms.t + dt
  local by = M.sortLanes(ms)
  insertArrivals(ms, st, by, env)
  -- eased cars (spawnCell) come back twice a second each where their spot is no longer near or in view
  if next(ms.eased) and ((ms.t % 0.5) < dt) then
    for i, n in pairs(ms.eased) do
      if n >= 1 and (ms.ghost[i] or 0) >= 1 then
        local c = cw.cells
        local s = (i - 1 + ms.r()) * c.len
        local lane = floor(ms.r() * c.lanes[i])
        if not (env and env.noSpawnNear and env.noSpawnNear(cw, s)) and tryInsert(ms, lane, s, st and st.v[i] or 25, true, by) then
          ms.eased[i], ms.ghost[i] = n - 1, ms.ghost[i] - 1
          ms.stats.spawned = ms.stats.spawned + 1
        end
      else
        ms.eased[i] = nil
      end
    end
  end
  by = M.sortLanes(ms)
  -- lane-change decisions (each driver about once per second; urgent ones every step)
  for _, d in ipairs(ms.cars) do
    d.lcCool = d.lcCool - dt
    if not d.pinned then
      d.wantsMerge = 0
      if d.lane >= 0 then
        local b = blockAhead(ms, d.lane, d.s, v.zipperRange_m)
        local le = laneEndAhead(ms, d.lane, d.s, v.zipperRange_m)
        local x0 = b and b.s0 or le
        if x0 then d.wantsMerge = max(0.05, min(1, 1 - (x0 - d.s) / v.zipperRange_m)) end
      end
      local ex = d.exitJ and cw.ramps[d.exitJ]
      local urgentExit = ex and d.lane >= 0 and ex.s - d.s < 600 and ex.s > d.s
      if d.lane == -1 or d.wantsMerge > 0 or urgentExit or ((ms.t + d.lcPhase) % 1) < dt then
        if mobil(ms, d, by) then by = M.sortLanes(ms) end
      end
    end
  end
  -- accelerations
  -- the macro road past the window's end: its speed when it is slow (the queue the window runs into)
  ms.edgeV = nil
  if st and ms.wb and ms.wb < cw.cells.n then
    local j = ms.wb + 1
    if st.v[j] < v.edgeSlow * cw.cells.vf[j] then ms.edgeV = st.v[j] end
  end
  -- accelerations, applied after the reaction delay (traffic-lab sim.js: a queue of commands per driver). A hard
  -- brake (< -3 m/s^2) goes through at once: humans brake by reflex, and the delay must not cause a crash.
  local noise = v.noise_ms2
  local nDelay = floor(v.reaction_s / dt + 0.5)
  for _, d in ipairs(ms.cars) do
    if not d.pinned then
      local a = accIn(ms, d, d.lane, d.s, d.v, by, true) + noise * ms.r.normal() * sqrt(0.2 / dt)
      local cmd = a
      if nDelay > 0 then
        local q = d.accQ
        if not q then q = {}; d.accQ = q end
        q[#q + 1] = a
        if #q > nDelay then cmd = table.remove(q, 1) end
        if a < -3 and cmd > a then cmd = a end
      end
      d.accCmd = cmd
    end
  end
  -- integrate
  local keep = {}
  local lcDur = v.laneChangeDur_s
  for _, d in ipairs(ms.cars) do
    local remove
    if not d.pinned then
      M.advance(d)
      local vn = max(0, d.v + d.accCmd * dt)
      d.s = d.s + (d.v + vn) / 2 * dt
      d.acc, d.v = d.accCmd, vn
      -- lateral: lane-change profile (smoothstep over lcDur), otherwise ease to the lane centre (lane drops)
      local target = M.laneLat(cw, d.lane, d.s)
      if d.lcT then
        d.lcT = d.lcT + dt / lcDur
        if d.lcT >= 1 then d.lcT = nil; d.lat = target
        else
          local u = d.lcT
          local w = u * u * (3 - 2 * u)
          d.lat = d.lcFrom + (target - d.lcFrom) * w
        end
      else
        d.lat = d.lat + (target - d.lat) * min(1, dt / 1.5)
      end
      -- leaving: off-ramp done, past the window end, or past the corridor end
      if d.lane == -1 then
        local r = rampZone(cw, d.s)
        local ex = d.exitJ and cw.ramps[d.exitJ]
        if ex and d.s > ex.s + 30 then remove = 'exit' end
        if not r and not remove then
          -- an on-ramp car that ran out of lane: force it in (it waited at the end; conservation first)
          d.lane = 0; d.lcFrom = d.lat; d.lcT = 0; d.wantsIn = nil
          ms.stats.forcedMerge = ms.stats.forcedMerge + 1
        end
      elseif d.wantsIn then d.wantsIn = nil end
      if not remove and ms.sB and d.s >= ms.sB then remove = 'window' end
    end
    -- pinned cars: the engine wrote s, v, lat this frame (micro.pin). A real car that ran ahead of the window
    -- stays tracked; the tier logic demotes it.
    if remove then
      if remove == 'exit' then
        ms.stats.exited = ms.stats.exited + 1
        if st then st.served.offs = st.served.offs + 1; st.totalOut = st.totalOut + 1 end
      else
        ms.stats.leftWindow = ms.stats.leftWindow + 1
        if st then
          if ms.wb and ms.wb < cw.cells.n then st.outflowFromWindow = (st.outflowFromWindow or 0) + 1
          else st.totalOut = st.totalOut + 1 end
        end
      end
      if env and env.onRemove then env.onRemove(d, remove) end
    else
      keep[#keep + 1] = d
    end
  end
  ms.cars = keep
  M.separate(ms)
  if st and ms.wa then macroSetWindow(ms, st) end
end

-- A model car must never sit inside a pinned car (the player or a real car): real cars choose their own lane, and
-- one that moved over could end up on top of a model car. That car then could not be promoted without a crash, and
-- the player could drive into it. Push the model car out along the lane to the nearer free side.
function M.separate(ms)
  local by = M.sortLanes(ms)
  local n = 0
  for lane, arr in pairs(by) do
    for i, d in ipairs(arr) do
      if d.pinned then
        local front, back = d.s, d.s - d.len
        for j = i - 1, 1, -1 do                         -- neighbours behind in the lane
          local o = arr[j]
          if o.pinned then break end
          if o.s - o.len < front + 1 and o.s > back - 1 then
            if o.s - o.len / 2 >= d.s - d.len / 2 then o.s = front + o.len + 1.5 else o.s = back - 1.5 end
            o.sPrev, o.kPrev = o.s, nil; n = n + 1
          else break end
        end
        for j = i + 1, #arr do                          -- neighbours ahead
          local o = arr[j]
          if o.pinned then break end
          if o.s - o.len < front + 1 and o.s > back - 1 then
            if o.s - o.len / 2 >= d.s - d.len / 2 then o.s = front + o.len + 1.5 else o.s = back - 1.5 end
            o.sPrev, o.kPrev = o.s, nil; n = n + 1
          else break end
        end
      end
    end
  end
  ms.stats.separated = (ms.stats.separated or 0) + n
  return n
end

-- Pinned car update from the engine (player / real car): world position projected onto the carriageway.
function M.pin(ms, d, s, lat, vAlong, acc)
  -- a soft body blown apart by physics (2026-12-03 I-5 drive) gave NaN: s NaN then broke the model and the ground
  -- lookups ("table index is NaN"). Keep the last good values instead.
  if s ~= s or lat ~= lat or vAlong ~= vAlong or math.abs(vAlong) > 200 then return end
  -- the real time between pins (tiers.worldReach: a soft body's lateral rate); a second pin in the same frame keeps
  -- the previous ones (contrarian on the round 3 code #8)
  local wm = package.loaded['hwTraffic/world']
  local t = wm and wm.now and wm.now()
  if not (t and d.pinT and t == d.pinT) then
    d.sPrev, d.latPrev = d.s, d.lat
    if t and d.pinT and t > d.pinT then d.latDt = t - d.pinT end
    d.pinT = t
  end
  d.s, d.lat, d.v, d.acc = s, lat, max(0, vAlong), acc or 0
  -- nearest lane from the lateral offset
  local n = lanesAt(ms.cw, s)
  local ns = lanesSmooth(ms.cw, s)
  local w = config.v.laneWidth_m
  local u = (ns - 1) / 2 - lat / w                 -- lane position in lane widths
  local lane = floor(u + 0.5)
  -- hysteresis: keep the current lane until the car is 0.35 lane widths past the boundary (a car on a lane line
  -- flipped lanes every frame, and the cars around it re-planned each time)
  if d.lane and d.lane >= 0 and d.lane < n and lane ~= d.lane and math.abs(u - d.lane) < 0.85 then lane = d.lane end
  -- 0.9.3 (owner: stutter driving fast on the shoulder beside stop-and-go traffic): a car past the outer line by more
  -- than SHOULDER_U lane widths is on the shoulder, not in a lane. It was clamped into the edge lane as a car there:
  -- the queue braked behind it, separate() pushed every car it passed along the lane, and the bubble took two lanes
  -- of it (about 10 soft-body swaps a second). A shoulder car is now kept out of the lanes (sortLanes): nobody follows
  -- it, nothing is pushed, and the bubble takes only cars it really comes near (tiers.inBubble).
  local off = lane < 0 and not rampZone(ms.cw, s)
  d.shoulder = d.offRoad or (off and u < -0.5 - M.SHOULDER_U) or (lane >= n and u > n - 0.5 + M.SHOULDER_U) or nil
  d.u, d.nLanes = u, n
  if lane < 0 then lane = off and 0 or -1 end
  if lane >= n then lane = n - 1 end
  d.lane = lane
end
M.SHOULDER_U = 0.3

-- add / remove a pinned car (player or real) to this carriageway's model
function M.addPinned(ms, d)
  d.cwId = ms.cw.id
  for _, c in ipairs(ms.cars) do if c == d then return end end
  ms.cars[#ms.cars + 1] = d
end
function M.removeCar(ms, d)
  for i, c in ipairs(ms.cars) do if c == d then table.remove(ms.cars, i); return true end end
  return false
end

-- render pose at interpolation alpha (0 = last step, 1 = now): x, y, z, dx, dy (heading includes lane-change yaw)
-- of the car's CENTRE (model s is the front bumper).
-- A model step begins: this step's end becomes the previous one, and the lateral rate of the step just done is kept
-- (pose blends from it, so the heading has no step every 0.2 s: contrarian review 2, 2026-12-04)
function M.advance(d)
  local ds = d.s - d.sPrev
  -- (standing still: no lateral rate to carry on, contrarian on the round 2 code #6)
  d.kPrev = ds > 0.05 and (d.lat - d.latPrev) / ds or 0
  d.sPrev, d.latPrev = d.s, d.lat
end

function M.pose(ms, d, alpha)
  alpha = alpha or 1
  local s = d.sPrev + (d.s - d.sPrev) * alpha - d.len / 2
  local lat = d.latPrev + (d.lat - d.latPrev) * alpha
  local cw = ms.cw
  local a, b = lanefix.mapAB(cw, s)
  local x, y, z, dx, dy = geo.sample(cw.line, s, a + b * lat)
  -- yaw from the drawn lateral slope: the model's lateral rate d(lat)/ds, blended from the last step's to this one's
  -- by alpha, scaled by the lane map, plus the lane map's own slope where it changes along the road (contrarian
  -- review 2 #6: the 5 Hz rate alone snapped every step, and cars crabbed where the map moves)
  local ds = d.s - d.sPrev
  local k = 0
  if ds > 0.05 then
    local kNow = (d.lat - d.latPrev) / ds
    local kPrev = d.kPrev or kNow
    k = kPrev + (kNow - kPrev) * alpha
  end
  local aP, bP = lanefix.mapAB(cw, s + 1)
  local aM, bM = lanefix.mapAB(cw, s - 1)
  k = b * k + (aP - aM) / 2 + lat * (bP - bM) / 2
  if k ~= 0 then
    -- rotate (dx, dy) toward the right (dy, -dx) by atan(k)
    local cs, sn = 1 / sqrt(1 + k * k), k / sqrt(1 + k * k)
    dx, dy = dx * cs + dy * sn, dy * cs - dx * sn
  end
  return x, y, z, dx, dy, s, lat
end

-- scenario helpers
function M.addBlock(ms, lane, s0, s1) ms.blocks[#ms.blocks + 1] = { lane = lane, s0 = s0, s1 = s1 } end
function M.clearBlocks(ms) ms.blocks = {} end

-- a slow car (scenario): placed at s in lane, holding speedKmh
function M.spawnSlow(ms, lane, s, speedKmh)
  local by = M.sortLanes(ms)
  local d = cars.newCar(ms.r, false)
  d.slowV = speedKmh / 3.6
  local lead, foll = neigh(by[lane], s, nil)
  if lead and lead.s - lead.len - s < 4 then s = lead.s - lead.len - 4 end
  if foll and s - d.len - foll.s < 4 then s = foll.s + d.len + 4 end
  d.s, d.sPrev, d.lane, d.v = s, s, lane, d.slowV; d.kPrev = nil
  d.lat = M.laneLat(ms.cw, lane, s); d.latPrev = d.lat
  d.cwId = ms.cw.id
  ms.cars[#ms.cars + 1] = d
  return d
end

-- conservation: cars in the window (not counting pinned non-real cars) + ghosts
function M.count(ms)
  local n = 0
  for _, c in ipairs(ms.cars) do if not c.pinned or c.tier == 'real' then n = n + 1 end end
  for _, g in pairs(ms.ghost) do n = n + g end
  return n
end

return M
