-- hwTrafficDev_harness: the dev-only test harness (never in the player zip). An agent drives the game through a file
-- mailbox in the user folder, and the harness records what the engine actually did (tele.lua).
--
--   settings/hwTraffic/harness/hello.json        written once at load: the harness is installed (no key needed)
--   settings/hwTraffic/harness/key.txt           written by tools/harness/run.py: the run id. No key file, no commands
--   settings/hwTraffic/harness/inbox/<n>.json    command n (1, 2, 3, ... per run), written to a temp name then renamed
--   settings/hwTraffic/harness/outbox/<n>.json   the reply to command n
--   settings/hwTraffic/harness/heartbeat.json    every second while a key exists: game state, fps, sha, readiness
--   settings/hwTraffic/harness/runs/<run>/       telemetry (tele.jsonl) and screenshots of the run
--
-- Commands are { "key": <run id>, "cmd": <name>, ...args }. Every reply is { "ok": bool, "seq": n, ... }.
-- Nothing here saves the mod's config: settings changed by a command live in memory only.
local M = {}
local function clock() return (os.clockhp or os.clock)() end

M.DIR = 'settings/hwTraffic/harness/'
M.POLL_S = 0.1   -- inbox check (one file test); was 0.25 s, ~0.15 s lost per command
M.BEAT_S = 1.0

local tele = require('hwTrafficDev/tele')
local perf = require('hwTrafficDev/perf')
local autopilot = require('hwTrafficDev/autopilot')

local st = {
  root = nil,        -- real path of the user folder, with a trailing slash
  key = nil,         -- the current run id (key.txt), nil = inactive
  nextSeq = 1,
  pollT = 0, beatT = 0, keyT = 0,
  frames = 0, fpsT = 0, fps = 0, frameMsMax = 0,
  started = nil,     -- os.time() at load
  reloads = 0, lastReload = nil,
  shaInstalled = nil,
}
M.st = st

-- ------------------------------------------------------------------ files (real paths, plain io: no VFS cache)
local function encode(v) return require('hwTraffic/diag').json(v) end
local function decode(s)
  local d = rawget(_G, 'jsonDecode')
  if d then return d(s) end
  return require('json').decode(s)
end

local function userRoot()
  if st.root then return st.root end
  local ok, up = pcall(function() return FS:getUserPath() end)
  if ok and up then
    up = up:gsub('\\', '/')
    if up:sub(-1) ~= '/' then up = up .. '/' end
    st.root = up
  end
  return st.root
end
M.userRoot = userRoot

function M.path(rel) return (userRoot() or '') .. M.DIR .. rel end

local function mkdirs(rel)
  pcall(function() FS:directoryCreate('/' .. M.DIR .. rel, true) end)
end

