-- hwTraffic debugui: the in-game debug window (ImGui), shown only in debug mode (ESC > Traffic > Debug). Tabs:
--   Map        top-down map of everything simulated round the player (debugmap.lua), the physics-car budget, legend
--   Overview   status, cars per LOD with caps and ranges, frame time and our time per module, corridor actions
--   LODs       soft-body slots, next candidates, swaps and the swap switches, the vehicle pool, car inspector
--   Road       per carriageway: demand, queues, the macro cells round the player, the micro windows and blocks
--   Data       where the traffic numbers come from (source, resolution, year, grade), the installed US states
--   Tune       presets, every switch and tunable, world overlays, freeze / isolate / step
--   Tools      one-click scenarios, the recorder (last 10 min, save / replay)
--   Log        recent log lines and events, engine API checks
-- 0.9.3 (owner 2026-12-03, "rebuild and clean up the debug UI"): 14 tabs regrouped into these 8; the M0 probe pack,
-- the GIF capture and the mesh lineup left the window (console: hwTraffic_main.runProbe(id), captureStart(),
-- lineup(d) / lineupClear()).
local config = require('hwTraffic/config')
local diag = require('hwTraffic/diag')
local world = require('hwTraffic/world')
local model = require('hwTraffic/model')
local macro = require('hwTraffic/macro')
local micro = require('hwTraffic/micro')
local real = require('hwTraffic/real')
local recorder = require('hwTraffic/recorder')
local scenarios = require('hwTraffic/scenarios')
local corridorLoad = require('hwTraffic/corridorLoad')
local usdata = require('hwTraffic/usdata')
local debugmap = require('hwTraffic/debugmap')

local M = {}

local im
local ptrs = {}
local open
local recFiles = nil
local packList = nil

-- ------------------------------------------------------------------ small wrappers (ImGui overloads differ by game version)
local function txt(s)
  s = tostring(s)
  if im.TextUnformatted then im.TextUnformatted(s) else im.Text((s:gsub('%%', '%%%%'))) end
end
local function ctxt(c, s)
  if im.TextColored then im.TextColored(im.ImVec4(c[1], c[2], c[3], c[4] or 1), (tostring(s):gsub('%%', '%%%%'))) else txt(s) end
end
local function header(label)
  if im.CollapsingHeader1 then return im.CollapsingHeader1(label) end
  return im.CollapsingHeader(label)
end
local function bptr(key, val)
  local p = ptrs[key]
  if not p then p = im.BoolPtr(val); ptrs[key] = p end
  p[0] = val
  return p
end
local function fptr(key, val)
  local p = ptrs[key]
  if not p then p = im.FloatPtr(val); ptrs[key] = p end
  p[0] = val
  return p
end
local function check(label, tbl, key)
  local p = bptr(label .. key, tbl[key] and true or false)
  if im.Checkbox(label, p) then tbl[key] = p[0] end
end
local openTables = 0
local function table_(id, cols, headers)
  local flags = (im.TableFlags_Borders or 0) + (im.TableFlags_RowBg or 0) + (im.TableFlags_SizingFixedFit or 0)
  if not im.BeginTable(id, cols, flags) then return false end
  openTables = openTables + 1
  for _, h in ipairs(headers) do im.TableSetupColumn(h) end
  im.TableHeadersRow()
  return true
end
local function endTable() im.EndTable(); openTables = openTables - 1 end
local function row(...)
  im.TableNextRow()
  for i = 1, select('#', ...) do
    im.TableNextColumn()
    txt(select(i, ...))
  end
end
local function f1(x) return x and string.format('%.1f', x) or '-' end
local function f2(x) return x and string.format('%.2f', x) or '-' end

local GREEN, RED, YELLOW, GREY = { 0.3, 1, 0.4 }, { 1, 0.35, 0.3 }, { 1, 0.9, 0.3 }, { 0.65, 0.65, 0.65 }

