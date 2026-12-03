-- The dev test harness (mod_dev/.../hwTrafficDev): the file mailbox, the key, commands, telemetry read back from the
-- (fake) engine, and a code reload that rebuilds the mod without leaving objects behind.
local S = {}

-- mkdir with parents; Windows cmd has no -p (it would make a folder named "-p") but creates parents by itself
local function mkdirs(...)
  local win = package.config:sub(1, 1) == '\\'
  for _, p in ipairs({...}) do
    if win then
      local w = '"' .. p:gsub('/', '\\') .. '"'
      os.execute('if not exist ' .. w .. ' mkdir ' .. w)
    else
      os.execute('mkdir -p "' .. p .. '"')
    end
  end
end

local function tmpdir()
  local d = os.tmpname()
  os.remove(d)
  mkdirs(d .. '/settings/hwTraffic/harness/inbox', d .. '/settings/hwTraffic/harness/outbox')
  return d .. '/'
end

local function writeFile(p, s) local f = assert(io.open(p, 'w')); f:write(s); f:close() end

local function readJson(p)
  local f = io.open(p, 'r')
  if not f then return nil end
  local s = f:read('*a')
  f:close()
  return require('json').decode(s)
end

function S.mailbox_key_and_commands()
  require('engine_stub')
  local H = require('hwTrafficDev/harness')
  local root = tmpdir()
  H.st.root = root
  local hd = root .. H.DIR
  -- no key: commands are not read
  writeFile(hd .. 'inbox/1.json', '{"key":"run1","cmd":"ping"}')
  T.eq(H.checkKey(), nil, 'no key file, no run')
  T.eq(H.poll(), 0, 'inactive harness reads nothing')
  writeFile(hd .. 'key.txt', 'run1\n')
  T.eq(H.checkKey(), 'run1', 'key read')
  writeFile(hd .. 'inbox/2.json', '{"key":"run1","cmd":"lua","code":"return 1 + 2, {a = 1}"}')
  writeFile(hd .. 'inbox/3.json', '{"key":"other","cmd":"ping"}')
  writeFile(hd .. 'inbox/4.json', '{"key":"run1","cmd":"nonsense"}')
  writeFile(hd .. 'inbox/5.json', '{"key":"run1","cmd":"lua","code":"error(\'boom\')"}')
  writeFile(hd .. 'inbox/6.json', 'not json')
  T.eq(H.poll(), 6, 'six commands handled in order')
  local r1 = readJson(hd .. 'outbox/1.json')
  T.ok(r1 and r1.ok and r1.pong, 'ping answered')
  local r2 = readJson(hd .. 'outbox/2.json')
  T.ok(r2.ok and r2.result == 3 and r2.results[2].a == 1, 'lua result returned')
  T.eq(readJson(hd .. 'outbox/3.json').err, 'wrong key', 'wrong key refused')
  T.ok(readJson(hd .. 'outbox/4.json').err:find('unknown command'), 'unknown command')
  local r5 = readJson(hd .. 'outbox/5.json')
  T.ok(not r5.ok and r5.err:find('boom'), 'lua error reported, not thrown')
  T.eq(readJson(hd .. 'outbox/6.json').err, 'bad json', 'bad json')
  T.eq(io.open(hd .. 'inbox/2.json', 'r'), nil, 'inbox file removed')
  -- a new key starts a new sequence
  writeFile(hd .. 'key.txt', 'run2')
  H.checkKey()
  T.eq(H.st.nextSeq, 1, 'sequence restarts for a new run')
  os.remove(hd .. 'key.txt')
  T.eq(H.checkKey(), nil, 'key removed: inactive')
end

