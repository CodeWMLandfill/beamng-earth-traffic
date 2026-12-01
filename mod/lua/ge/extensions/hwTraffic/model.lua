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
  for k, id in ipairs(cor.order) do
    local cw = cor.cways[id]
    W.mac[id] = macro.newState(cw, (opts.seed or 7) * 31 + k)
    W.mic[id] = micro.new(cw, (opts.seed or 7) * 131 + k)
  end
  return W
end

function M.hour(W) return (W.hour0 + W.t / 3600) % 24 end

-- demand table for macro.step at a given hour
function M.demand(W, cw, hour)
  local entry, tier = corridor.entryFlow(cw, hour, W.dayType, config.t.forceDataTier)
  local ramps = {}
  for j, r in ipairs(cw.ramps) do
    if r.kind == 'on' then ramps[j] = corridor.rampFlow(cw, r, hour, W.dayType, entry)
    else r.splitNow = corridor.offSplit(r) end
  end
  return { entry = entry, ramps = ramps, tier = tier }
end

-- Fast-forward the macro model so the road is not empty at the start (warmStart_h of model time before now).
-- fresh: start from an empty road (a jump in time), else continue from the current state
function M.warmStart(W, hours, fresh)
  hours = hours or config.v.warmStart_h
  local hNow = M.hour(W)
  for _, id in ipairs(W.cor.order) do
    local cw = W.cor.cways[id]
    if fresh then macro.empty(W.mac[id]) end
    macro.warmStart(W.mac[id], hNow, hours, function(h) return M.demand(W, cw, h % 24) end, config.v.macroStep_s)
  end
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
  ms.ghost = {}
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
        macro.step(W.mac[id], v.macroStep_s, M.demand(W, cw, h))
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
          local ahead = opp and v.opposingWindow_m or v.window_m
          local behind = opp and v.opposingWindow_m or v.windowBehind_m
          micro.setWindow(ms, st, sc, ahead, behind, nil,
            { playerS = env.playerS and env.playerS[id], onRemove = env.onRemove, canSpawnAt = env.canSpawnAt })
          micro.step(ms, st, mdt, { playerS = env.playerS and env.playerS[id], onRemove = env.onRemove,
            canSpawnAt = env.canSpawnAt })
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