-- The game's io.open may refuse a real path (probe M0, 2026-12-02: no file appeared under -userpath C:\BeamNGTest):
-- then the same file is tried by its virtual path (/settings/... = the user folder), and FS does rename / remove.
local function virtual(p)
  local r = st.root
  if r and p:sub(1, #r) == r then return '/' .. p:sub(#r + 1) end
  return nil
end
M.virtual = virtual

local function openAny(p, mode)
  local f = io.open(p, mode)
  if f then return f end
  local v = virtual(p)
  return v and io.open(v, mode) or nil
end
M.openAny = openAny
tele.openAny = openAny

local function removeAny(p)
  if os.remove(p) then return true end
  local v = virtual(p)
  local fs = rawget(_G, 'FS')
  return v and fs and fs.removeFile and pcall(fs.removeFile, fs, v) or false
end

local function readAll(p)
  local f = openAny(p, 'r')
  if not f then return nil end
  local s = f:read('*a')
  f:close()
  return s
end
M.readAll = readAll

-- One write of the whole text. Not a temp file plus rename: the game's sandbox refuses os.rename but still returns
-- success (probe M0, beamng.log "lua_rename_sandboxed"), so the file never appeared. The host side retries a read
-- that is not whole JSON yet.
local function writeAtomic(p, s)
  local f = openAny(p, 'w')
  if not f then return false end
  f:write(s)
  f:close()
  return true
end
M.writeAtomic = writeAtomic

-- ------------------------------------------------------------------ game state
local function main() return rawget(_G, 'hwTraffic_main') end
local function mainS() local m = main(); return m and m.S end
local function loaded(name) return package.loaded['hwTraffic/' .. name] end

local function level()
  local ok, l = pcall(function() return getMissionFilename() end)
  return ok and l or nil
end

local function countVehicles()
  local n = 0
  pcall(function() n = be:getObjectCount() end)
  return n
end

local function countPuppetObjects()
  local ok, n = pcall(function()
    local g = scenetree.findObject('hwTrafficPuppets')
    return g and g:getCount() or 0
  end)
  return ok and n or -1
end

M.GROUND_RAY_UP = 30   -- readiness rays start this far above the player (m)

-- Readiness: the checkers only count what happens after all of these hold (plan: readiness gates).
local function readiness(S)
  local world = loaded('world')
  local r = { level = level() ~= nil and level() ~= '', corridor = S and S.W ~= nil or false,
    onCorridor = S and S.onCorridor or false, rebasing = false, groundHit = false, poolFull = false }
  if world then
    r.rebasing = world.rebasing() and true or false
    local veh = world.playerVehicle()
    if veh then
      local ok, p = pcall(function() return veh:getPosition() end)
      if ok and p then
        local hits = 0
        -- rays from GROUND_RAY_UP above the player: beside a road in a cutting the ground 30 m off is higher than
        -- the car (I-405 SB s 21800 on BeamNG.Earth: a bank 5.4 m up, a ray from the car's height found nothing,
        -- so the run never got ready)
        for _, d in ipairs({ { 30, 0 }, { -30, 0 }, { 0, 30 }, { 0, -30 } }) do
          if world.groundZ(p.x + d[1], p.y + d[2], p.z + M.GROUND_RAY_UP) then hits = hits + 1 end
        end
        r.groundHit = hits == 4
      end
    end
  end
  local fleet = loaded('fleet')
  if fleet then r.poolState = fleet.state; r.poolFull = fleet.state == 'ready' or fleet.state == 'done' end
  r.ready = r.level and r.corridor and r.onCorridor and r.groundHit and not r.rebasing
  return r
end
M.readiness = readiness

function M.heartbeat()
  local S = mainS()
  local config = loaded('config')
  local puppets, real = loaded('puppets'), loaded('real')
  local nReal, nPup = 0, 0
  if S and S.W then
    for _, id in ipairs(S.W.cor.order) do
      for _, c in ipairs(S.W.mic[id].cars) do
        if c.tier == 'real' then nReal = nReal + 1 elseif c.tier == 'puppet' then nPup = nPup + 1 end
      end
    end
  end
  return {
    run = st.key, seq = st.nextSeq - 1, wall = os.time(), up_s = os.time() - (st.started or os.time()),
    clock = clock(), level = level(), version = config and config.VERSION, sha = config and config.GIT_SHA,
    shaInstalled = st.shaInstalled, enabled = config and config.modEnabled, status = S and S.status,
    fps = st.fps, frameMsMax = st.frameMsMax, ours = loaded('diag') and loaded('diag').frame.ours or nil,
    auto = config and config.v.autoEnabled, autoScale = config and config.auto.scale,
    cars = { real = nReal, puppets = nPup, pool = real and #real.pool or 0 },
    objects = { vehicles = countVehicles(), puppetObjects = countPuppetObjects(),
      puppetPool = puppets and puppets.stats.objects or 0 },
    player = loaded('world') and loaded('world').playerVehicle() ~= nil or false,
    ready = readiness(S), recording = tele.on and tele.file ~= nil, reloads = st.reloads,
    probe = loaded('probes') and loaded('probes').running and loaded('probes').running.id or nil,
  }
end

-- ------------------------------------------------------------------ commands
local C = {}
M.commands = C

function C.ping() return { pong = true } end
function C.status() return M.heartbeat() end

-- Runs a Lua chunk in GE Lua. `code` may use `return`; the result is converted to plain data (depth 4).
local function plain(v, depth, seen)
  local t = type(v)
  if t == 'number' or t == 'string' or t == 'boolean' or v == nil then return v end
  if t == 'cdata' or t == 'userdata' then
    local ok, x, y, z = pcall(function() return v.x, v.y, v.z end)
    if ok and type(x) == 'number' then return { x = x, y = y, z = z } end
    return tostring(v)
  end
  if t ~= 'table' then return tostring(v) end
  if depth <= 0 or seen[v] then return '<table>' end
  seen[v] = true
  local out, n = {}, 0
  for k, x in pairs(v) do
    n = n + 1
    if n > 200 then out['...'] = 'truncated'; break end
    if type(x) ~= 'function' then out[tostring(k)] = plain(x, depth - 1, seen) end
  end
  return out
end
M.plain = plain

function C.lua(a)
  local fn, err = loadstring(a.code or '', 'harness')
  if not fn then return { ok = false, err = 'compile: ' .. tostring(err) } end
  local res = { pcall(fn) }
  if not res[1] then return { ok = false, err = tostring(res[2]) } end
  local out = {}
  for i = 2, #res do out[#out + 1] = plain(res[i], 4, {}) end
  return { result = out[1], results = out }
end

-- Reload the mod's code without restarting the game: drop every cached hwTraffic/* module (else the old code keeps
-- running behind a reloaded main), then unload and load hwTraffic_main. Our pool and puppets are rebuilt.
function C.reload(a)
  local before = { vehicles = countVehicles(), puppetObjects = countPuppetObjects() }
  tele.stop()
  local ok, err = pcall(function()
    if extensions and extensions.unload then extensions.unload('hwTraffic_main') end
    for k in pairs(package.loaded) do
      if type(k) == 'string' and k:sub(1, 10) == 'hwTraffic/' then package.loaded[k] = nil end
    end
    if extensions and extensions.load then extensions.load('hwTraffic_main') end
    if setExtensionUnloadMode then setExtensionUnloadMode('hwTraffic_main', 'manual') end
  end)
  st.reloads, st.lastReload = st.reloads + 1, clock()
  M.applySha()
  local config = loaded('config')
  if config then config.v.autoEnabled = false end
  return { ok = ok, err = not ok and tostring(err) or nil, before = before,
    after = { vehicles = countVehicles(), puppetObjects = countPuppetObjects() },
    sha = config and config.GIT_SHA, version = config and config.VERSION }
end

-- In-memory config: { v = {...}, t = {...}, seed = n }. Never saved to config.json.
function C.config(a)
  local config = loaded('config')
  if not config then return { ok = false, err = 'mod not loaded' } end
  local set, bad = {}, {}
  for _, tbl in ipairs({ 'v', 't' }) do
    for k, val in pairs(a[tbl] or {}) do
      if config[tbl][k] ~= nil and type(val) == type(config[tbl][k]) then config[tbl][k] = val; set[tbl .. '.' .. k] = val
      else bad[#bad + 1] = tbl .. '.' .. k end
    end
  end
  if a.seed ~= nil then config.seed = tonumber(a.seed); math.randomseed(config.seed or os.time()); set.seed = config.seed end
  if a.preset then config.applyPreset(a.preset); set.preset = a.preset end
  return { set = set, rejected = bad }
end

function C.enable(a)
  local m = main()
  if not m then return { ok = false, err = 'hwTraffic_main not loaded' } end
  return { on = m.setEnabled(a.on ~= false) }
end

function C.buildHere(a)
  local m = main()
  if not m then return { ok = false, err = 'hwTraffic_main not loaded' } end
  return { ok = m.buildHere(a.ahead, a.behind) and true or false, status = m.status() }
end

function C.loadUS() local m = main(); return { ok = m and m.loadUS(false) or false, status = m and m.status() } end

function C.scenario(a)
  local m = main()
  if not m then return { ok = false, err = 'hwTraffic_main not loaded' } end
  local ok, res = m.scenario(a.id)
  return { ok = ok and true or false, result = res }
end

function C.probe(a)
  local probes = loaded('probes')
  if not probes then return { ok = false, err = 'probes not loaded yet' } end
  if a.cancel then probes.cancel(); return { cancelled = true } end
  if a.id and not a.result then
    local ok, err = probes.start(a.id)
    return { ok = ok and true or false, err = err }
  end
  return { running = probes.running and probes.running.id, result = plain(probes.results[a.id], 4, {}) }
end

-- Teleport the player: { x, y, z, dx, dy } in world space, or { s, lane } on the player's (or `cw`) carriageway.
function C.teleport(a)
  local world, corridor = loaded('world'), loaded('corridor')
  local veh = world and world.playerVehicle()
  if not veh then return { ok = false, err = 'no player vehicle' } end
  local x, y, z, dx, dy = a.x, a.y, a.z, a.dx or 0, a.dy or 1
  if a.s then
    local S = mainS()
    local cwId = a.cw or (S and S.playerCw) or (S and S.cor and S.cor.order[1])
    local cw = S and S.cor and S.cor.cways[cwId]
    if not cw then return { ok = false, err = 'no carriageway ' .. tostring(cwId) } end
    local s = a.s == 'here' and S.player and S.player.s or tonumber(a.s)
    if not s then return { ok = false, err = 'player not located on the corridor' } end
    s = s + (a.ahead or 0)
    if a.shoulder then
      -- the hard shoulder beside the outer lane (as the capture parks the player): traffic flows past, no queue
      local micro, geo = loaded('micro'), loaded('geo')
      x, y, z, dx, dy = geo.sample(cw.line, s, micro.laneLat(cw, -1, s) + 1.5)
    else
      x, y, z, dx, dy = corridor.pose(cw, s, a.lane or 1)
    end
    local g = loaded('ground') and loaded('ground').at(cw, s)
    z = world.groundZ(x, y, g or z) or g or z
  end
  if not x then return { ok = false, err = 'no position' } end
  z = z or world.groundZ(x, y, 1000) or 0
  local ok, err = pcall(function()
    local q = quatFromDir(vec3(dx, dy, 0), vec3(0, 0, 1))
    veh:setPositionRotation(x, y, z + (a.clear or 0.5), q.x, q.y, q.z, q.w)
  end)
  return { ok = ok, err = not ok and tostring(err) or nil, x = x, y = y, z = z }
end

function C.freeze(a)
  local world = loaded('world')
  local veh = world and world.playerVehicle()
  if not veh then return { ok = false, err = 'no player vehicle' } end
  local ok = pcall(function() veh:queueLuaCommand('controller.setFreeze(' .. (a.on == false and 0 or 1) .. ')') end)
  return { ok = ok }
end

-- Player car drives itself: { mode = 'traffic'|'span'|'stop', speed_kmh }
function C.drive(a)
  local world = loaded('world')
  local veh = world and world.playerVehicle()
  if not veh then return { ok = false, err = 'no player vehicle' } end
  local mode = a.mode or 'traffic'
  local cmds = { string.format('ai.setMode(%q)', mode == 'stop' and 'disabled' or mode) }
  if a.speed_kmh then
    cmds[#cmds + 1] = string.format('ai.setSpeedMode("limit"); ai.setSpeed(%f)', a.speed_kmh / 3.6)
  end
  local ok = pcall(function() veh:queueLuaCommand(table.concat(cmds, '; ')) end)
  return { ok = ok, sent = cmds }
end

function C.setTime(a)
  local ok = pcall(function()
    local tod = core_environment.getTimeOfDay()
    tod.time = ((a.hour - 12) / 24) % 1
    if a.play ~= nil then tod.play = a.play and true or false end
    core_environment.setTimeOfDay(tod)
  end)
  return { ok = ok }
end

-- Telemetry: { on = true, near_m = 300, nearHz = 10, farHz = 1 } / { on = false }
function C.record(a)
  if a.on == false then return tele.stop() end
  mkdirs('runs/' .. (st.key or 'nokey'))
  return tele.start(M.path('runs/' .. (st.key or 'nokey') .. '/tele.jsonl'), a)
end

-- Mark a point in the telemetry stream (a step of the suite starts or ends); also starts a perf phase
function C.mark(a) tele.mark(a.name or '?', a); perf.mark(a.name or '?'); return { ok = true } end

-- Every-frame frame times (perf.lua): { on = true } / { on = false }
function C.perf(a)
  if a.on == false then return perf.stop() end
  mkdirs('runs/' .. (st.key or 'nokey'))
  return perf.start(M.path('runs/' .. (st.key or 'nokey') .. '/perf.jsonl'), openAny)
end

-- The player drives itself along the corridor (autopilot.lua): { on = true, speed_kmh = 105 } / { on = false }
function C.autopilot(a)
  if a.on == false then return autopilot.stop() end
  mkdirs('runs/' .. (st.key or 'nokey'))
  return autopilot.start(M.path('runs/' .. (st.key or 'nokey') .. '/drive.jsonl'), openAny, a.speed_kmh, a.launch, a.shoulder, a.ram, a.chaos)
end

function C.screenshot(a)
  local capture = loaded('capture') or require('hwTraffic/capture')
  local name = (a.name or ('shot_' .. os.time())):gsub('[^%w_%-]', '_')
  local rel = '/' .. M.DIR .. 'runs/' .. (st.key or 'nokey') .. '/' .. name
  mkdirs('runs/' .. (st.key or 'nokey'))
  local ok, err = pcall(capture.screenshot, rel)
  return { ok = ok, err = not ok and tostring(err) or nil, file = rel .. '.' .. ((capture.opts and capture.opts.format) or 'png') }
end

function C.quit()
  tele.stop()
  local ok = pcall(function() if rawget(_G, 'shutdown') then shutdown(0) else TorqueScriptLua.call('quit') end end)
  return { ok = ok }
end

-- ------------------------------------------------------------------ the mailbox
function M.handle(raw, seq)
  local okD, a = pcall(decode, raw)
  if not okD or type(a) ~= 'table' then return { ok = false, seq = seq, err = 'bad json' } end
  if a.key ~= st.key then return { ok = false, seq = seq, err = 'wrong key' } end
  local fn = C[a.cmd or '']
  if not fn then return { ok = false, seq = seq, err = 'unknown command ' .. tostring(a.cmd) } end
  local okC, res = pcall(fn, a)
  if not okC then return { ok = false, seq = seq, cmd = a.cmd, err = tostring(res) } end
  res = type(res) == 'table' and res or { result = res }
  if res.ok == nil then res.ok = true end
  res.seq, res.cmd = seq, a.cmd
  return res
end

-- Read key.txt; a new key starts a new run (sequence back to 1).
function M.checkKey()
  local k = readAll(M.path('key.txt'))
  k = k and k:match('^%s*([%w_%-]+)%s*$') or nil
  if k ~= st.key then
    if st.key then tele.stop(); perf.stop(); autopilot.stop() end
    st.key, st.nextSeq = k, 1
    if k then mkdirs('runs/' .. k); M.applySha() end
  end
  return st.key
end

-- The runner writes the git sha into the installed mod (hwTraffic_build.txt at the mod's root, so /hwTraffic_build.txt
-- in the game's file system). Reading it back proves the game mounted the code the runner installed.
function M.applySha()
  local s
  local rf = rawget(_G, 'readFile')
  if rf then
    local ok, txt = pcall(rf, '/hwTraffic_build.txt')
    s = ok and txt and txt:match('^%s*(%w+)%s*$') or nil
  end
  st.shaInstalled = s
  local config = loaded('config')
  if config and s then config.GIT_SHA = s end
end

function M.poll()
  if not st.key then return 0 end
  local n = 0
  while n < 20 do
    local p = M.path('inbox/' .. st.nextSeq .. '.json')
    local raw = readAll(p)
    if not raw then break end
    removeAny(p)
    local seq = st.nextSeq
    st.nextSeq = seq + 1
    local reply = M.handle(raw, seq)
    writeAtomic(M.path('outbox/' .. seq .. '.json'), encode(reply))
    n = n + 1
  end
  return n
end

function M.onUpdate(dtReal, dtSim)
  dtReal = dtReal or 0
  st.frames = st.frames + 1
  st.fpsT = st.fpsT + dtReal
  st.frameMsMax = math.max(st.frameMsMax, dtReal * 1000)
  if st.fpsT >= 1 then
    st.fps, st.frames, st.fpsT = st.frames / st.fpsT, 0, 0
    st.lastMax, st.frameMsMax = st.frameMsMax, 0
  end
  st.keyT = st.keyT + dtReal
  if st.keyT >= M.BEAT_S then st.keyT = 0; M.checkKey() end
  if not st.key then return end
  st.pollT = st.pollT + dtReal
  if st.pollT >= M.POLL_S then st.pollT = 0; M.poll() end
  if tele.on then tele.update(dtReal, mainS()) end
  if perf.on then perf.update(dtReal, mainS()) end
  if autopilot.on then pcall(autopilot.update, dtReal) end
  st.beatT = st.beatT + dtReal
  if st.beatT >= M.BEAT_S then
    st.beatT = 0
    local hb = M.heartbeat()
    hb.fps = st.fps
    writeAtomic(M.path('heartbeat.json'), encode(hb))
    if tele.on then tele.write({ k = 'hb', t = clock(), fps = st.fps, frameMsMax = st.lastMax, ready = hb.ready,
      objects = hb.objects, auto = hb.auto, autoScale = hb.autoScale }) end
  end
end

function M.onExtensionLoaded()
  st.started = os.time()
  mkdirs('inbox'); mkdirs('outbox'); mkdirs('runs')
  local ok = writeAtomic(M.path('hello.json'), encode({ loaded = os.time(), root = userRoot(), dir = M.DIR }))
  local lg = rawget(_G, 'log')
  if lg then lg(ok and 'I' or 'E', 'hwTrafficDev', 'harness loaded, hello.json ' .. (ok and 'written' or 'NOT written')
    .. ' at ' .. tostring(M.path('hello.json'))) end
  M.checkKey()
end

function M.onExtensionUnloaded() tele.stop(); perf.stop(); autopilot.stop() end

-- hwTraffic_main's rebase hook does not reach us; BeamNG.Earth calls every extension's hook
function M.onBeamNGEarthRebased(info) tele.mark('rebase', { lat = info and info.lat, lon = info and info.lon }) end

return M
