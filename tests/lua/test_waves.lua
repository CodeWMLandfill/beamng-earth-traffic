-- Stop-and-go waves: the micro model (the full traffic-lab sim: IDM + MOBIL with NGSIM drivers, reaction delay and
-- noise) turns a queue behind an on-ramp merge into waves that run upstream at about NGSIM's speed (US-101: 21 km/h,
-- traffic-lab sim 22.7). The reaction delay is what makes them: without it the queue is one steady crawl.
local S = {}

local function run(reaction, seed)
  local config = require('hwTraffic/config')
  local model = require('hwTraffic/model')
  local corridor = require('hwTraffic/corridor')
  local v = config.v
  local saved = { v.reaction_s, v.window_m, v.windowBehind_m }
  v.reaction_s, v.window_m, v.windowBehind_m = reaction, 1700, 1700
  local cw = corridor.buildCarriageway({ id = 'A', points = { { 0, 0, 0 }, { 3200, 0, 0 } }, lanes = 3, speed_kmh = 104,
    ramps = { { s_m = 2300, kind = 'on', lanes = 1, length_m = 300 } } })
  local cor = corridor.new('w', 'test'); corridor.add(cor, cw)
  local W = model.new(cor, { hour = 8, seed = seed })
  local stepDemand = model.stepDemand
  model.stepDemand = function(_, cw2)
    local d = { entry = 6000 / 3600, ramps = {}, tier = 4 }
    for j, r in ipairs(cw2.ramps) do if r.kind == 'on' then d.ramps[j] = 700 / 3600 end end
    return d
  end
  local det = { 400, 800, 1200, 1600 }
  local acc, series = {}, {}
  for i = 1, #det do acc[i] = { n = 0, inv = 0 }; series[i] = {} end
  local prev = setmetatable({}, { __mode = 'k' })
  local ms = W.mic.A
  for step = 1, 1800 * 5 do
    model.update(W, 0.2, { centre = { A = 1600 }, playerS = {} })
    for _, c in ipairs(ms.cars) do
      local p = prev[c]
      if p and c.lane >= 0 then
        for i, x in ipairs(det) do
          if p < x and c.s >= x then acc[i].n = acc[i].n + 1; acc[i].inv = acc[i].inv + 1 / math.max(c.v, 0.5) end
        end
      end
      prev[c] = c.s
    end
    if step % 50 == 0 and step > 600 * 5 then
      for i = 1, #det do
        local a = acc[i]
        series[i][#series[i] + 1] = a.n > 0 and a.n / a.inv * 3.6 or 100
        a.n, a.inv = 0, 0
      end
    elseif step % 50 == 0 then
      for i = 1, #det do acc[i].n, acc[i].inv = 0, 0 end
    end
  end
  model.stepDemand = stepDemand
  v.reaction_s, v.window_m, v.windowBehind_m = saved[1], saved[2], saved[3]
  return det, series
end

-- wave speed (km/h, negative = upstream) from the lag of the best cross-correlation of 10 s speed series
local function waveSpeed(det, series)
  local out = {}
  local function stats(a)
    local m, s = 0, 0
    for _, x in ipairs(a) do m = m + x end
    m = m / #a
    for _, x in ipairs(a) do s = s + (x - m) ^ 2 end
    return m, math.sqrt(s / #a) + 1e-9
  end
  for i = 1, #det do
    for j = i + 1, #det do
      local A, B = series[j], series[i]
      local ma, sa = stats(A)
      local mb, sb = stats(B)
      local best, bl = -2, 0
      for L = 1, 40 do
        local c, n = 0, 0
        for k = 1, #A - L do c, n = c + (A[k] - ma) * (B[k + L] - mb), n + 1 end
        c = c / n / sa / sb
        if c > best then best, bl = c, L end
      end
      if best > 0.4 then out[#out + 1] = -(det[j] - det[i]) / (bl * 10) * 3.6 end
    end
  end
  table.sort(out)
  return out[math.floor(#out / 2) + 1], #out
end

local function p10(series)
  local all = {}
  for _, s in ipairs(series) do for _, x in ipairs(s) do all[#all + 1] = x end end
  table.sort(all)
  return all[math.floor(#all * 0.1) + 1], all[math.floor(#all * 0.9) + 1]
end

function S.queue_behind_a_merge_runs_in_waves()
  local det, series = run(0.7, 11)
  local w, n = waveSpeed(det, series)
  local lo, hi = p10(series)
  print(string.format('      waves: %s km/h (%d pairs), speed p10 %.0f p90 %.0f km/h', tostring(w and math.floor(w + 0.5)), n, lo, hi))
  T.ok(w and w < -14 and w > -32, 'waves run upstream at 14-32 km/h (NGSIM 21): ' .. tostring(w))
  T.ok(lo < 30, 'stop-and-go: slow phases under 30 km/h (p10 ' .. lo .. ')')
  T.ok(hi - lo > 20, 'and go phases well above them (p90 ' .. hi .. ')')
end

-- a queue in the macro road just past the micro window: the window's cars slow into it instead of driving off at
-- full speed (they used to: nothing told them about the macro road ahead)
function S.window_runs_into_a_macro_queue()
  local config = require('hwTraffic/config')
  local model = require('hwTraffic/model')
  local corridor = require('hwTraffic/corridor')
  local cw = corridor.buildCarriageway({ id = 'A', points = { { 0, 0, 0 }, { 4000, 0, 0 } }, lanes = 3, speed_kmh = 104 })
  for i = 14, 15 do cw.cells.bneck[i] = 0.45 end                 -- 2.6-3.0 km: a hard bottleneck in the macro road
  local cor = corridor.new('w', 'test'); corridor.add(cor, cw)
  local W = model.new(cor, { hour = 8, seed = 3 })
  local stepDemand = model.stepDemand
  model.stepDemand = function() return { entry = 4800 / 3600, ramps = {}, tier = 4 } end
  local ms, st = W.mic.A, W.mac.A
  local sumV, n, edge = 0, 0, 0
  for step = 1, 1500 * 5 do
    model.update(W, 0.2, { centre = { A = 1200 }, playerS = {} })
    if step > 1200 * 5 then
      if ms.edgeV then edge = edge + 1 end
      for _, c in ipairs(ms.cars) do if c.s > ms.sB - 200 and c.lane >= 0 then sumV, n = sumV + c.v, n + 1 end end
    end
  end
  model.stepDemand = stepDemand
  local vFront = sumV / math.max(n, 1) * 3.6
  print(string.format('      window front %.0f km/h, macro past it %.0f km/h', vFront, st.v[ms.wb + 1] * 3.6))
  T.ok(edge > 0, 'the macro road past the window is slow')
  T.ok(vFront < 60, 'cars at the window front drive at queue speed: ' .. vFront)
  T.near(model.balance(W, 'A'), 0, 3, 'balance')
end

return S
