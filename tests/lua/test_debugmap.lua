-- The debug map (debugmap.lua) and the rebuilt debug window (debugui.lua) on the fake engine:
--   * debug mode off costs nothing: the debug modules are never loaded and the recorder keeps nothing
--   * debug mode on: every tab and the map window draw without errors, ImGui stays balanced, the map shows both
--     carriageways, cars in several LODs, the pool, swaps and the physics budget
-- Set HW_MAP_DUMP=<file.json> to write the map's draw calls at a few zooms; tools/render_debugmap.py turns them into
-- the PNG screenshots for the PR (the same paint code as in game, through a recording painter).
local S = {}

local function enc(v)
  local t = type(v)
  if t == 'number' then
    if v ~= v or v == math.huge or v == -math.huge then return '0' end
    return string.format('%.6g', v)
  elseif t == 'string' then return '"' .. v:gsub('[%c"\\]', function(c) return string.format('\\u%04x', c:byte()) end) .. '"'
  elseif t == 'boolean' then return tostring(v)
  elseif t == 'table' then
    if #v > 0 or next(v) == nil then
      local out = {}
      for i = 1, #v do out[i] = enc(v[i]) end
      return '[' .. table.concat(out, ',') .. ']'
    end
    local out = {}
    for k, x in pairs(v) do
      if type(x) ~= 'function' and type(x) ~= 'userdata' then out[#out + 1] = enc(tostring(k)) .. ':' .. enc(x) end
    end
    return '{' .. table.concat(out, ',') .. '}'
  end
  return 'null'
end

local function step(E, main, frames)
  for _ = 1, frames do
    E.frame = E.frame + 1
    local dt = E.dt
    for _, v in pairs(E.vehicles) do
      if v.active then
        if v ~= E.player and v.ai == 'path' and v.aiSpeed then
          local sp = v.vel:length()
          v.vel = v.dir * (sp + math.max(-4 * dt, math.min(2 * dt, math.min(v.aiSpeed, 40) - sp)))
        end
        v.pos = v.pos + v.vel * dt
      end
      if v.resetAt and E.frame >= v.resetAt then v.resetAt = nil; main.onVehicleResetted(v.id) end
    end
    main.onUpdate(dt, dt, dt)
    T.eq(E.imguiDepth.table, 0, 'tables balanced')
    T.eq(E.imguiDepth.win, 0, 'windows balanced')
  end
end

function S.map_and_window_on_fake_engine()
  local E = require('engine_stub')
  local config = require('hwTraffic/config')
  config.t.autoLoad = false
  config.t.debugMode = false
  local main = require('hwTraffic/main')
  local recorder = require('hwTraffic/recorder')
  main.onExtensionLoaded()
  E.player = E.newVehicle(vec3(1.8, 0, 0.5), vec3(0, 1, 0), 27)
  E.spawnTraffic(12)
  E.frame = 0
  step(E, main, 30)
  T.ok(main.buildHere(8000, 3000), 'corridor built: ' .. tostring(main.S.status))
  step(E, main, 60 * 40)
  -- debug off: nothing of the debug tools was loaded or kept
  for _, m in ipairs({ 'debugui', 'debugmap', 'overlays', 'lineup' }) do
    T.eq(package.loaded['hwTraffic/' .. m], nil, m .. ' not loaded with debug mode off')
  end
  T.eq(#recorder.buf, 0, 'recorder keeps nothing with debug mode off')
  T.eq(E.drawOps.ImDrawList_AddLine, nil, 'no map drawn')
  -- debug on, window and map window
  config.t.debugMode, config.t.showUI, config.t.showMap, config.t.showOverlays = true, true, true, true
  step(E, main, 60 * 20)
  local debugui = package.loaded['hwTraffic/debugui']
  local map = package.loaded['hwTraffic/debugmap']
  T.ok(debugui and map, 'debug modules loaded in debug mode')
  T.eq(debugui.lastError, nil, 'no tab errors: ' .. tostring(debugui.lastError))
  T.ok((E.drawOps.ImDrawList_AddLine or 0) > 1000, 'map lines drawn: ' .. tostring(E.drawOps.ImDrawList_AddLine))
  T.ok(#recorder.buf > 10, 'recorder runs in debug mode: ' .. #recorder.buf)
  local sc = map.scene
  T.eq(#sc.roads, 2, 'both carriageways on the map')
  local K = map.K
  -- a moment with a soft body and a pool car (the traffic is random: there may be none for a few seconds)
  local guard = 0
  while guard < 60 * 30 and ((sc.count[K.real] or 0) == 0 or (sc.count[K.parked] or 0) + (sc.count[K.standby] or 0) == 0) do
    guard = guard + 1
    step(E, main, 1)
  end
  T.ok((sc.count[K.real] or 0) > 0, 'soft-body cars on the map: ' .. tostring(sc.count[K.real]))
  T.ok((sc.count[K.puppet] or 0) + (sc.count[K.near] or 0) > 0, 'LOD 0 / LOD 1 cars on the map')
  T.ok((sc.count[K.parked] or 0) + (sc.count[K.standby] or 0) > 0, 'pool vehicles on the map')
  T.ok(sc.budget.cap == config.v.realSlots and sc.budget.bound == sc.count[K.real], 'budget: soft body = bound pool cars')
  T.ok(sc.extent > 3000, 'the whole corridor is in the scene: ' .. sc.extent)
  local swapsWithPos = 0
  for _, r in ipairs(require('hwTraffic/real').swaps) do if r.x then swapsWithPos = swapsWithPos + 1 end end
  T.ok(swapsWithPos > 0, 'swaps carry a position for the map')
  -- hover picks the car under the mouse; describe() names it
  local rec = { n = 0 }
  local function push(...)
    local a = { ... }
    for i, x in ipairs(a) do if type(x) == 'table' then a[i] = { x[1], x[2], x[3], x[4] } end end
    rec.n = rec.n + 1
    rec[rec.n] = a
  end
  local P = {
    line = function(...) push('l', ...) end, circle = function(...) push('c', ...) end,
    disc = function(...) push('d', ...) end, rect = function(...) push('r', ...) end, text = function(...) push('t', ...) end,
  }
  local view = { ox = 0, oy = 0, w = 900, h = 900, scale = 450 / 400, cx = sc.px, cy = sc.py }
  -- a car's screen position: hover there
  local i0
  for i = 1, sc.n do if sc.kind[i] == K.real then i0 = i; break end end
  local hx, hy = 450 + (sc.x[i0] - sc.px) * view.scale, 450 - (sc.y[i0] - sc.py) * view.scale
  local best = map.paint(sc, view, P, { x = hx, y = hy, r = 10 })
  T.ok(best ~= nil, 'hover finds a car')
  local line = map.describe(sc, best)
  T.ok(type(line) == 'string' and #line > 10, 'hover line: ' .. tostring(line))
  -- turning debug mode off again stops the map
  config.t.debugMode = false
  local before = E.drawOps.ImDrawList_AddLine
  step(E, main, 30)
  T.eq(E.drawOps.ImDrawList_AddLine, before, 'nothing drawn after debug mode is off')
  -- screenshots for the PR
  local out = os.getenv('HW_MAP_DUMP')
  if out then
    local shots = {}
    for _, z in ipairs({ { 'near', 150 }, { 'mid', 1000 }, { 'all', 0 } }) do
      rec = { n = 0 }
      local r = z[2] > 0 and z[2] or sc.extent * 1.05
      local v = { ox = 0, oy = 0, w = 900, h = 900, scale = 450 / r, cx = sc.px, cy = sc.py }
      map.paint(sc, v, P, nil)
      local ops = {}
      for i = 1, rec.n do ops[i] = rec[i] end
      shots[#shots + 1] = { name = z[1], radius = r, ops = ops }
    end
    local kinds = {}
    for i, k in ipairs(map.KINDS) do kinds[i] = { label = k.label, col = k.col, n = sc.count[i] or 0 } end
    local f = io.open(out, 'w')
    f:write(enc({ shots = shots, kinds = kinds, budget = sc.budget, extent = sc.extent, groundR = sc.groundR or 0,
      version = config.VERSION }))
    f:close()
    print('      map dump: ' .. out)
  end
end

return S
