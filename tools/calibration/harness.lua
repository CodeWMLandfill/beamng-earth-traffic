config = require('hwTraffic/config')
corridor = require('hwTraffic/corridor')
macro = require('hwTraffic/macro')
model = require('hwTraffic/model')
H = {}
-- A typical urban freeway carriageway: len km, lanes, an on/off ramp pair every `gap` m (on after off), a lane drop
-- optional; directional daily volume per lane; profile = 24 shares or nil (default)
function H.corridor(o)
  o = o or {}
  local len = (o.km or 20) * 1000
  local ramps = {}
  local gap = o.gap or 2000
  local s = 1200
  while s < len - 600 do
    ramps[#ramps+1] = { s_m = s, kind = 'off', lanes = 1, split = o.split or 0.08 }
    ramps[#ramps+1] = { s_m = s + 400, kind = 'on', lanes = 1, share = o.share or 0.08 }
    s = s + gap
  end
  local spec = { id = 'a', points = {{0,0,0},{len,0,0}}, lanes = o.lanes or 3, speed_kmh = o.speed or 105, ramps = ramps,
    demand = { tier = 3, tiers = { ['3'] = { dirAadt = (o.lanes or 3) * (o.dailyPerLane or 22000), profile = o.profile } } },
    bottlenecks = o.bnecks }
  local cw = corridor.buildCarriageway(spec)
  local cor = corridor.new('test','test'); corridor.add(cor, cw)
  return cor
end
local function snap(W)
  local st = W.mac.a
  local c = st.cw.cells
  local veh, slow, vs = 0, 0, {}
  for i = 1, st.n do veh = veh + st.k[i] * c.len; local v = st.v[i] * 3.6; vs[i] = v; if v < 72 then slow = slow + 1 end end
  local rq = 0; for j = 1, #st.rampQ do rq = rq + st.rampQ[j] end
  return { veh = veh, slow = slow, upQ = st.upQ, rampQ = rq, v = vs, n = st.n }
end
H.snap = snap
-- run from `startHour` for `hours`, sampling every `every` h; returns list of snaps
function H.run(cor, startHour, hours, every, dayType, seed)
  local W = model.new(cor, { hour = startHour, dayType = dayType or 'weekday', seed = seed or 7 })
  local out, dt, nextT = {}, config.v.macroStep_s, 0
  local steps = math.floor(hours * 3600 / dt + 0.5)
  for s = 0, steps do
    if s * dt >= nextT - 1e-9 then out[#out+1] = snap(W); out[#out].h = (startHour + s*dt/3600); nextT = nextT + every * 3600 end
    if s < steps then
      local h = model.hour(W)
      macro.step(W.mac.a, dt, model.stepDemand(W, cor.cways.a, h))
      W.t = W.t + dt
    end
  end
  return out
end
-- warm start as the mod does it, then snapshot
function H.warm(cor, hourNow, warmH, dayType, seed)
  local W = model.new(cor, { hour = hourNow, dayType = dayType or 'weekday', seed = seed or 7 })
  local t0 = os.clock()
  model.warmStart(W, warmH, true)
  local ms = (os.clock() - t0) * 1000
  local s = snap(W); s.ms = ms
  return s
end
-- one weekday after a warm day: per 5-min sample, a string of per-cell flags ('1' = slower than 72 km/h)
function H.day(cor, seed, dayType)
  local W = model.new(cor, { hour = 0, dayType = dayType or 'weekday', seed = seed })
  local dt = config.v.macroStep_s
  local st = W.mac.a
  local per = math.floor(300 / dt + 0.5)
  local out = {}
  for s = 1, math.floor(48 * 3600 / dt + 0.5) do
    macro.step(st, dt, model.stepDemand(W, cor.cways.a, model.hour(W)))
    W.t = W.t + dt
    if s > 24 * 3600 / dt and s % per == 0 then
      local f = {}
      for i = 1, st.n do f[i] = (st.v[i] * 3.6 < 72) and '1' or '0' end
      out[#out + 1] = table.concat(f)
    end
  end
  return out
end
-- reference: run from 00:00 the day before; returns snaps at each `every` hour on day 2
function H.ref(cor, seed, every)
  return H.run(cor, 0, 48, every, 'weekday', seed)
end
-- warm-up from an empty road for warmH hours before hourNow, with the macro step dt
function H.warmRun(cor, hourNow, warmH, seed, dtw)
  local W = model.new(cor, { hour = hourNow, dayType = 'weekday', seed = seed })
  local st = W.mac.a
  local dt = dtw or config.v.macroStep_s
  local steps = math.floor(warmH * 3600 / dt + 0.5)
  local h0 = hourNow - warmH
  local t0 = os.clock()
  for s = 1, steps do macro.step(st, dt, model.stepDemand(W, cor.cways.a, (h0 + s * dt / 3600) % 24)) end
  local sn = snap(W); sn.ms = (os.clock() - t0) * 1000
  return sn
end
-- density (veh/km/lane), flow (veh/h/lane) and speed (km/h) of every slow cell, sampled every 5 min on day 2
function H.queueStates(cor, seed)
  local W = model.new(cor, { hour = 0, dayType = 'weekday', seed = seed })
  local dt = config.v.macroStep_s
  local st = W.mac.a
  local c = st.cw.cells
  local per = math.floor(300 / dt + 0.5)
  local ks, qs, vs = {}, {}, {}
  for s = 1, math.floor(48 * 3600 / dt + 0.5) do
    macro.step(st, dt, model.stepDemand(W, cor.cways.a, model.hour(W)))
    W.t = W.t + dt
    if s > 24 * 3600 / dt and s % per == 0 then
      for i = 1, st.n do
        local v = st.v[i] * 3.6
        if v < 72 then ks[#ks+1] = st.k[i] * 1000 / c.lanes[i]; vs[#vs+1] = v; qs[#qs+1] = st.q[i] * 3600 / c.lanes[i] end
      end
    end
  end
  return ks, qs, vs
end
function H.warmModel(cor, hourNow, seed)
  local W = model.new(cor, { hour = hourNow, dayType = 'weekday', seed = seed })
  local t0 = os.clock()
  model.warmStart(W, nil, true)
  local sn = snap(W); sn.ms = (os.clock() - t0) * 1000
  return sn
end
