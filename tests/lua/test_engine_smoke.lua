-- Runs hwTraffic_main for a few simulated minutes on the fake engine (engine_stub.lua): corridor built from the road
-- graph, traffic taken over, the player driving north. Catches Lua errors in every engine-side module and in every
-- debug window tab; checks that promotions, swaps, puppets, impostors and routes happen at all.
local S = {}

function S.main_runs_on_fake_engine()
  local E = require('engine_stub')
  local config = require('hwTraffic/config')
  local diag = require('hwTraffic/diag')
  config.t.autoLoad = false
  config.t.worldTraffic = false     -- this test takes the game's traffic over (test_worldtraffic: the other way)
  local main = require('hwTraffic/main')
  local real = require('hwTraffic/real')
  local puppets = require('hwTraffic/puppets')
  for _, m in ipairs({ 'overlays', 'debugui', 'probes', 'scenarios', 'recorder', 'impostors', 'corridorLoad' }) do require('hwTraffic/' .. m) end
  -- strict globals from here: any accidental global write or read of an undefined global fails the test
  local allowedNil = { beamngEarth_api = true, hwTraffic_main = true, hwTrafficVE = true }
  setmetatable(_G, {
    __newindex = function(t, k, v) error('global write: ' .. tostring(k), 2) end,
    __index = function(t, k) if allowedNil[k] then return nil end; error('undefined global read: ' .. tostring(k), 2) end,
  })
  main.onExtensionLoaded()
  E.player = E.newVehicle(vec3(1.8, 0, 0.5), vec3(0, 1, 0), 27)
  E.spawnTraffic(12)
  -- frame loop: player drives at 27 m/s in lane ~1; real vehicles move with their velocity (and the AI speed cap)
  local built = false
  for f = 1, 60 * 150 do
    E.frame = f
    local dt = E.dt
    for _, v in pairs(E.vehicles) do
      if v.active then
        if v ~= E.player and v.ai == 'path' and v.aiSpeed then
          local sp = v.vel:length()
          local want = math.min(v.aiSpeed, 40)
          local ns = sp + math.max(-4 * dt, math.min(2 * dt, want - sp))
          v.vel = v.dir * ns
        end
        v.pos = v.pos + v.vel * dt
      end
      if v.resetAt and f >= v.resetAt then v.resetAt = nil; main.onVehicleResetted(v.id) end
    end
    if f == 30 and not built then built = main.buildHere(8000, 3000); T.ok(built, 'corridor built: ' .. tostring(main.S.status)) end
    main.onUpdate(dt, dt, dt)
    -- ImGui must be balanced every frame
    T.eq(E.imguiDepth.table, 0, 'tables balanced'); T.eq(E.imguiDepth.win, 0, 'windows balanced')
  end
  local S2 = main.S
  -- no module errors
  for name, t in pairs(diag.timers) do
    if (t.errors or 0) > 0 then
      local lines = {}
      for _, l in ipairs(diag.recentLog(200)) do if l and l.lvl == 'E' then lines[#lines + 1] = l.mod .. ': ' .. l.msg end end
      error(string.format('module %s had %d errors; last: %s', name, t.errors, lines[#lines] or '?'))
    end
  end
  T.ok(#S2.cor.order == 2, 'both directions found: ' .. #S2.cor.order)
  local cwA = S2.cor.cways.A
  local nOn, nOff = 0, 0
  for _, r in ipairs(cwA.ramps) do if r.kind == 'on' then nOn = nOn + 1 else nOff = nOff + 1 end end
  T.ok(nOn >= 1 and nOff >= 1, string.format('ramps found from the graph: on %d off %d', nOn, nOff))
  T.ok(S2.onCorridor, 'player located on the corridor')
  local fleet = require('hwTraffic/fleet')
  -- the ESC menu tab: registered through the game's API, three cards from our Vue mod folder
  T.ok(E.pauseTabs.hwTraffic, 'Traffic tab registered in the pause menu')
  local nb = 0
  for _, b in pairs(E.pauseButtons) do
    nb = nb + 1
    T.eq(b.tabId, 'hwTraffic', 'button on our tab')
    local f = io.open(HW_ROOT .. '/mod' .. b.componentName, 'r')
    T.ok(f, 'card file exists: ' .. b.componentName)
    if f then f:close() end
  end
  T.eq(nb, 3, 'Traffic, Performance, Debug')
  local st = main.uiState()
  T.ok(st.enabled and st.pool and st.values.realSlots == 10, 'uiState for the cards')
  T.eq(main.uiSet('realSlots', 25).values.realSlots, 10, 'real cars clamped to 10')
  main.uiSet('realSlots', 10)
  T.eq(main.uiSet('puppetCap', 80).values.puppetCap, 80, 'max LOD 1 models set')
  T.eq(main.uiState().preset, 'Custom', 'preset shows Custom after a hand change')
  T.eq(config.puppetBudget(), math.floor(80 * math.max(config.PUPPET_FLOOR, config.auto.scale) + 0.5), 'LOD 1 budget follows the setting')
  main.uiSet('preset', 'High')
  T.eq(config.v.puppetCap, 150, 'preset puts it back')
  T.eq(main.uiSet('nonsense', 1).values.nonsense, nil, 'unknown keys ignored')
  T.eq(fleet.state, 'ready', 'our own pool spawned')
  T.eq(fleet.stats.spawned, 24, 'pool size 24 by default')
  T.ok(real.taken and #real.pool == 12 + 24, 'traffic taken over plus our pool: ' .. #real.pool)
  local semi
  for _, e in ipairs(real.pool) do if e.trailer then semi = e end end
  T.ok(semi == nil, 'no semi in the pool (config.t.semis off since 0.9.3)')
  T.ok(real.stats.matched > 0 and real.stats.sameBody > 0, 'swaps matched by look: ' .. real.stats.sameBody .. '/' .. real.stats.matched)
  for _, r in ipairs(real.swaps) do
    if r.dir == 'in' and r.from and r.to and not r.forced then
      T.ok((r.from == 'truck') == (r.to == 'truck'), 'never a semi for a car or a car for a semi: ' .. r.from .. ' -> ' .. r.to)
    end
  end
  T.ok(real.stats.binds > 3, 'real cars bound: ' .. real.stats.binds)
  T.ok((E.calls.route or 0) > 3, 'routes issued: ' .. tostring(E.calls.route))
  T.ok(puppets.stats.objects > 10, 'puppet objects: ' .. puppets.stats.objects)
  T.ok((E.calls.setPosRot or 0) > 1000, 'puppets moved: ' .. tostring(E.calls.setPosRot))
  T.ok(S2.T.stats.promotions > 3, 'promotions: ' .. S2.T.stats.promotions)
  print(string.format('      smoke: binds %d (slow %d) releases %d  promotions %d demotions %d misses %d'
    .. '  puppets %d objects  routes %d  draws %d  balance A %.2f',
    real.stats.binds, real.stats.slowBinds, real.stats.releases, S2.T.stats.promotions, S2.T.stats.demotions, S2.T.stats.misses,
    puppets.stats.objects, E.calls.route or 0, E.calls.draw or 0, require('hwTraffic/model').balance(S2.W, 'A')))
  -- the game switches a parked car back on and moves it (vehicle pooling / traffic respawn), and spawns one more
  -- traffic car: the watchdog parks the first again and takes the new one over
  local parkedE
  local standby0 = config.v.standby
  config.v.standby = 0                   -- no arming or binding of parked cars during this check
  config.t.noPromotions = true
  for _, e in ipairs(real.pool) do if e.state == 'parked' then parkedE = e; break end end
  if parkedE then
    local veh = E.vehicles[parkedE.vid]
    veh.active = true
    veh.pos = E.player.pos + vec3(0, 60, 0)
  end
  E.spawnTraffic(1)
  for f = 1, 120 do E.frame = E.frame + 1; main.onUpdate(E.dt, E.dt, E.dt) end
  if parkedE then
    -- re-parked (it may have been bound again legitimately since)
    T.ok(real.stats.reparked >= 1 and (parkedE.state ~= 'parked' or not E.vehicles[parkedE.vid].active),
      're-parked a car the game switched on: ' .. real.stats.reparked)
  end
  T.ok(#real.pool == 13 + 24 and real.stats.lateTakeovers == 1, 'late traffic car taken over: pool ' .. #real.pool)
  config.v.standby = standby0
  config.t.noPromotions = false
  local ts = S2.T.stats
  print(string.format('      tiers: gone %d far %d displaced %d bubble %d waits %d blocked %d forced %d',
    ts.demGone or 0, ts.demFar or 0, ts.demDisplaced or 0, ts.bubble or 0, ts.bubbleWait or 0, real.stats.blocked, ts.forced))
  -- scenarios run without errors
  for _, sc in ipairs(require('hwTraffic/scenarios').list) do
    local ok, res = main.scenario(sc.id)
    T.ok(ok, 'scenario ' .. sc.id .. ': ' .. tostring(res))
  end
  for _ = 1, 300 do
    E.frame = E.frame + 1
    for _, v in pairs(E.vehicles) do if v.active then v.pos = v.pos + v.vel * E.dt end end
    main.onUpdate(E.dt, E.dt, E.dt)
  end
  -- probes P3 and P7 (no vehicles needed) run to the end
  local probes = require('hwTraffic/probes')
  for _, id in ipairs({ 'P3', 'P7', 'P2', 'P1', 'P10' }) do
    probes.start(id)
    local guard = 0
    while probes.running and guard < 60 * 120 do
      guard = guard + 1
      E.frame = E.frame + 1
      for _, v in pairs(E.vehicles) do
        if v.active then v.pos = v.pos + v.vel * E.dt end
        if v.resetAt and E.frame >= v.resetAt then v.resetAt = nil; main.onVehicleResetted(v.id) end
      end
      main.onUpdate(E.dt, E.dt, E.dt)
    end
    local r = probes.results[id]
    T.ok(r and not tostring(r.verdict):find('ERROR'), id .. ': ' .. tostring(r and r.verdict))
    print('      ' .. id .. ': ' .. tostring(r.verdict))
  end
  -- top-down capture at the player's spot, two times of day, a few frames each
  -- (probe P10 takes screenshots of its own first; only the capture's are counted)
  local shotsBefore = #(E.shots or {})
  if E.shots then for i = #E.shots, 1, -1 do E.shots[i] = nil end end
  local capture = require('hwTraffic/capture')
  capture.opts.spot = 'here'
  capture.opts.frames, capture.opts.settle_s, capture.opts.interval_s = 5, 8, 0.15
  for _, sl in ipairs(capture.opts.slots) do sl.on = (sl.id == '0300' or sl.id == '1715') end
  local okC, run = main.captureStart()
  T.ok(okC, 'capture started: ' .. tostring(run))
  T.ok(E.player.hidden == true, 'player car hidden while capturing')
  local function lastFreeze()
    for i = #E.player.cmds, 1, -1 do
      local f = E.player.cmds[i]:match('controller%.setFreeze%((%d)%)')
      if f then return f end
    end
  end
  T.eq(lastFreeze(), '1', 'player car frozen while capturing')
  local parked = vec3(E.player.pos)
  local guard = 0
  local sawOff = false
  local pushedAt, putBack
  while capture.running() and guard < 60 * 60 do
    guard = guard + 1
    E.frame = E.frame + 1
    for _, v in pairs(E.vehicles) do if v.active then v.pos = v.pos + v.vel * E.dt end end
    -- the car rolls off and drops through the ground mid-run (the first capture test): it must be put back
    if guard == 200 then E.player.pos = vec3(parked.x + 30, parked.y, parked.z - 40); pushedAt = guard end
    main.onUpdate(E.dt, E.dt, E.dt)
    if pushedAt and not putBack and (E.player.pos - parked):length() < 0.5 then putBack = guard - pushedAt end
    if config.t.showUI == false and not main.S.onCorridor then sawOff = true end
  end
  T.ok(putBack and putBack <= 1, 'fallen player car put back on the road (frames: ' .. tostring(putBack) .. ')')
  T.eq(lastFreeze(), '0', 'player car let go after the capture')
  T.ok(not capture.running(), 'capture finished')
  T.ok(shotsBefore >= 2, 'P10 took its screenshots: ' .. shotsBefore)
  T.eq(#E.shots, 10, 'screenshots taken')
  T.ok(not E.legacyShots, 'frames go through the 0.40 screenshot module, not the old global')
  T.ok(E.shots[1]:find('/settings/hwTraffic/captures/') and E.shots[1]:find('0300/f_000.jpg'), 'frame path: ' .. E.shots[1])
  T.ok(sawOff and E.camPos and E.camPos.z > 150, 'top-down camera, UI hidden, player out of the model')
  T.ok(E.player.hidden == false and config.t.showUI == true and config.v.timeScale == 1, 'everything restored')
  T.eq(capture.last.why, 'done', 'run finished')
  print(string.format('      capture: %d frames, %d camera moves', #E.shots, E.calls.camPosRot or 0))
  -- spot 'camera': the camera's own pose is held for the whole run; night slots get the exposure bias, put back after
  do
    local camObj = { autoExposure = true, manualEV = 9 }
    local savedFind = scenetree.findObject
    scenetree.findObject = function(name) if name == 'PostEffectLocalExposureObject' then return camObj end return savedFind(name) end
    core_camera.getPosition = function() return vec3(E.player.pos.x + 20, E.player.pos.y, 180) end
    core_camera.getQuat = function() return quat(0.1, 0.2, 0.3, 0.9) end
    capture.opts.spot, capture.opts.frames = 'camera', 2
    for _, sl in ipairs(capture.opts.slots) do sl.on = (sl.id == '0300') end
    local camWant = core_camera.getPosition()
    T.ok(main.captureStart(), 'camera-view capture started')
    local sawNight, g2 = false, 0
    while capture.running() and g2 < 60 * 60 do
      g2 = g2 + 1
      E.frame = E.frame + 1
      main.onUpdate(E.dt, E.dt, E.dt)
      if camObj.autoExposure == false and camObj.manualEV == capture.opts.nightManualEV then sawNight = true end
    end
    T.ok(math.abs(E.camPos.x - camWant.x) < 0.01 and math.abs(E.camPos.z - 180) < 0.01, 'camera held at its own pose')
    T.ok(sawNight and camObj.autoExposure == true and camObj.manualEV == 9, 'manual night exposure used, then put back')
    scenetree.findObject = savedFind
  end
  -- master switch: off hands the traffic back, drops the corridor and puppets and stops all per-frame work (saved);
  -- on again works as a fresh start
  do
    T.ok(real.taken and main.S.W, 'traffic taken over before the switch')
    local writes0 = E.calls.jsonWrite or 0
    T.eq(main.setEnabled(false), false, 'switched off')
    T.ok(not main.isEnabled() and config.modEnabled == false, 'master switch off')
    T.ok(not real.taken and #real.pool == 0, 'traffic handed back to the game')
    local ours = 0
    for _, v in pairs(E.vehicles) do if v.model then ours = ours + 1 end end
    T.eq(ours, 0, 'our own pool deleted (semi trailer too)')
    T.eq(require('hwTraffic/fleet').state, 'idle', 'pool spawns again when switched back on')
    T.ok(main.S.W == nil and main.S.cor == nil, 'corridor and model dropped')
    T.eq(puppets.stats.objects, 0, 'puppets removed')
    T.ok((E.calls.jsonWrite or 0) > writes0, 'choice saved')
    E.spawnTraffic(3)
    local draws0, moves0, frame0 = E.calls.draw or 0, E.calls.setPosRot or 0, main.S.frame
    for _ = 1, 120 do E.frame = E.frame + 1; main.onUpdate(E.dt, E.dt, E.dt) end
    T.eq(main.S.frame, frame0, 'no frames run while off')
    T.eq(E.calls.draw or 0, draws0, 'nothing drawn while off')
    T.eq(E.calls.setPosRot or 0, moves0, 'nothing moved while off')
    T.ok(not real.taken, 'new game traffic left alone while off')
    T.eq(main.setEnabled(true), true, 'switched on')
    T.ok(main.buildHere(8000, 3000), 'corridor builds again after switching on')
    for _ = 1, 120 do E.frame = E.frame + 1; main.onUpdate(E.dt, E.dt, E.dt) end
    T.ok(main.S.frame > frame0, 'frames run again')
    T.ok(require('hwTraffic/fleet').stats.spawned > 0, 'pool spawning again after switching on')
    T.eq(main.toggleEnabled(), false, 'toggle turns it off')
    T.eq(main.toggleEnabled(), true, 'toggle turns it on')
  end
  main.releaseTraffic()
  T.ok(not real.taken, 'released')
  setmetatable(_G, nil)
end

return S
