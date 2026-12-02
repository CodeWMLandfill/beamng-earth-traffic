-- Macro model (CTM): golden trace against the dashboard's runCTM, conservation, ramps, the micro window edges.
local config = require('hwTraffic/config')
local corridor = require('hwTraffic/corridor')
local macro = require('hwTraffic/macro')
local json = require('json')

local S = {}
local savedQ

local function goldenSetup(g)
  local cfg = g.cfg
  config.v.cell_m = cfg.dx * 1000
  local L = cfg.lengthKm * 1000
  local cw = corridor.buildCarriageway({ id = 'g', points = { { 0, 0, 0 }, { L, 0, 0 } }, lanes = cfg.lanes,
    speed_kmh = cfg.vf, ramps = { { s_m = math.floor(cfg.rampAt / cfg.dx + 0.5) * cfg.dx * 1000 + 1, kind = 'on', lanes = 1 } } })
  local c = cw.cells
  for i = 1, c.n do
    c.lanes[i] = ((i - 1) * cfg.dx >= cfg.bottleneckAt) and cfg.bottleneckLanes or cfg.lanes
    c.vf[i] = cfg.vf / 3.6
    c.cap[i] = cfg.cap / 3600
    c.w[i] = cfg.w / 3.6
    c.bneck[i] = 1
  end
  config.v.capacityDrop = cfg.capDrop
  savedQ = config.v.entryQueueMax_m
  config.v.entryQueueMax_m = 1e9          -- the dashboard's runCTM keeps the whole entry queue
  config.v.congestedBranch = 'triangle'   -- ... and a closed triangular diagram
  local st = macro.newState(cw, 1)
  for i = 1, st.n do st.dayCap[i] = 1 end
  return cw, st
end

