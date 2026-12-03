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
  T.ok(S2.cor ~= first, 'corridor moved on')
  T.near(S2.cor.us.s1, S2.cor.us.length, 1, 'new window reaches the end of the road')
  local second = S2.cor
  for _ = 1, 60 * 5 do E.frame = E.frame + 1; main.onUpdate(E.dt, E.dt, E.dt) end
  T.ok(S2.cor == second, 'no reload at the end of the road')
  T.ok(S2.onCorridor, 'player still on it')
  rawset(_G, 'beamngEarth_api', nil)
end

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
end

return S