-- ------------------------------------------------------------------ tabs
-- the LOD table walks every car and builds the whole ESC-menu state: 4 times a second is plenty
local ovT, ovSt = -1, nil
local function overview(S, main)
  local f = diag.frame
  local tnow = os.clock()
  if tnow - ovT > 0.25 then ovT = tnow; ovSt = nil end
  if im.Button('Turn the traffic mod off') then main.setEnabled(false); return end
  im.SameLine()
  txt('(hands the traffic back to the game and stops everything; the "Traffic: On/Off" app turns it back on)')
  ctxt(S.W and GREEN or YELLOW, 'Status: ' .. tostring(S.status))
  if S.W then
    local h = model.hour(S.W)
    txt(string.format('Model clock %02d:%02d %s%s   player %s   %s', math.floor(h), math.floor(h % 1 * 60), S.W.dayType,
      S.night and ' (night)' or '',
      S.onCorridor and ('on ' .. tostring(S.playerCw) .. string.format(' s=%.0f m lane %d', S.player.s, S.player.lane))
        or 'OFF the corridor',
      real.taken and ('pool ' .. #real.pool) or 'traffic not taken over'))
    -- each LOD: cap, live range (the count fills nearest first, so the range shrinks in heavy traffic), max range
    ovSt = ovSt or main.uiState()
    local st = ovSt
    if table_('lods', 5, { 'LOD', 'cars now', 'cap', 'range now', 'max range' }) then
      for _, l in ipairs(st.lods) do
        row(l.name, l.now and tostring(l.now) or '-', l.cap and tostring(l.cap) or '-',
          string.format('%.1f km', (l.range or 0) / 1000), string.format('%.1f km', (l.maxRange or 0) / 1000))
      end
      endTable()
    end
  end
  if S.W then
    local info, cw = M.dataHere(S)
    if info then
      ctxt(usdata.GRADE_COLOUR[info.grade] or GREY, string.format('Traffic data on %s: grade %s (%d/100), %s, %s%s',
        cw.name or cw.id, info.grade or '?', info.score or 0, usdata.RES_LABEL[info.res] or tostring(info.res),
        tostring(info.src), info.year and (', ' .. info.year) or ''))
    end
  end
  txt(string.format('Frame %.1f ms   ours %.2f ms (budget %.1f)   auto scale %.1f (%s)   spikes %d', S.frameMs or 0, f.ours or 0,
    config.v.budgetTotal_ms, config.auto.scale, config.auto.reason or '', #f.spikes))
  im.Separator()
  if im.Button('Build corridor here (road graph)') then main.buildHere() end
  im.SameLine()
  if im.Button('Load corridor pack...') then packList = corridorLoad.listPacks() end
  im.SameLine()
  if S.W and im.Button('Unload corridor') then main.unloadCorridor() end
  if packList then
    if #packList == 0 then txt('No packs in /hwTraffic/corridors/ or /settings/hwTraffic/corridors/ (see docs/INSTALL.md)') end
    for _, p in ipairs(packList) do
      if im.Button('Load ' .. p) then main.loadPack(p); packList = nil; break end
    end
  end
  if real.taken then
    if im.Button('Release traffic to the game') then main.releaseTraffic() end
  else
    if im.Button('Take over the game traffic') then main.takeover() end
  end
  im.SameLine()
  if S.W and im.Button('Warm start (from 03:00)') then model.warmStart(S.W, nil, true) end
  im.Separator()
  if table_('budgets', 6, { 'module', 'now ms', 'avg 1s', 'max 1s', 'avg 10s', 'errors' }) then
    local names = {}
    for k in pairs(diag.timers) do names[#names + 1] = k end
    table.sort(names)
    for _, k in ipairs(names) do
      local t = diag.timers[k]
      row(k, f2(t.last), f2(t.avg1), f2(t.max1), f2(t.avg10), tostring(t.errors or 0))
    end
    endTable()
  end
end

local function apiChecks()
  if header('Engine API checks') then
    for k, v in pairs(world.api) do ctxt(v == 'ok' and GREEN or RED, k .. ': ' .. v) end
    txt('BeamNG.Earth API: ' .. (world.earth() and (world.earthReady() and 'ready' or 'present, not ready') or 'not found'))
    local gt = rawget(_G, 'gameplay_traffic')
    local nList = gt and #(gt.getTrafficList and gt.getTrafficList() or {}) or 0
    txt('gameplay_traffic: ' .. (gt and ('state ' .. tostring(gt.getState and gt.getState()) .. ', ' .. nList .. ' cars') or 'not loaded'))
  end
end

local function tiersTab(S)
  local T = S.T
  local st = T.stats
  txt(string.format('Horizon %.1f s (%s)   promotions %d  demotions %d  forced %d  overlaps %d  yields %d  deferred %d',
    T.horizon or 0, T.busy and 'busy' or 'free', st.promotions, st.demotions, st.forced, st.overlaps, st.yields, st.deferred))
  local m, pmo = S.motion, S.playerMotion
  if m and pmo then
    txt(string.format('Motion: %.1f km/h along the road (%s), %.1f m/s sideways   turn %.2f -> %.2f rad/s   slip %.0f deg   steer %.2f (%s)',
      pmo.vs * 3.6, pmo.vs < -1 and 'AGAINST traffic' or 'with traffic', pmo.vl, pmo.omega, pmo.omegaT, math.deg(m.slip or 0),
      m.steer or 0, (m.steerSign or 0) ~= 0 and 'sign learned' or 'sign not learned yet'))
  end
  ctxt(st.misses > 0 and RED or GREEN, string.format('Misses (a car within contact distance and not ' .. config.LOD.real .. '): %d', st.misses))
  ctxt((st.bubbleWait or 0) > 0 and YELLOW or GREEN, string.format(
    'Safety bubble: %d cars in it now   bubble swaps %d   frames a bubble car waited for a slot %d   swaps blocked (no clear space) %d',
    T.nBubble or 0, st.bubble or 0, st.bubbleWait or 0, real.stats.blocked or 0))
  txt(string.format('Parked cars re-parked after the game moved them %d   late takeovers %d   removed from vehicle pool %d   route nodes rejected %d',
    real.stats.reparked or 0, real.stats.lateTakeovers or 0, real.stats.poolRemoved or 0, real.stats.badNodes or 0))
  local gn, ge = require('hwTraffic/ground').summary()
  txt(string.format('Road height profile: %d samples, %d estimated', gn, ge))
  local sb, pk = real.free()
  local counts = {}
  for _, e in ipairs(real.pool) do counts[e.state] = (counts[e.state] or 0) + 1 end
  local parts = {}
  for k, v in pairs(counts) do parts[#parts + 1] = k .. ' ' .. v end
  txt('Vehicle pool: ' .. (#parts > 0 and table.concat(parts, ', ') or 'empty') .. string.format('   (standby %d, parked %d)', sb, pk))
  local rs = real.stats
  local why = {}
  for k, n in pairs(real.badWhy or {}) do why[#why + 1] = k .. ' ' .. n end
  ctxt(((rs.turns or 0) + (rs.swapYaw or 0) > 0) and RED or GREEN, string.format(
    config.LOD.real .. ' cars: swap slews %d   sharp turns %d   lane wander episodes %d   drive mode %s   route nodes rejected: %s',
    rs.swapYaw or 0, rs.turns or 0, rs.wander or 0, tostring(config.t.realDrive), #why > 0 and table.concat(why, ', ') or 'none'))
  if table_('real', 12, { 'vid', 'car', 'state', 's m', 'lane', 'km/h', 'reach s', 'route', 'lane err m', 'lc/min',
    'wander', 'turns' }) then
    for _, e in ipairs(real.pool) do
      local c = e.car
      local w = e.w
      row(tostring(e.vid), c and tostring(c.id) or '-', e.state, c and f1(c.s) or '-', c and tostring(c.lane) or '-',
        c and f1(c.v * 3.6) or '-', c and f1(c.reachT) or '-', e.routeErr or (e.routeKey and 'ok' or '-'),
        w and f1(w.err) or '-', w and tostring(#w.lc) or '-', w and tostring(w.episodes) or '-', tostring(e.turns or 0))
    end
    endTable()
  end
  txt('Next candidates (reach time order):')
  if table_('cands', 7, { 'car', 'tier', 's m', 'lane', 'km/h', 'gap m', 'reach s' }) then
    for i = 1, math.min(15, #(T.candidates or {})) do
      local c = T.candidates[i]
      row(tostring(c.id), c.tier .. (c.yieldTo and ' (yield)' or ''), f1(c.s), tostring(c.lane), f1(c.v * 3.6), f1(c.gap), f2(c.reachT))
    end
    endTable()
  end
end

local function swapsTab()
  local tg = config.t
  txt('Swap A/B switches (applied to the next swaps):')
  check('wheel spin-up', tg, 'swapSpinUp'); im.SameLine()
  check('flip spin sign', tg, 'swapFlipSpin'); im.SameLine()
  check('parking brake release', tg, 'swapBrakeRelease'); im.SameLine()
  check('gear match', tg, 'swapGearMatch')
  txt(string.format('Rotation order: %d (probe P2 sets it)', tg.quatOrder))
  im.SameLine()
  if im.Button('Toggle order') then tg.quatOrder = 3 - tg.quatOrder end
  local s = real.stats
  txt(string.format('binds %d (slow path %d)  releases %d  failed %d  lost %d  route calls %d  speed calls %d',
    s.binds, s.slowBinds, s.releases, s.failed, s.lost, s.routeCalls, s.speedCalls))
  if table_('swaps', 10, { 'dir', 'vid', 'car', 'km/h', 'call ms', 'wait s', 'settle s', 'head err', 'spun', 'prime' }) then
    for i = #real.swaps, math.max(1, #real.swaps - 25), -1 do
      local r = real.swaps[i]
      row(r.dir, tostring(r.vid), tostring(r.car), f1((r.v or 0) * 3.6), f2(r.ms), f2(r.wait), f2(r.settle_s),
        f1(r.maxHeadErrDeg), r.spun and 'SPUN' or (r.settle_s and 'ok' or '-'), tostring(r.prime or ''))
    end
    endTable()
  end
end

local function macroTab(S)
  if not S.W then txt('No corridor.'); return end
  local W = S.W
  local ft = config.t.forceDataTier
  txt(string.format('Data tier: %s', ft > 0 and ('forced to ' .. ft) or 'as built'))
  for k = 0, 4 do
    im.SameLine()
    if im.Button((k == 0 and 'as built' or ('tier ' .. k)) .. '##ft' .. k) then config.t.forceDataTier = k end
  end
  local ts = fptr('timeScale', config.v.timeScale)
  if im.SliderFloat('model time scale', ts, 0, 20, '%.1f') then config.v.timeScale = ts[0] end
  for _, id in ipairs(W.cor.order) do
    local cw, st = W.cor.cways[id], W.mac[id]
    local dem = model.demand(W, cw, model.hour(W))
    if header(string.format('%s (%s): %.1f km, %d cells, tier %s##m%s', cw.name, id, cw.line.length / 1000, st.n,
      tostring(dem.tier), id)) then
      txt(string.format('entry %.0f veh/h   entry queue %.1f veh   ramps %d   in %.0f out %.0f inside %.0f   balance %.2f',
        dem.entry * 3600, st.upQ, #cw.ramps, st.totalIn, st.totalOut, macro.vehicles(st), model.balance(W, id)))
      if cw.demand and cw.demand.provenance then txt('provenance: ' .. tostring(cw.demand.provenance)) end
      local c = cw.cells
      local ms = W.mic[id]
      local centre = (id == S.playerCw and S.player.s) or (ms.sA and (ms.sA + ms.sB) / 2) or 0
      local i0 = math.floor(centre / c.len) + 1
      if table_('cells' .. id, 9, { 'cell', 'km', 'lanes', 'veh/km/l', 'km/h', 'veh/h/l', 'bneck', 'day cap', 'note' }) then
        for i = math.max(1, i0 - 8), math.min(c.n, i0 + 12) do
          local kv, vk, qv = macro.cellView(st, i)
          local note = ''
          if st.windowA and i >= st.windowA and i <= st.windowB then note = 'micro' end
          if i == i0 then note = note .. ' YOU' end
          if (st.block[i] or 0) > 0 then note = note .. ' block' end
          for _, r in ipairs(cw.ramps) do if r.cell == i then note = note .. ' ' .. r.kind .. '-ramp' end end
          row(tostring(i), f1((i - 1) * c.len / 1000), tostring(c.lanes[i]), f1(kv), f1(vk), string.format('%.0f', qv),
            f2(c.bneck[i]), f2(st.dayCap[i]), note)
        end
        endTable()
      end
    end
  end
end

-- the data on the road the player is on (else the first carriageway's start): info, carriageway, s
function M.dataHere(S)
  if not S.W then return nil end
  local cor = S.W.cor
  local id = (S.onCorridor and S.playerCw) or cor.order[1]
  local cw = cor.cways[id]
  local s = (S.onCorridor and S.player and S.player.s) or 0
  return usdata.infoAt(cw, s), cw, s
end

local function kfmt(x) return x and string.format('%d', math.floor(x + 0.5)) or '-' end

local function dataTab(S, main)
  local ok, nStates = corridorLoad.usAvailable()
  if ok then
    local st = {}
    for code, e in pairs(corridorLoad.us().states()) do
      st[#st + 1] = string.format('%s %d km', code, e.km or 0)
    end
    table.sort(st)
    txt(string.format('US highway data: %d states installed (%s)', nStates, table.concat(st, ', ')))
  else
    ctxt(YELLOW, 'No US highway data installed: build it on your PC with tools/build_us.py (docs/US_DATA.md).')
  end
  if im.Button('Load the US highway under me') then main.loadUS(false) end
  im.SameLine()
  if im.Button('Re-read the data files') then corridorLoad.usReload() end
  im.SameLine()
  check('follow the player', config.t, 'usFollow')
  im.SameLine()
  check('quality overlay', config.o, 'quality')
  if S.usWhy then ctxt(GREY, 'Last try: ' .. tostring(S.usWhy)) end
  if not S.W then txt('No corridor.'); return end
  local us, ss = S.cor and S.cor.us, require('hwTraffic/stream').stats
  if us then
    ctxt(GREY, string.format('Window %.1f-%.1f km of %s; moved on %d times in 1 km chunks (last %.1f ms, warming %.1f ms), %d reloads%s',
      us.s0 / 1000, us.s1 / 1000, tostring(us.chain), ss.moves, ss.lastMs, ss.lastWarmMs, ss.reloads,
      S.streamJob and (S.streamJob.done and '; next chunk warm' or '; warming the next chunk') or ''))
  end
  im.Separator()
  local info, cw, s = M.dataHere(S)
  if not info then txt('No data for this road.'); return end
  local nowYear = tonumber(os.date('%Y'))
  local col = usdata.GRADE_COLOUR[info.grade] or GREY
  ctxt(col, string.format('%s at %.2f km%s:  GRADE %s  (%d/100)', cw.name or cw.id, s / 1000,
    S.onCorridor and '' or ' (you are not on the corridor: its start)', info.grade or '?', info.score or 0))
  local pk = info.profKind or 'default'
  if table_('dhere', 2, { 'what', 'value' }) then
    row('source', tostring(info.src))
    row('resolution', usdata.RES_LABEL[info.res] or tostring(info.res))
    row('data year / dates', (info.year and tostring(info.year) or 'unknown') .. (info.date and ('  (' .. info.date .. ')') or ''))
    row('daily volume this way', kfmt(info.dirAadt) .. ' veh/day' .. (info.aadt and ('   (two-way AADT ' .. kfmt(info.aadt) ..
      (info.oneWay and ', one-way section' or '') .. ')') or ''))
    row('hourly profile', (info.profSrc or 'built-in typical profile') .. '  [' .. (usdata.PROF_LABEL[pk] or pk) .. ']')
    if info.fclass then
      row('road class (HPMS)', tostring(info.fclass) .. (info.urban == true and ', urban' or info.urban == false and ', rural' or ''))
    end
    if info.dataLanes then
      local ci = math.max(1, math.min(cw.cells.n, math.floor(s / cw.cells.len) + 1))
      row('lanes', string.format('data %s both ways%s; model %s this way', tostring(info.dataLanes),
        info.dirLanes and (' (' .. info.dirLanes .. ' this way)') or '', tostring(cw.cells.lanes[ci])))
    end
    if info.truckPct then row('trucks', string.format('%.1f %%', info.truckPct)) end
    if info.semiPct then row('semis', string.format('%.1f %%', info.semiPct)) end
    row('score', string.format('resolution %d + profile %d + age %d = %d', usdata.RES_POINTS[info.res] or 0,
      usdata.PROF_POINTS[pk] or 0, usdata.agePoints(info.year, nowYear), info.score or 0))
    endTable()
  end
  txt('Grades: A >= 85, B >= 70, C >= 55, D >= 35, else E.  Resolution: detector 50, AADT 35, borrowed AADT 20, OSM default 5;')
  txt('profile: measured here 25, state TMAS 20, national TMAS 12, built-in 5;  age: 0-2 y 25, 3-5 y 15, 6-10 y 8, else 3.')
  im.Separator()
  for _, id in ipairs(S.W.cor.order) do
    local c = S.W.cor.cways[id]
    local data = c.spec and c.spec.data
    local ch = c.spec and c.spec.chain
    local km = usdata.gradeKm(data)
    local parts = {}
    for _, g in ipairs({ 'A', 'B', 'C', 'D', 'E' }) do if km[g] then parts[#parts + 1] = string.format('%s %.1f', g, km[g]) end end
    local title = string.format('%s (%s): %.1f km%s%s##data%s', c.name or id, id, c.line.length / 1000,
      ch and string.format(', chain %s %.1f-%.1f of %.0f km', tostring(ch.id), ch.s0 / 1000, ch.s1 / 1000, ch.length / 1000) or '',
      #parts > 0 and ('; km by grade: ' .. table.concat(parts, ', ')) or '', id)
    if header(title) then
      if c.demand and c.demand.provenance then txt('entry demand: ' .. tostring(c.demand.provenance)) end
      if data and data.runs and #data.runs > 0 then
        if table_('runs' .. id, 6, { 'from km', 'to km', 'grade', 'resolution', 'veh/day', 'source' }) then
          for _, r in ipairs(data.runs) do
            local i = data.infos[r[3] + 1] or {}
            local here = id == S.playerCw and S.player and S.player.s >= r[1] and S.player.s <= r[2]
            row(f1(r[1] / 1000) .. (here and ' YOU' or ''), f1(r[2] / 1000), (i.grade or '?') .. ' ' .. tostring(i.score or ''),
              tostring(i.res), kfmt(i.dirAadt), tostring(i.src))
          end
          endTable()
        end
      else
        txt('No data runs (a corridor pack or the road graph): one data tier for the whole carriageway.')
      end
      local nr = 0
      for _, r in ipairs(c.ramps) do if r.fromData then nr = nr + 1 end end
      if nr > 0 and table_('ramps' .. id, 4, { 'km', 'ramp', 'from the data', 'share / split' }) then
        for _, r in ipairs(c.ramps) do
          if r.fromData then
            row(f1(r.s / 1000), r.kind .. ' ' .. tostring(r.name), r.fromData, f2(r.kind == 'on' and r.share or r.split))
          end
        end
        endTable()
      end
    end
  end
end

local function nearestCar(S)
  local cam = world.camera()
  local best, bd
  for _, id in ipairs(S.W.cor.order) do
    local ms = S.W.mic[id]
    for _, c in ipairs(ms.cars) do
      if c.tier ~= 'player' then
        local x, y = micro.pose(ms, c, S.W.alpha)
        local d = (x - cam.x) ^ 2 + (y - cam.y) ^ 2
        if not bd or d < bd then best, bd = c, d end
      end
    end
  end
  return best
end

local function microWindows(S)
  for _, id in ipairs(S.W.cor.order) do
    local ms = S.W.mic[id]
    local s = ms.stats
    txt(string.format('%s: micro window %s, %d cars   in %d  ramp in %d  exits %d  out %d  spawned %d  returned %d'
      .. '  lane changes %d  capped %d  forced merges %d',
      id, ms.sA and string.format('%.0f-%.0f m', ms.sA, ms.sB) or 'none', #ms.cars, s.inserted, s.rampIn, s.exited,
      s.leftWindow, s.spawned, s.returned, s.lc, s.capped, s.forcedMerge))
    for _, b in ipairs(ms.blocks) do txt(string.format('   block lane %d %.0f-%.0f m', b.lane, b.s0, b.s1)) end
  end
end

-- the inspected car (nearest the camera, or right-clicked on the map): every plain field, a marker over it
local function inspector(S)
  if not S.W then return end
  if im.Button('Inspect the car nearest the camera') then local c = nearestCar(S); M.inspectId = c and c.id end
  im.SameLine()
  if im.Button('Stop inspecting') then M.inspectId = nil end
  im.SameLine()
  ctxt(GREY, '(or right-click a car on the map)')
  if not M.inspectId then return end
  local car
  for _, id in ipairs(S.W.cor.order) do
    for _, c in ipairs(S.W.mic[id].cars) do if c.id == M.inspectId then car = c end end
  end
  if not car then txt('car ' .. M.inspectId .. ' has left the micro model'); return end
  local keys = {}
  for k, v in pairs(car) do if type(v) ~= 'table' or k == 'color' then keys[#keys + 1] = k end end
  table.sort(keys)
  if table_('insp', 2, { 'field', 'value' }) then
    for _, k in ipairs(keys) do
      local v = car[k]
      if type(v) == 'number' then v = string.format('%.3f', v) elseif type(v) == 'table' then v = table.concat(v, ', ') end
      row(k, tostring(v))
    end
    endTable()
  end
  local x, y, z = micro.pose(S.W.mic[car.cwId], car, S.W.alpha)
  world.drawSphere(x, y, z + 3.5, 0.6, { 1, 0, 1, 0.9 })
end

local ISOLATE_LABEL = { none = 'none', real = 'LOD Soft Body', near = 'LOD 0', puppets = 'LOD 1', impostors = 'LOD 2',
  macro = 'LOD 4' }
local OVERLAY_LABEL = { tiers = 'LOD colours (green Soft Body, cyan LOD 0, blue LOD 1, grey LOD 3)' }
local CHOICES = { isolate = { 'none', 'real', 'near', 'puppets', 'impostors', 'macro' }, takeoverMode = { 'remove', 'protect' },
  realDrive = { 'path', 'pathNoAvoid', 'traffic' } }

local function configTab(main)
  txt('Preset:')
  for _, name in ipairs({ 'Low', 'Medium', 'High' }) do
    im.SameLine()
    if im.Button(name .. (config.preset == name and ' *' or '')) then config.applyPreset(name) end
  end
  im.SameLine()
  if im.Button('Save settings') then main.saveConfig() end
  check('auto mode (trim ' .. config.LOD.puppet .. ' / ' .. config.LOD.impostor .. ' to the frame-time target)', config.v, 'autoEnabled')
  if header('Switches') then
    local keys = {}
    for k in pairs(config.t) do keys[#keys + 1] = k end
    table.sort(keys)
    for _, k in ipairs(keys) do
      local v = config.t[k]
      if type(v) == 'boolean' then check(k, config.t, k)
      elseif CHOICES[k] then
        txt(k .. ':')
        for _, o in ipairs(CHOICES[k]) do
          im.SameLine()
          local lbl = k == 'isolate' and ISOLATE_LABEL[o] or o
          if im.Button(lbl .. (v == o and ' *' or '') .. '##' .. k .. o) then config.t[k] = o end
        end
      end
    end
  end
  if header('Tunables') then
    local keys = {}
    for k, v in pairs(config.v) do if type(v) == 'number' then keys[#keys + 1] = k end end
    table.sort(keys)
    for _, k in ipairs(keys) do
      local p = fptr('v' .. k, config.v[k])
      if im.InputFloat(k, p, 0, 0, '%.3f') then config.v[k] = p[0] end
    end
  end
end

local function overlaysTab()
  for _, k in ipairs({ 'tiers', 'reach', 'swaps', 'macro', 'micro', 'routes', 'overlap', 'quality' }) do
    check(OVERLAY_LABEL[k] or k, config.o, k)
  end
  check('show overlays', config.t, 'showOverlays')
  im.Separator()
  txt('Freeze:')
  for _, k in ipairs({ 'freezeMacro', 'freezeMicro', 'freezeTiers', 'noPromotions', 'noDemotions', 'freezeRoutes',
    'freezeImpostors', 'densityCap' }) do
    check(k, config.t, k)
  end
  if im.Button('Step the micro model once') then config.t.stepOnce = true end
  txt('Isolate one tier:')
  for _, o in ipairs(CHOICES.isolate) do
    im.SameLine()
    local lbl = ISOLATE_LABEL[o] or o
    if im.Button(lbl .. (config.t.isolate == o and ' *' or '') .. '##iso' .. o) then config.t.isolate = o end
  end
end

local function scenariosTab(main)
  txt('Drive on the corridor, then pick one (acts around you):')
  for _, s in ipairs(scenarios.list) do
    if im.Button(s.name .. '##sc' .. s.id) then
      local ok, res = main.scenario(s.id)
      M.lastScenario = (ok and 'OK ' or 'FAILED ') .. tostring(res)
    end
    im.SameLine()
    ctxt(GREY, s.desc)
  end
  if M.lastScenario then txt(M.lastScenario) end
end

local function recorderTab(S)
  check('recording (last 10 min, 2 snapshots/s)', recorder, 'on')
  txt(string.format('%d snapshots in memory', #recorder.buf))
  if S.W and im.Button('Save recording') then
    local name = os.date('rec_%Y%m%d_%H%M%S.json')
    local ok = world.writeJson(world.userPath('recordings/' .. name), recorder.export(S.W, { status = S.status }))
    M.recMsg = ok and ('saved settings/hwTraffic/recordings/' .. name) or 'save failed'
    diag.event('recording', { file = name })
  end
  im.SameLine()
  if im.Button('List recordings') then recFiles = world.findFiles(world.userPath('recordings/'), '*.json') end
  if M.recMsg then txt(M.recMsg) end
  for _, f in ipairs(recFiles or {}) do
    if im.Button('Replay ' .. f) then
      local data = world.readJson(f)
      M.recMsg = recorder.startReplay(data) and ('replaying ' .. f .. ' (ghost boxes in the world)') or 'not a recording'
    end
  end
  local r = recorder.replay
  if r then
    txt(string.format('Replay: snapshot %d of %d, model t %.1f s, LOD Soft Body %d, LOD 1 %d', r.idx, #r.snaps, r.t,
      r.snaps[r.idx].nReal or 0, r.snaps[r.idx].nPuppets or 0))
    if im.Button(r.playing and 'Pause' or 'Play') then r.playing = not r.playing end
    im.SameLine()
    if im.Button('Restart') then recorder.seek(0) end
    im.SameLine()
    if im.Button('Stop replay') then recorder.stopReplay() end
    local p = fptr('seek', (r.idx - 1) / math.max(1, #r.snaps - 1))
    if im.SliderFloat('position', p, 0, 1, '%.3f') then recorder.seek(p[0]) end
    recorder.replayStep(diag.frame.ms / 1000)
  end
end

local function logTab()
  txt('Logs: settings/hwTraffic/logs/log.jsonl and events.jsonl (in the user folder)')
  if header('Log (newest last)') then
    for _, l in ipairs(diag.recentLog(40)) do
      if l then ctxt(l.lvl == 'E' and RED or l.lvl == 'W' and YELLOW or GREY, string.format('%s %s: %s', l.lvl, l.mod, l.msg)) end
    end
  end
  if header('Events (newest last)') then
    for _, e in ipairs(diag.recentEvents(30)) do if e then txt(diag.json(e)) end end
  end
end

-- ------------------------------------------------------------------ Map
local LAYER_LABEL = {
  { 'roads', 'roads & cells' }, { 'ground', 'Earth ground' }, { 'rings', 'LOD ranges' }, { 'cars', 'model cars' },
  { 'lod3', config.LOD.micro }, { 'pool', 'standby / parked' }, { 'world', 'game traffic' }, { 'swaps', 'swaps' },
  { 'labels', 'labels' },
}

local function legendDot(c)
  local dl = im.GetWindowDrawList and im.GetWindowDrawList()
  if dl and im.ImDrawList_AddCircleFilled and im.GetCursorScreenPos then
    local p = im.GetCursorScreenPos()
    im.ImDrawList_AddCircleFilled(dl, im.ImVec2(p.x + 5, p.y + 8), 4.5, debugmap.u32(c), 8)
  end
  if im.Dummy then im.Dummy(im.ImVec2(12, 14)) end
  im.SameLine()
end

-- the map's controls and legend (above and below the map)
local function mapControls()
  txt('Zoom:')
  for _, r in ipairs(debugmap.ZOOMS) do
    im.SameLine()
    local lbl = r >= 1000 and string.format('%g km', r / 1000) or string.format('%d m', r)
    if im.Button(lbl .. (debugmap.radius == r and ' *' or '') .. '##z' .. r) then debugmap.radius = r end
  end
  im.SameLine()
  if im.Button('all' .. (debugmap.radius == 0 and ' *' or '') .. '##zall') then debugmap.radius = 0 end
  im.SameLine()
  if im.Button('centre on me') then debugmap.panX, debugmap.panY = 0, 0 end
  im.SameLine()
  ctxt(GREY, 'wheel zoom, drag pan, double-click re-centre, right-click a car to inspect it')
  for i, l in ipairs(LAYER_LABEL) do
    if i > 1 then im.SameLine() end
    check(l[2] .. '##ml', debugmap.layers, l[1])
  end
end

local function mapLegend(S)
  local sc = debugmap.scene
  local b = sc.budget
  if b.cap then
    txt(string.format('Physics cars: %d of %d   (soft body %d, standby %d, game traffic %d%s; parked off %d; pool %d)',
      b.active, b.cap, b.bound, b.standby, b.world, b.worldTarget and string.format(' of %d wanted', b.worldTarget) or '',
      b.parked, b.pool))
    debugmap.budgetBar(320)
  end
  local n = 0
  for i, k in ipairs(debugmap.KINDS) do
    if n > 0 then im.SameLine() end
    n = n + 1
    legendDot(k.col)
    txt(string.format('%s %d', k.label, sc.count[i] or 0))
    if n == 5 then n = 0 end
  end
  local sw = sc.swaps
  local nIn, nOut = 0, 0
  for i = 1, sw.n do if sw.dir[i] == 'in' then nIn = nIn + 1 else nOut = nOut + 1 end end
  ctxt(GREY, string.format('Roads: colour = speed against free flow (green free, red stopped), width = density; pale band = '
    .. 'micro window.  Swaps in the last %d s: %d to soft body (green rings), %d back (red).  Simulated area %.1f km round you.',
    debugmap.SWAP_SHOW_S, nIn, nOut, sc.extent / 1000))
  if sc.groundR then ctxt(GREY, string.format('Earth ground loaded out to %.0f m along the roads (green ticks; red = not loaded)', sc.groundR)) end
  if not S.W then ctxt(YELLOW, 'No corridor loaded: only the player, our pool and the game traffic are on the map.') end
end

M.LEGEND_H = 112   -- px kept under the map for the legend

local function mapTab(S)
  mapControls()
  local line, clicked = debugmap.drawIn(S, M.LEGEND_H)
  if clicked then M.inspectId = clicked end
  mapLegend(S)
  return line
end

-- the map in a window of its own (Map tab > "own window", or hwTraffic_main.toggleMap())
local mapOpen
function M.drawMapWindow(S)
  im = im or ui_imgui
  if not im then return end
  mapOpen = mapOpen or im.BoolPtr(true)
  mapOpen[0] = true
  if im.SetNextWindowSize and im.ImVec2 then im.SetNextWindowSize(im.ImVec2(620, 700), im.Cond_FirstUseEver or 4) end
  if im.Begin('hwTraffic map###hwTrafficMap', mapOpen) then
    openTables = 0
    local ok, err = pcall(mapTab, S)
    while openTables > 0 do endTable() end
    if not ok then M.lastError = 'map: ' .. tostring(err); ctxt(RED, 'map error: ' .. tostring(err)) end
  end
  im.End()
  if not mapOpen[0] then config.t.showMap = false end
end

-- ------------------------------------------------------------------ grouped tabs
local function lodsTab(S)
  tiersTab(S)
  if header('Swaps') then swapsTab() end
  if header('Car inspector') then inspector(S) end
end

local function roadTab(S)
  if not S.W then txt('No corridor.'); return end
  microWindows(S)
  im.Separator()
  macroTab(S)
end

local function tuneTab(main)
  configTab(main)
  if header('World overlays, freeze, isolate') then overlaysTab() end
end

local function toolsTab(S, main)
  if header('Scenarios') then scenariosTab(main) end
  if header('Recorder') then recorderTab(S) end
end

local function logAll()
  logTab()
  apiChecks()
end

local function mapInTab(S)
  check('in its own window', config.t, 'showMap')
  if config.t.showMap then txt('The map is in its own window.'); return end
  im.SameLine()
  mapTab(S)
end

local tabs, curS, curMain
function M.draw(S, main)
  im = im or ui_imgui
  if not im then return end
  open = open or im.BoolPtr(true)
  open[0] = true
  if im.SetNextWindowSize and im.ImVec2 then im.SetNextWindowSize(im.ImVec2(760, 560), im.Cond_FirstUseEver or 4) end
  if im.Begin('hwTraffic ' .. config.VERSION .. '###hwTraffic', open) then
    if im.BeginTabBar('hwtabs') then
      curS, curMain = S, main
      tabs = tabs or {   -- built once (closures read curS / curMain): no table or closure garbage per frame
        { 'Map', function() mapInTab(curS) end }, { 'Overview', function() overview(curS, curMain) end },
        { 'LODs', function() lodsTab(curS) end }, { 'Road', function() roadTab(curS) end },
        { 'Data', function() dataTab(curS, curMain) end }, { 'Tune', function() tuneTab(curMain) end },
        { 'Tools', function() toolsTab(curS, curMain) end }, { 'Log', logAll },
      }
      for _, t in ipairs(tabs) do
        if im.BeginTabItem(t[1]) then
          openTables = 0
          local ok, err = pcall(t[2])
          -- an error inside a table must not leave it open (ImGui asserts on unbalanced Begin/End)
          while openTables > 0 do endTable() end
          if not ok then M.lastError = t[1] .. ': ' .. tostring(err); ctxt(RED, 'tab error: ' .. tostring(err)) end
          im.EndTabItem()
        end
      end
      im.EndTabBar()
    end
  end
  im.End()
  if not open[0] then config.t.showUI = false end
end

return M
