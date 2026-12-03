-- The all-US data (tools/build_us.py output on the synthetic fixture, tests/golden/us/) loads, a corridor is cut
-- round a point, its demand and ramp volumes come from the data, and the whole mod runs on it on the fake engine
-- with a stand-in BeamNG.Earth (the Data tab and the quality overlay included).
local json = require('json')

local S = {}
local DIR = HW_ROOT .. '/tests/golden/us/'
local LAT0, LAT1, LON = 47.50, 47.68, -122.30

local function reader(path)
  local f = io.open(path, 'r')
  if not f then return nil end
  local s = f:read('*a')
  f:close()
  return json.decode(s)
end

local function setup()
  local usdata = require('hwTraffic/usdata')
  usdata.DIRS = { DIR }
  usdata.init(reader)
  return usdata
end

function S.window_and_demand()
  local usdata = setup()
  local ok, n = usdata.available()
  T.ok(ok and n == 1, 'one state installed')
  local lat = LAT0 + (LAT1 - LAT0) * 0.3                 -- km 6 of I 5 northbound
  local ch, s, d = usdata.pick(lat, LON + 0.00001, 2)
  T.ok(ch, 'chain picked')
  T.eq(ch.ref, 'I 5', 'ref')
  T.eq(ch.direction, 'northbound', 'direction')
  T.near(s, 6000, 60, 's on the chain')
  T.ok(d < 5, 'distance ' .. d)
  T.ok(not usdata.pick(lat, LON, 180), 'heading south does not pick the northbound chain')
  local pack = assert(usdata.buildPack(lat, LON, 0, { ahead = 15000, behind = 5000, h = 10 }))
  T.eq(#pack.carriageways, 2, 'both carriageways')
  local side = usdata.buildPack(lat, LON, 270, { ahead = 15000, behind = 5000, h = 10 })
  T.ok(side and #side.carriageways == 2, 'car facing across the road still loads it')
  local A, B = pack.carriageways[1], pack.carriageways[2]
  T.eq(A.opposite, 'B', 'paired')
  T.near(A.chain.s0, 1000, 70, 'window start')
  T.near(A.chain.s1, A.chain.length, 1, 'window ends at the chain end')
  T.eq(#A.lanes, #A.points - 1, 'lanes per segment')
  T.eq(A.lanes[1], 4, 'four lanes to km 10')
  T.eq(A.lanes[#A.lanes], 3, 'then three')
  T.eq(A.points[1][3], 10, 'height')
  T.eq(A.demand.tier, 2, 'entry data: HPMS AADT')
  T.eq(A.demand.tiers['2'].dirAadt, 60000, 'entry daily volume this way')
  T.ok(A.demand.tiers['2'].profile, 'TMAS profile attached')
  T.ok(B.chain.s1 - B.chain.s0 > 15000, 'opposite window covers the same stretch: ' .. (B.chain.s1 - B.chain.s0))
  -- runs shifted into the window; the detector stretch at km 3-9 of the chain is at 2-8 km of the window
  local i = usdata.infoAtData(A.data, 5000 - 1000)
  T.eq(i.res, 'detector', 'TMAS station run')
  T.eq(i.grade, 'A', 'grade A')
  T.eq(usdata.score(i.res, i.profKind, i.year, 2026), 100, 'Lua score matches Python')
  T.eq(usdata.infoAtData(A.data, 12000 - 1000).dirAadt, 45000, 'second HPMS section')
  -- the I 90 merge at km 15: the daily volume steps from 45000 ... (no change there: default share)
  for _, r in ipairs(A.ramps) do T.ok(r.s_m >= 0 and r.s_m <= A.chain.s1 - A.chain.s0, 'ramp inside the window') end
end

function S.ramp_share_from_data()
  local usdata = setup()
  local spec = { ramps = { { s_m = 1000, kind = 'on' }, { s_m = 3000, kind = 'off' }, { s_m = 5000, kind = 'on' } },
    data = { runs = { { 0, 1000, 0 }, { 1000, 3000, 1 }, { 3000, 6000, 2 } },
      infos = { { dirAadt = 40000 }, { dirAadt = 50000 }, { dirAadt = 45000 } } } }
  usdata.rampShares(spec)
  T.near(spec.ramps[1].share, 10000 / 40000, 1e-6, 'on-ramp carries the increase')
  T.near(spec.ramps[2].split, 5000 / 50000, 1e-6, 'off-ramp takes the decrease')
  T.eq(spec.ramps[3].share, nil, 'no change: model default')
end

function S.model_runs_on_us_corridor()
  local usdata = setup()
  local corridor = require('hwTraffic/corridor')
  local geo = require('hwTraffic/geo')
  local model = require('hwTraffic/model')
  local pack = assert(usdata.buildPack(LAT0 + (LAT1 - LAT0) * 0.3, LON, 0, { ahead = 15000, behind = 5000 }))
  local cor = assert(corridor.fromPack(pack, function(lat, lon, h)
    local x, y = geo.llToLocal(lat, lon, LAT0, LON)
    return x, y, h
  end))
  local A = cor.cways.A
  T.ok(A.spec.data and #A.spec.data.runs > 2, 'runs reach the carriageway')
  local d = model.demand({ dayType = 'weekday' }, A, 8)
  local prof = pack.carriageways[1].demand.tiers['2'].profile.weekday
  T.near(d.entry * 3600, 60000 * corridor.profileAt(prof, 8, 1), 1, 'entry flow = AADT x TMAS share at 08:00')
  local info = usdata.infoAt(A, 100)
  T.eq(info.res, 'aadt', 'info at 100 m')
  local fromTier = usdata.infoFromDemand({ demand = { tier = 4 }, cells = { lanes = { 3 } } }, 2026)
  T.eq(fromTier.grade, 'E', 'road-graph corridor: grade E')
  local W = model.new(cor, { hour = 8 })
  model.warmStart(W, 1.0)
  for _ = 1, 200 do model.update(W, 0.2, { centre = { A = 5000 }, playerS = {} }) end
  T.ok(#W.mic.A.cars > 20, 'cars in the window: ' .. #W.mic.A.cars)
end

function S.main_loads_us_data_on_fake_engine()
  local E = require('engine_stub')
  local config = require('hwTraffic/config')
  local diag = require('hwTraffic/diag')
  local geo = require('hwTraffic/geo')
  local usdata = setup()
  local main = require('hwTraffic/main')
  local corridorLoad = require('hwTraffic/corridorLoad')
  for _, m in ipairs({ 'overlays', 'debugui', 'probes' }) do require('hwTraffic/' .. m) end
  -- corridorLoad's reader goes through world.readJson -> jsonReadFile: serve the golden files
  jsonReadFile = function(path) return reader(path) end
  corridorLoad.usReload()
  usdata.DIRS = { DIR }
  config.o.quality = true
  -- BeamNG.Earth stand-in: game x, y = metres east, north of (LAT0, LON); the player at x = 1.8 drives north
  local function toLL(x, y)
    local lat = LAT0 + math.deg(y / 6378137)
    return lat, LON + math.deg(x / (6378137 * math.cos(math.rad(LAT0))))
  end
  rawset(_G, 'beamngEarth_api', {
    version = function() return 1 end, ready = function() return true end,
    toGame = function(lat, lon, h) local x, y = geo.llToLocal(lat, lon, LAT0, LON); return x, y, (h or 0) end,
    pose = function()
      local p = E.player.pos
      local lat, lon = toLL(p.x, p.y)
      return { lat = lat, lon = lon, alt = p.z, heading = 0, camera = false }
    end,
  })
  main.onExtensionLoaded()
  E.player = E.newVehicle(vec3(1.8, 4000, 0.5), vec3(0, 1, 0), 30)
  for f = 1, 60 * 30 do
    E.frame = f
    E.player.pos = E.player.pos + E.player.vel * E.dt
    main.onUpdate(E.dt, E.dt, E.dt)
    T.eq(E.imguiDepth.table, 0, 'tables balanced')
  end
  for name, t in pairs(diag.timers) do
    if (t.errors or 0) > 0 then
      local last
      for _, l in ipairs(diag.recentLog(200)) do if l and l.lvl == 'E' then last = l.mod .. ': ' .. l.msg end end
      error(string.format('module %s had %d errors; last: %s', name, t.errors, tostring(last)))
    end
  end
  local S2 = main.S
  T.ok(S2.cor and S2.cor.us, 'US corridor auto-loaded: ' .. tostring(S2.status) .. ' / ' .. tostring(S2.usWhy))
  T.eq(#S2.cor.order, 2, 'both carriageways')
  T.ok(S2.onCorridor and S2.playerCw == 'A', 'player on the northbound carriageway')
  local info = require('hwTraffic/debugui').dataHere(S2)
  T.ok(info and info.grade, 'data on the road here')
  -- near the window's end with road beyond it: the corridor moves on (once), then stays at the end of the road
  local first = S2.cor
  T.ok(first.us.s1 < first.us.length - 200, 'first window stops short of the chain end')
  E.player.pos = vec3(1.8, first.us.s1 - 1500, 0.5)
  for _ = 1, 60 * 5 do E.frame = E.frame + 1; E.player.pos = E.player.pos + E.player.vel * E.dt; main.onUpdate(E.dt, E.dt, E.dt) end
  T.ok(S2.cor ~= first, 'a jump past usStreamMax_m reloads the corridor')
  T.near(S2.cor.us.s1, math.floor(S2.cor.us.length / 200) * 200, 1, 'new window reaches the end of the road (grid)')
  local second = S2.cor
  for _ = 1, 60 * 5 do E.frame = E.frame + 1; main.onUpdate(E.dt, E.dt, E.dt) end
  T.ok(S2.cor == second, 'no reload at the end of the road')
  T.ok(S2.onCorridor, 'player still on it')
  rawset(_G, 'beamngEarth_api', nil)
end

<<<<<<< HEAD
-- ------------------------------------------------------------------ 1 km chunks (stream.lua)
local function localCor(pack)
  local corridor = require('hwTraffic/corridor')
  local geo = require('hwTraffic/geo')
  return assert(corridor.fromPack(pack, function(lat, lon, h)
    local x, y = geo.llToLocal(lat, lon, LAT0, LON)
    return x, y, h
  end))
end

-- vehicles in the model between chain positions a and b (whole cells) on carriageway id
local function vehIn(W, cor, id, a, b)
  local cw, st = cor.cways[id], W.mac[id]
  local ch, c = cw.spec.chain, cw.cells
  local n = 0
  for i = 1, c.n do
    local cm = ch.s0 + (i - 0.5) * c.len / cw.line.length * (ch.s1 - ch.s0)
    if cm > a and cm < b then n = n + st.k[i] * c.len end
  end
  return n
end

function S.stream_moves_the_window_and_keeps_the_traffic()
  local usdata = setup()
  local config = require('hwTraffic/config')
  local model = require('hwTraffic/model')
  local micro = require('hwTraffic/micro')
  local stream = require('hwTraffic/stream')
  local v = config.v
  local saved = { v.usAhead_m, v.usBehind_m }
  v.usAhead_m, v.usBehind_m = 8000, 3000
  local lat = LAT0 + (LAT1 - LAT0) * 0.3
  local pack = assert(usdata.buildPack(lat, LON, 0, { ahead = v.usAhead_m, behind = v.usBehind_m, grid = v.cell_m }))
  T.eq(pack.us.s0 % 200, 0, 'window start on the grid')
  T.eq((pack.us.s1 - pack.us.s0) % 200, 0, 'window length on the grid')
  local cor = localCor(pack)
  cor.pack, cor.us = pack, pack.us
  T.near(cor.cways.A.cells.len, 200, 0.5, '200 m cells')
  local W = model.new(cor, { hour = 17, seed = 3 })
  model.warmStart(W)
  -- a micro window round the player on A (and the projection on B)
  local A, B = cor.cways.A, cor.cways.B
  local sP = 3400
  local function centres(sA)
    local x, y = require('hwTraffic/geo').sample(A.line, sA, 0)
    local sB = require('hwTraffic/geo').project(B.line, x, y)
    return { A = sA, B = sB }
  end
  for _ = 1, 150 do model.update(W, 0.2, { centre = centres(sP), playerS = {} }) end
  local ms = W.mic.A
  T.ok(#ms.cars > 8, 'cars round the player: ' .. #ms.cars)
  -- where every micro car is in the world, and the traffic on the road that stays
  local poses = {}
  for _, id in ipairs(cor.order) do
    for _, c in ipairs(W.mic[id].cars) do
      local x, y = micro.pose(W.mic[id], c, 1)
      poses[c] = { x, y, id }
    end
  end
  -- a queue held at B's entry (its upstream end is where the new road joins B)
  W.mac.B.upQ = 120
  local beforeA
  local cP, dir = stream.chainPos(cor, 'A', sP)
  T.near(cP, pack.us.s0 + sP * (pack.us.s1 - pack.us.s0) / A.line.length, 1, 'player chain position')
  T.eq(dir, 1, 'driving along the chain')
  T.ok(not stream.target(cor.us, cP, dir), 'no move while the window fits')
  local s0, s1 = stream.target(cor.us, cP + 1000, dir)
  T.eq(s0, pack.us.s0 + 1000, 'one chunk on')
  T.eq(s1, s0 + v.usAhead_m + v.usBehind_m, 'same length')
  local job = assert(stream.prepare(cor, W, s0, s1))
  T.eq(#job.temps, 2, 'new road warmed on both carriageways (A ahead, B upstream)')
  local slices = 0
  while not stream.step(job, 0.5) do slices = slices + 1 end
  T.ok(not job.err, tostring(job.err))
  T.ok(slices >= 1, 'warming ran in slices: ' .. slices)
  for _ = 1, 20 do model.update(W, 0.2, { centre = centres(sP), playerS = {} }) end   -- time goes by meanwhile
  local carsBefore = {}
  for _, c in ipairs(W.mic.A.cars) do carsBefore[c] = true end
  for _, id in ipairs(cor.order) do
    for _, c in ipairs(W.mic[id].cars) do
      local x, y = micro.pose(W.mic[id], c, 1)
      poses[c] = { x, y, id }
    end
  end
  -- cars that crossed the window edges since the last macro step are booked into the cells first (the move does it)
  for _, id in ipairs(cor.order) do micro.settleFlux(W.mic[id], W.mac[id]) end
  beforeA = vehIn(W, cor, 'A', s0, pack.us.s1)
  local bA = model.balance(W, 'A')
  local ncor = localCor(job.pack)
  local ok, info = stream.apply(cor, W, job, ncor, job.pack, { onRemove = function(c) c.removed = true end })
  T.ok(ok, 'moved: ' .. tostring(info))
  T.eq(cor.us.s0, s0, 'corridor window moved')
  T.eq(info.cells.A, 5, 'A moved by five 200 m cells')
  T.ok(info.cells.B <= -4 and info.cells.B >= -6, 'B grew upstream by about five cells: ' .. info.cells.B)
  -- every car is where it was in the world, the same object
  local moved = 0
  for _, id in ipairs(cor.order) do
    for _, c in ipairs(W.mic[id].cars) do
      local p = poses[c]
      if p then
        local x, y = micro.pose(W.mic[id], c, 1)
        T.near(x, p[1], 0.3, 'car x unchanged')
        T.near(y, p[2], 0.3, 'car y unchanged')
        moved = moved + 1
      end
    end
  end
  T.ok(moved > 8, 'cars carried: ' .. moved)
  for c in pairs(carsBefore) do T.ok(not c.removed, 'no car round the player removed') end
  -- the road that stayed holds the same traffic; the new road is warm; the books balance
  T.near(vehIn(W, cor, 'A', s0, pack.us.s1), beforeA, 0.01, 'traffic on the road that stayed')
  local newA = vehIn(W, cor, 'A', pack.us.s1, s1)
  -- against a fresh load of the new window (warmed whole from 03:00): same traffic on that kilometre
  local ref = localCor(job.pack)
  local WR = model.new(ref, { hour = model.hour(W), seed = 3 })
  model.warmStart(WR)
  local refA = vehIn(WR, ref, 'A', pack.us.s1, s1)
  T.ok(newA > 0.7 * refA and newA < 1.3 * refA, string.format('new road ahead arrives warm: %.1f veh (fresh load %.1f)', newA, refA))
  T.near(model.balance(W, 'A'), bA, 1e-6, 'A balance unchanged by the move')
  -- B: the old entry queue stands on the new road just upstream of where it joins
  local stB, cB = W.mac.B, cor.cways.B.cells
  local q = 0
  for i = 1, cB.n do if stB.cong[i] and stB.k[i] / cB.lanes[i] >= 0.029 then q = q + 1 end end
  T.ok(q >= 1, 'queue laid onto the new upstream road')
  -- and it keeps running
  for _ = 1, 100 do model.update(W, 0.2, { centre = centres(sP - info.offs.A), playerS = {} }) end
  for _, id in ipairs(cor.order) do T.near(model.balance(W, id), id == 'A' and bA or model.balance(W, id), 2, id .. ' balance after') end
  T.ok(#W.mic.A.cars > 8, 'micro window still full')
  v.usAhead_m, v.usBehind_m = saved[1], saved[2]
end

function S.stream_follows_the_player_on_fake_engine()
  local E = require('engine_stub')
  local config = require('hwTraffic/config')
  local diag = require('hwTraffic/diag')
  local geo = require('hwTraffic/geo')
  local usdata = setup()
  local main = require('hwTraffic/main')
  local corridorLoad = require('hwTraffic/corridorLoad')
  local stream = require('hwTraffic/stream')
  for _, m in ipairs({ 'overlays', 'debugui', 'probes' }) do require('hwTraffic/' .. m) end
  jsonReadFile = function(path) return reader(path) end
  corridorLoad.usReload()
  usdata.DIRS = { DIR }
  local v = config.v
  local saved = { v.usAhead_m, v.usBehind_m }
  v.usAhead_m, v.usBehind_m = 8000, 2000
  local function toLL(x, y)
    local lat = LAT0 + math.deg(y / 6378137)
    return lat, LON + math.deg(x / (6378137 * math.cos(math.rad(LAT0))))
  end
  rawset(_G, 'beamngEarth_api', {
    version = function() return 1 end, ready = function() return true end,
    toGame = function(lat, lon, h) local x, y = geo.llToLocal(lat, lon, LAT0, LON); return x, y, (h or 0) end,
    pose = function()
      local p = E.player.pos
      local lat, lon = toLL(p.x, p.y)
      return { lat = lat, lon = lon, alt = p.z, heading = 0, camera = false }
    end,
  })
  main.onExtensionLoaded()
  E.player = E.newVehicle(vec3(1.8, 3000, 0.5), vec3(0, 1, 0), 60)
  local S2 = main.S
  if S2.W then main.unloadCorridor() end
  S2.autoTried = -1e9
  local moves0, reloads0 = stream.stats.moves, stream.stats.reloads
  local first, s00
  local ids = {}
  -- the load itself is soft (main.loadUSSoft, a few frames): the player waits for it, then drives 51 s (the second chunk move comes right at 50 s)
  local f0
  for f = 1, 60 * 50 + 600 do
    E.frame = f
    if f0 then E.player.pos = E.player.pos + E.player.vel * E.dt end
    main.onUpdate(E.dt, E.dt, E.dt)
    if S2.cor and not first then first, s00, f0 = S2.cor, S2.cor.us.s0, f end
    if f0 and f - f0 >= 60 * 51 then break end
    if f0 and f - f0 == 60 * 35 then for _, c in ipairs(S2.W.mic.A.cars) do if not c.pinned then ids[c] = true end end end
  end
  for name, t in pairs(diag.timers) do
    if (t.errors or 0) > 0 then
      local last
      for _, l in ipairs(diag.recentLog(200)) do if l and l.lvl == 'E' then last = l.mod .. ': ' .. l.msg end end
      error(string.format('module %s had %d errors; last: %s', name, t.errors, tostring(last)))
    end
  end
  T.ok(first, 'corridor loaded')
  T.ok(f0 > 2, 'loaded over several frames (soft load), not in one: frame ' .. tostring(f0))
  T.ok(S2.cor == first, 'never reloaded: the same corridor moved on')
  T.ok(stream.stats.moves - moves0 >= 2, 'moved on in chunks: ' .. stream.stats.moves - moves0)
  T.eq(stream.stats.reloads - reloads0, 0, 'no reloads')
  T.eq((S2.cor.us.s0 - s00) % 1000, 0, 'by whole chunks')
  T.ok(S2.cor.us.s0 - s00 >= 2000, 'window advanced: ' .. (S2.cor.us.s0 - s00))
  T.ok(S2.onCorridor and S2.playerCw == 'A', 'player still on the corridor')
  local _, y = geo.sample(S2.cor.cways.A.line, S2.player.s - S2.player.len / 2, 0)
  T.near(y, E.player.pos.y, 5, 'player s matches the world after the moves')
  local kept = 0
  for _, c in ipairs(S2.W.mic.A.cars) do if ids[c] then kept = kept + 1 end end
  T.ok(kept > 0, 'cars seen before the moves are still driving: ' .. kept)
  for _, id in ipairs(S2.cor.order) do
    T.ok(math.abs(require('hwTraffic/model').balance(S2.W, id)) < 3, id .. ' balance: ' .. require('hwTraffic/model').balance(S2.W, id))
  end
  v.usAhead_m, v.usBehind_m = saved[1], saved[2]
  rawset(_G, 'beamngEarth_api', nil)
end


-- HPMS ramp sections matched onto the mainline (WA build, I-405 2026-12-03) are taken out of the runs
function S.ramp_sections_in_the_data_are_cleaned_out()
  local usdata = setup()
  local ch = { data = { infos = { { dirAadt = 84000 }, { dirAadt = 5600 }, { dirAadt = 90000 }, { dirAadt = 3000 } },
    runs = { { 0, 1000, 0 }, { 1000, 2300, 1 }, { 2300, 3000, 2 }, { 3000, 9000, 3 } } } }
  local r = usdata.cleanRuns(ch)
  T.eq(r[2][3], 0, 'a ramp section between mainline sections takes its nearer neighbour')
  T.eq(r[1][3], 0, 'mainline kept'); T.eq(r[3][3], 2, 'mainline kept')
  T.eq(r[4][3], 3, 'a real drop with no mainline after it stays (the road ends or changes)')
=======
-- the road's semi share (DfT / WebTRIS / BASt / HPMS combination trucks) goes into the demand and the micro sim
function S.semi_share_from_data()
  local usdata = require('hwTraffic/usdata')
  local micro = require('hwTraffic/micro')
  local data = { runs = { { 0, 5000, 0 } }, infos = { { res = 'aadt', dirAadt = 40000, semiPct = 12.5, prof = 'x' } } }
  local d = usdata.demand({ data = data }, {})
  T.near(d.truckShare, 0.125, 1e-9, 'semi share from the data')
  T.eq(micro.new({ spec = { demand = d } }, 1).truckShare, d.truckShare, 'micro sim takes it')
  T.eq(micro.new({ spec = { demand = { tier = 4 } } }, 1).truckShare, nil, 'no data: config truckShare is used')
  data.infos[1].semiPct = 80
  T.eq(usdata.demand({ data = data }, {}).truckShare, 0.4, 'capped at 40 %')
>>>>>>> origin/claude/project-thread-293vjv
end

return S