function S.telemetry_and_reload_on_fake_engine()
  local E = require('engine_stub')
  local config = require('hwTraffic/config')
  config.t.autoLoad = false
  config.t.worldTraffic = false     -- the takeover path (E.spawnTraffic); test_worldtraffic covers the game traffic
  -- the game's extension manager, as far as the harness uses it
  _G.extensions = {
    unload = function(n) local m = rawget(_G, n); if m then m.onExtensionUnloaded() end; _G[n] = nil end,
    load = function(n)
      local m = require('hwTraffic/main')
      _G[n] = m
      m.onExtensionLoaded()
    end,
  }
  _G.extensions.load('hwTraffic_main')
  local H = require('hwTrafficDev/harness')
  local root = tmpdir()
  H.st.root = root
  local hd = root .. H.DIR
  mkdirs(hd .. 'runs/runT')   -- FS:directoryCreate is a no-op in the stub
  H.onExtensionLoaded()
  writeFile(hd .. 'key.txt', 'runT')
  H.checkKey()
  E.player = E.newVehicle(vec3(1.8, 0, 0.5), vec3(0, 1, 0), 27)
  E.spawnTraffic(12)
  local seq = 0
  local function cmd(t)
    seq = seq + 1
    t.key = 'runT'
    writeFile(hd .. 'inbox/' .. seq .. '.json', require('hwTraffic/diag').json(t))
    H.poll()
    return readJson(hd .. 'outbox/' .. seq .. '.json')
  end
  local function frames(n)
    for _ = 1, n do
      E.frame = E.frame + 1
      for _, v in pairs(E.vehicles) do if v.active then v.pos = v.pos + v.vel * E.dt end end
      rawget(_G, 'hwTraffic_main').onUpdate(E.dt, E.dt, E.dt)
      H.onUpdate(E.dt, E.dt)
    end
  end
  T.ok(cmd({ cmd = 'config', v = { autoEnabled = false }, seed = 99 }).ok, 'config in memory')
  T.eq(config.seed, 99, 'seed set')
  frames(30)
  T.ok(cmd({ cmd = 'buildHere', ahead = 8000, behind = 3000 }).ok, 'corridor built through the mailbox')
  T.ok(rawget(_G, 'hwTraffic_main').S.W ~= nil, 'model running')
  T.ok(cmd({ cmd = 'record', on = true, near_m = 300, nearHz = 10, farHz = 1 }).ok, 'recording')
  frames(60 * 60)
  local hb = readJson(hd .. 'heartbeat.json')
  T.ok(hb and hb.run == 'runT' and hb.cars.pool > 0, 'heartbeat written: ' .. tostring(hb and hb.status))
  T.ok(hb.ready.corridor and hb.ready.onCorridor, 'readiness reported')
  do
    -- a road in a cutting: 30 m to one side the ground is 5 m above the car; the ground is there, so ready
    local pz = E.player.pos.z
    local px = E.player.pos.x
    local savedBelow = be.getSurfaceHeightBelow
    be.getSurfaceHeightBelow = function(_, p)
      if p.x < px - 20 then return (p.z >= pz + 5) and (pz + 5) or -1e10 end
      return pz
    end
    local r = H.readiness(rawget(_G, 'hwTraffic_main').S)
    be.getSurfaceHeightBelow = savedBelow
    T.ok(r.groundHit, 'ground higher than the car beside the road still counts as ground')
  end
  local objs0 = hb.objects
  -- reload with the cars and puppets in place
  local rr = cmd({ cmd = 'reload' })
  T.ok(rr.ok, 'reload ok: ' .. tostring(rr.err))
  T.ok(package.loaded['hwTraffic/config'] ~= config, 'modules were reloaded (not the cached ones)')
  T.eq(require('hwTraffic/config').v.autoEnabled, false, 'auto mode stays off after a reload')
  T.ok(cmd({ cmd = 'buildHere', ahead = 8000, behind = 3000 }).ok, 'corridor built again')
  frames(60 * 30)
  local hb2 = readJson(hd .. 'heartbeat.json')
  T.ok(hb2.cars.pool > 0, 'pool rebuilt after reload')
  T.ok(hb2.objects.vehicles <= objs0.vehicles + 1, string.format('no vehicles leaked: %d -> %d', objs0.vehicles,
    hb2.objects.vehicles))
  T.ok(cmd({ cmd = 'mark', name = 'end' }).ok, 'mark')
  T.ok(cmd({ cmd = 'record', on = false }).ok, 'stopped')
  -- the stream: every kind of line, engine positions for puppets and soft bodies
  local kinds = {}
  local f = assert(io.open(hd .. 'runs/runT/tele.jsonl', 'r'))
  local n = 0
  for line in f:lines() do
    local l = require('json').decode(line)
    kinds[l.k] = (kinds[l.k] or 0) + 1
    if l.k == 'p' then T.ok(l.x and l.z and l.s, 'puppet line has engine position and s') end
    if l.k == 'r' then T.ok(l.vid and l.x and l.vz ~= nil and l.model, 'soft-body line') end
    if l.k == 'err' then error('telemetry error: ' .. tostring(l.err)) end
    n = n + 1
  end
  f:close()
  for _, k in ipairs({ 'pl', 'p', 'r', 'f', 'hb', 'm', 'e' }) do T.ok((kinds[k] or 0) > 0, 'stream has ' .. k .. ' lines') end
  print(string.format('      tele: %d lines  p %d  r %d  pk %d  e %d  f %d', n, kinds.p or 0, kinds.r or 0,
    kinds.pk or 0, kinds.e or 0, kinds.f or 0))
  rawget(_G, 'hwTraffic_main').onExtensionUnloaded()
  _G.extensions = nil
end

return S