function S.golden_runCTM()
  local g = json.decode(T.readFile(HW_ROOT .. '/tests/golden/ctm_default.json'))
  local cfg = g.cfg
  local cw, st = goldenSetup(g)
  T.eq(st.n, g.n, 'cell count')
  T.eq(cw.ramps[1].cell, math.floor(cfg.rampAt / cfg.dx + 0.5) + 1, 'ramp cell')
  local dt = g.dt
  local steps = math.floor(cfg.hours * 3600 / dt + 0.5)
  local nextS, sample, worst, worstAt = 0, 0, 0, ''
  for s = 0, steps - 1 do
    local th = s * dt / 3600
    local slot = math.min(287, math.floor(th * 12) % 288)
    local prof = 0.3 + 0.7 * math.exp(-((slot / 12 - 8) / 1.5) ^ 2)
    local dem = cfg.demandPeak * prof
    macro.step(st, dt, { entry = dem / 3600, ramps = { dem * cfg.rampShare / 3600 } })
    if s * dt >= nextS then
      nextS = nextS + cfg.sampleMin * 60
      sample = sample + 1
      local row = g.speed[sample]
      for i = 1, st.n do
        -- the same speed definition as runCTM (the model's own st.v clamps at 0.5 m/s for drawing)
        local vk = st.k[i] > 1e-6 and math.min(cfg.vf, st._fl[i + 1] / st.k[i] * 3.6) or cfg.vf
        local e = math.abs(vk - row[i])
        if e > worst then worst, worstAt = e, string.format('sample %d (%.2f h) cell %d: lua %.1f js %d', sample, th, i, vk, row[i]) end
      end
      local qd = math.abs(st.upQ + st.rampQ[1] - g.queueVeh[sample])
      T.ok(qd < 1.0, string.format('queue at sample %d: lua %.2f js %.2f', sample, st.upQ + st.rampQ[1], g.queueVeh[sample]))
    end
  end
  T.eq(sample, #g.speed, 'samples')
  T.ok(worst <= 0.51, 'worst speed error ' .. worst .. ' at ' .. worstAt)
  config.v.cell_m = 200
  config.v.entryQueueMax_m = savedQ
  config.v.congestedBranch = 'measured'
end

function S.conservation_with_offramp()
  config.v.cell_m = 200
  local cw = T.straightCorridor(8000, 3, { { s_m = 2000, kind = 'on', lanes = 1 }, { s_m = 5000, kind = 'off', lanes = 1, split = 0.2 } })
  local st = macro.newState(cw, 3)
  for k = 1, 3600 do macro.step(st, 2, { entry = 1.6, ramps = { 0.3 } }) end
  local inside = macro.vehicles(st)
  T.near(st.totalIn, st.totalOut + inside, 1e-6 * st.totalIn + 1e-6, 'conservation')
  T.ok(st.served.offs > 0.15 * st.totalOut, 'off-ramp takes its split')
end

function S.queue_at_lane_drop()
  config.v.cell_m = 200
  local cw = T.straightCorridor(6000, 3, {}, { lanes = nil })
  local c = cw.cells
  for i = 16, c.n do c.lanes[i] = 2 end     -- lane drop at 3 km
  local st = macro.newState(cw, 3)
  for i = 1, st.n do st.dayCap[i] = 1 end
  for k = 1, 1800 do macro.step(st, 2, { entry = 3 * 2000 / 3600 }) end   -- demand > 2-lane capacity
  local _, vUp = macro.cellView(st, 12)
  local _, vFree = macro.cellView(st, 25)
  T.ok(vUp < 60, 'queue upstream of the drop: ' .. vUp)
  T.ok(vFree > 90, 'free flow downstream: ' .. vFree)
end

function S.window_edges_carry_micro_flux()
  config.v.cell_m = 200
  local cw = T.straightCorridor(6000, 3, {})
  local st = macro.newState(cw, 3)
  for k = 1, 300 do macro.step(st, 2, { entry = 1.2 }) end
  -- micro window over cells 10..15: the macro offers cars at cell 10 and receives the micro outflow at 16
  st.windowA, st.windowB = 10, 15
  local offered = 0
  for k = 1, 50 do
    st.inflowToWindow = math.floor(st.pendingIn)      -- micro accepts whole cars
    st.pendingIn = st.pendingIn - st.inflowToWindow
    offered = offered + st.inflowToWindow
    st.outflowFromWindow = 1
    macro.step(st, 2, { entry = 1.2 })
  end
  T.ok(offered > 30, 'macro offered cars to the window: ' .. offered)
  T.ok(st.pendingIn <= cw.cells.lanes[10] * 2 + 1e-9, 'offer is capped')
end

-- Capture feedback: after a jump in time the old jam carried over (SB backed up at 03:00). A fresh warm start
-- begins from an empty road, so the night demand gives a near-empty corridor, not the old queue.
function S.fresh_warm_start_drops_the_old_jam()
  config.v.cell_m = 200
  local cw = T.straightCorridor(6000, 3, {}, { lanes = nil })
  for i = 16, cw.cells.n do cw.cells.lanes[i] = 2 end      -- lane drop at 3 km
  local st = macro.newState(cw, 3)
  for _ = 1, 1800 do macro.step(st, 2, { entry = 3 * 2000 / 3600 }) end   -- a long queue
  local jam = macro.vehicles(st)
  local night = function() return { entry = 300 / 3600 } end
  local carried = macro.newState(cw, 3)
  for _ = 1, 1800 do macro.step(carried, 2, { entry = 3 * 2000 / 3600 }) end
  macro.warmStart(carried, 3, 0.25, night, 2)
  macro.empty(st)
  macro.warmStart(st, 3, 0.25, night, 2)
  local fresh = macro.vehicles(st)
  T.ok(fresh < macro.vehicles(carried) * 0.5 and fresh < jam * 0.2,
    string.format('fresh %.0f vehicles, carried over %.0f, jam %.0f', fresh, macro.vehicles(carried), jam))
end


-- 0.6.0 warm start: from the last 03:00, so an evening jam that began hours before the player arrived is there.
-- Reference: the same corridor run continuously from midnight the day before (demand noise off: deterministic).
function S.auto_warm_start_matches_a_full_day()
  local model = require('hwTraffic/model')
  config.v.cell_m = 200
  local saved = { config.v.demandPoisson, config.v.capFitTarget }
  config.v.demandPoisson, config.v.capFitTarget = false, 0
  local busy = { weekday = { .006, .004, .004, .005, .012, .035, .062, .072, .066, .052, .046, .046,
    .047, .048, .053, .062, .070, .073, .063, .045, .033, .025, .017, .010 } }
  local ramps = {}
  for s = 1200, 15000, 2500 do
    ramps[#ramps + 1] = { s_m = s, kind = 'off', lanes = 1, split = 0.08 }
    ramps[#ramps + 1] = { s_m = s + 400, kind = 'on', lanes = 1, share = 0.08 }
  end
  local cw = T.straightCorridor(16000, 3, ramps, { demand = { tier = 3, tiers = { ['3'] = { dirAadt = 3 * 27000, profile = busy } } } })
  local cor = corridor.new('t', 't'); corridor.add(cor, cw)
  local function slowAndVeh(st)
    local slow, veh = 0, 0
    for i = 1, st.n do veh = veh + st.k[i] * cw.cells.len; if st.v[i] * 3.6 < 72 then slow = slow + 1 end end
    return slow, veh
  end
  local hour = 18.5
  T.eq(model.warmHours(hour), 15.5, 'auto warm hours at 18:30')
  -- reference
  local R = model.new(cor, { hour = 0, seed = 5 })
  local steps = math.floor((24 + hour) * 3600 / 2 + 0.5)
  for k = 1, steps do macro.step(R.mac.test, 2, model.stepDemand(R, cw, (k * 2 / 3600) % 24)) end
  local rs, rv = slowAndVeh(R.mac.test)
  T.ok(rs >= 5, 'the reference has an evening jam: ' .. rs .. ' slow cells')
  -- the default (auto) warm start
  local A = model.new(cor, { hour = hour, seed = 5 })
  local wm = model.warmStart(A, nil, true)
  local as, av = slowAndVeh(A.mac.test)
  T.ok(math.abs(as - rs) <= 1 and math.abs(av - rv) < 0.05 * rv,
    string.format('auto warm (%.1f h): %d slow cells, %.0f veh; reference %d, %.0f', wm.hours, as, av, rs, rv))
  -- the old fixed 1.5 h misses it
  local F = model.new(cor, { hour = hour, seed = 5 })
  model.warmStart(F, 1.5, true)
  local fs = slowAndVeh(F.mac.test)
  print(string.format('      evening jam at 18:30: reference %d slow cells, auto warm %d (%.1f h, %.0f ms), fixed 1.5 h %d',
    rs, as, wm.hours, wm.ms, fs))
  config.v.demandPoisson, config.v.capFitTarget = saved[1], saved[2]
end

return S
