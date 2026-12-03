-- hwTraffic debugmap: a top-down map of everything the mod simulates, centred on the player (debug window > Map, or
-- its own window). Owner 2026-12-03: "a debug window that shows off the entirety of the current traffic simulated
-- area with you at the center ... understand what is happening behind the scenes".
--
-- What it draws (each layer has a switch, M.layers):
--   roads    every loaded carriageway, cut into its macro cells: colour = speed against free flow (green free, red
--            jammed), width = density per lane. The micro windows (where cars are simulated one by one) are a pale
--            band under the road.
--   ground   where BeamNG.Earth has ground to stand on (ground.lua's far rays every 200 m): a green tick where the
--            ground is loaded, a red one where a ray found only the placeholder; a ring at the farthest loaded tick
--   rings    the LOD ranges now (LOD 0, LOD 1, LOD 2, soft-body candidates)
--   cars     every model car by LOD (soft body, LOD 0, LOD 1, LOD 2 drawn, LOD 3 simulated only), wrecks
--   pool     our physics vehicles that are not driving: standby (active, out of sight) and parked (switched off)
--   world    the game's own traffic cars (not ours: off-highway world traffic)
--   swaps    the swaps of the last 10 s: a green ring where a car went soft body, red where one went back
--
-- Cost: nothing unless the debug mode is on AND the map is showing. main.lua requires this file only in debug mode,
-- and the scene is rebuilt at most 10 times a second (M.REBUILD_S) into reused arrays.
--
-- Split so the tests can see it: M.build(S) gathers the scene (plain numbers), M.paint(scene, view, painter) turns it
-- into screen primitives through a painter (ImGui draw list in game, a recorder in tests/lua/test_debugmap.lua and
-- tools/render_debugmap.py, which make the PR screenshots from the same code).
local config = require('hwTraffic/config')
local world = require('hwTraffic/world')
local geo = require('hwTraffic/geo')
local micro = require('hwTraffic/micro')
local real = require('hwTraffic/real')
local ground = require('hwTraffic/ground')

local M = {}

M.REBUILD_S = 0.1
M.SWAP_SHOW_S = 10
M.ZOOMS = { 150, 400, 1000, 3000, 10000 }   -- radius shown (m) for the zoom buttons; 0 = fit everything
M.layers = { roads = true, ground = true, rings = true, cars = true, lod3 = true, pool = true, world = true, swaps = true,
  labels = true }

-- kinds of dots, nearest LOD first (index = kind code in the scene arrays)
M.KINDS = {
  { key = 'real', label = config.LOD.real, col = { 0.2, 0.95, 0.3, 1 } },
  { key = 'near', label = config.LOD.near, col = { 0.1, 0.9, 0.95, 1 } },
  { key = 'puppet', label = config.LOD.puppet, col = { 0.35, 0.55, 1, 1 } },
  { key = 'lod2', label = config.LOD.impostor, col = { 1, 0.72, 0.2, 1 } },
  { key = 'lod3', label = config.LOD.micro .. ' (not drawn)', col = { 0.55, 0.55, 0.62, 0.8 } },
  { key = 'standby', label = 'standby (physics, hidden)', col = { 0.8, 0.5, 1, 1 } },
  { key = 'parked', label = 'parked (switched off)', col = { 0.62, 0.47, 0.32, 1 } },
  { key = 'world', label = 'game traffic (not ours)', col = { 1, 0.35, 0.8, 1 } },
  { key = 'wreck', label = 'wreck', col = { 1, 0.2, 0.15, 1 } },
}
local K = {}
for i, k in ipairs(M.KINDS) do K[k.key] = i end
M.K = K

local COL = {
  bg = { 0.07, 0.08, 0.1, 1 }, grid = { 1, 1, 1, 0.06 }, window = { 1, 1, 1, 0.13 }, player = { 1, 1, 1, 1 },
  groundOk = { 0.3, 0.85, 0.4, 0.55 }, groundNo = { 0.9, 0.25, 0.2, 0.55 }, groundRing = { 0.3, 0.85, 0.4, 0.35 },
  ring = { 1, 1, 1, 0.22 }, text = { 0.85, 0.87, 0.9, 1 }, dim = { 0.6, 0.62, 0.66, 1 },
  swapIn = { 0.2, 1, 0.35, 1 }, swapOut = { 1, 0.3, 0.25, 1 }, hover = { 1, 1, 0.3, 1 },
}
M.COL = COL

-- ------------------------------------------------------------------ scene
-- Reused between rebuilds: no per-frame garbage. Cars are parallel arrays (x, y, heading x/y, length, kind, ref).
local scene = {
  t = -1, px = 0, py = 0, pdx = 0, pdy = 1, hasPlayer = false,
  n = 0, x = {}, y = {}, hx = {}, hy = {}, len = {}, kind = {}, ref = {},
  roads = {},       -- per carriageway: { id, name, n, x = {}, y = {}, spd = {} 0..1, dens = {} veh/km/lane, win = {} bool }
  groundPts = { n = 0, x = {}, y = {}, ok = {} }, groundR = nil,
  rings = {},       -- { r, label }
  swaps = { n = 0, x = {}, y = {}, dir = {}, age = {} },
  count = {}, extent = 0,
  budget = {},
}
M.scene = scene

local roadCache = setmetatable({}, { __mode = 'k' })   -- cw.line -> { s = {} } sample points along the line

-- sample points along a carriageway: every cell boundary, and every 100 m inside a cell (curves stay curves)
local function roadSamples(cw)
  local c = roadCache[cw.line]
  if c and c.cells == cw.cells then return c end
  c = { cells = cw.cells, s = {}, cell = {}, x = {}, y = {} }
  local cells = cw.cells
  local L = cw.line.length
  local n = 0
  for i = 1, cells.n do
    local s0 = (i - 1) * cells.len
    local s1 = math.min(L, i * cells.len)
    local k = math.max(1, math.ceil((s1 - s0) / 100))
    for j = 0, k - 1 do
      n = n + 1
      c.s[n], c.cell[n] = s0 + (s1 - s0) * j / k, i
    end
  end
  n = n + 1
  c.s[n], c.cell[n] = L, cells.n
  for i = 1, n do c.x[i], c.y[i] = geo.sample(cw.line, c.s[i], 0) end
  c.n = n
  roadCache[cw.line] = c
  return c
end

local function vehXY(vid)
  local veh = world.getObj(vid)
  if not veh then return nil end
  local ok, p, d = pcall(function() return veh:getPosition(), veh:getDirectionVector() end)
  if not ok or not p then return nil end
  return p.x, p.y, d and d.x or 0, d and d.y or 1
end

local function add(kind, x, y, hx, hy, len, ref)
  local i = scene.n + 1
  scene.n = i
  scene.x[i], scene.y[i], scene.hx[i], scene.hy[i], scene.len[i], scene.kind[i], scene.ref[i] = x, y, hx, hy, len, kind, ref
  scene.count[kind] = (scene.count[kind] or 0) + 1
end

local function dist(x, y) return math.sqrt((x - scene.px) ^ 2 + (y - scene.py) ^ 2) end

-- S = main.S. Fills M.scene; cheap enough at 10 Hz with a few thousand cars.
function M.build(S)
  scene.t = world.now()
  for k in pairs(scene.count) do scene.count[k] = nil end
  scene.n = 0
  -- the centre: the player's car, else the camera
  local veh = S.playerVeh or world.playerVehicle()
  local cam = world.camera()
  if veh then
    local ok, p, d = pcall(function() return veh:getPosition(), veh:getDirectionVector() end)
    if ok and p then scene.px, scene.py, scene.pdx, scene.pdy, scene.hasPlayer = p.x, p.y, d.x, d.y, true end
  else
    scene.px, scene.py, scene.pdx, scene.pdy, scene.hasPlayer = cam.x, cam.y, cam.fx, cam.fy, false
  end
  local extent = 0
  local W = S.W
  -- roads and macro cells
  local nr = 0
  if W then
    for _, id in ipairs(W.cor.order) do
      local cw, st, ms = W.cor.cways[id], W.mac[id], W.mic[id]
      local rs = roadSamples(cw)
      nr = nr + 1
      local r = scene.roads[nr]
      if not r then r = { x = {}, y = {}, spd = {}, dens = {}, win = {} }; scene.roads[nr] = r end
      r.id, r.name, r.n = id, cw.name, rs.n
      local cells = cw.cells
      for i = 1, rs.n do
        local ci = rs.cell[i]
        r.x[i], r.y[i] = rs.x[i], rs.y[i]
        local vf = cells.vf[ci] or 30
        r.spd[i] = math.max(0, math.min(1, (st.v[ci] or vf) / math.max(1, vf)))
        r.dens[i] = (st.k[ci] or 0) * 1000 / math.max(1, cells.lanes[ci] or 1)
        local s = rs.s[i]
        r.win[i] = (ms.sA and s >= ms.sA and s <= ms.sB) and true or false
        local d = dist(rs.x[i], rs.y[i])
        if d > extent then extent = d end
      end
    end
  end
  for i = nr + 1, #scene.roads do scene.roads[i] = nil end
  scene.extent = extent
  -- the Earth ground along the roads (ground.lua far rays)
  local gp = scene.groundPts
  gp.n = 0
  local gR = nil
  if W then
    for _, id in ipairs(W.cor.order) do
      local cw = W.cor.cways[id]
      local f = ground.far[id]
      if f and f.line == cw.line then
        for i, z in pairs(f.z) do
          local x, y = geo.sample(cw.line, i * ground.FAR_STEP, 0)
          local n = gp.n + 1
          gp.n = n
          gp.x[n], gp.y[n], gp.ok[n] = x, y, z and true or false
          if z then local d = dist(x, y); if not gR or d > gR then gR = d end end
        end
      end
    end
  end
  scene.groundR = gR
  -- LOD rings: what the LODs reach now (uiState's table, without building the whole of it)
  local v = config.v
  local imp = package.loaded['hwTraffic/impostors']
  local rings = scene.rings
  for i = #rings, 1, -1 do rings[i] = nil end
  local T = S.T or {}
  if (T.nearFarthest or 0) > 0 then rings[#rings + 1] = { r = T.nearFarthest, label = config.LOD.near } end
  if (T.puppetFarthest or 0) > 0 then rings[#rings + 1] = { r = T.puppetFarthest, label = config.LOD.puppet } end
  if imp and (imp.stats.range or 0) > 0 then rings[#rings + 1] = { r = imp.stats.range, label = config.LOD.impostor } end
  if v.candidateRange_m then rings[#rings + 1] = { r = v.candidateRange_m, label = 'soft body reach' } end
  -- model cars
  local impRange = imp and imp.stats.range or v.impostorRangeDay_m or 0
  if W then
    local alpha = W.alpha
    for _, id in ipairs(W.cor.order) do
      local ms = W.mic[id]
      for _, c in ipairs(ms.cars) do
        if c.tier ~= 'player' then
          local x, y, _, dx, dy = micro.pose(ms, c, alpha)
          local kind
          if c.wrecked then kind = K.wreck
          elseif c.tier == 'real' then kind = K.real
          elseif c.tier == 'near' then kind = K.near
          elseif c.tier == 'puppet' then kind = K.puppet
          elseif dist(x, y) <= impRange then kind = K.lod2
          else kind = K.lod3 end
          if c.tier == 'real' and c.vid then
            -- a soft body: where the physics car really is
            local vx, vy, vdx, vdy = vehXY(c.vid)
            if vx then x, y, dx, dy = vx, vy, vdx, vdy end
          end
          add(kind, x, y, dx, dy, c.len or 4.6, c)
        end
      end
    end
  end
  -- our physics vehicles not driving: standby and parked
  local nStandby, nParked, nBound = 0, 0, 0
  for _, e in ipairs(real.pool) do
    if e.state == 'bound' then nBound = nBound + 1
    elseif e.state == 'standby' or e.state == 'parked' then
      if e.state == 'standby' then nStandby = nStandby + 1 else nParked = nParked + 1 end
      local x, y, dx, dy = vehXY(e.vid)
      if x then add(e.state == 'standby' and K.standby or K.parked, x, y, dx, dy, 4.6, e) end
    end
  end
  -- the game's own traffic that is not ours (world traffic off the highways, PR 26)
  local nWorld = 0
  local gt = rawget(_G, 'gameplay_traffic')
  if gt and gt.getTrafficList then
    local ok, list = pcall(gt.getTrafficList)
    if ok and type(list) == 'table' then
      for _, vid in ipairs(list) do
        if not real.byVid[vid] then
          local x, y, dx, dy = vehXY(vid)
          if x then nWorld = nWorld + 1; add(K.world, x, y, dx, dy, 4.6, vid) end
        end
      end
    end
  end
  -- the physics budget (Aidan: never more than 10 physics cars)
  local b = scene.budget
  b.bound, b.standby, b.parked, b.world, b.pool = nBound, nStandby, nParked, nWorld, #real.pool
  b.cap = v.realSlots or 10
  b.active = nBound + nStandby + nWorld
  local wt = package.loaded['hwTraffic/worldtraffic']
  b.worldTarget = wt and wt.target or nil
  -- swaps of the last few seconds
  local sw = scene.swaps
  sw.n = 0
  local now = world.now()
  for i = #real.swaps, 1, -1 do
    local r = real.swaps[i]
    local age = now - (r.t or 0)
    if age > M.SWAP_SHOW_S then break end
    if r.x then
      local n = sw.n + 1
      sw.n = n
      sw.x[n], sw.y[n], sw.dir[n], sw.age[n] = r.x, r.y, r.dir, age
    end
  end
  return scene
end

-- ------------------------------------------------------------------ paint
-- view = { ox, oy (screen top-left), w, h, scale (px per m), cx, cy (world point at the centre) }
-- painter: line(x1,y1,x2,y2,col,th), circle(x,y,r,col,th), disc(x,y,r,col), rect(x0,y0,x1,y1,col), text(x,y,col,s)
local function speedCol(f, a)
  -- red (stopped) -> yellow -> green (free flow)
  if f < 0.5 then return 1, 0.2 + f * 1.4, 0.15, a end
  return 1 - (f - 0.5) * 1.6, 0.9, 0.2, a
end
M.speedCol = speedCol

-- reused colour tables for the cell colours (a painter must copy what it keeps)
local tmpCol = { 0, 0, 0, 1 }

local function niceStep(m)
  local p = 10 ^ math.floor(math.log10(m))
  for _, k in ipairs({ 1, 2, 5, 10 }) do if p * k >= m then return p * k end end
  return p * 10
end
M.niceStep = niceStep

function M.paint(sc, view, P, hover)
  local s, ox, oy, w, h = view.scale, view.ox, view.oy, view.w, view.h
  local mx, my = ox + w / 2, oy + h / 2
  local cx, cy = view.cx, view.cy
  local function X(x) return mx + (x - cx) * s end
  local function Y(y) return my - (y - cy) * s end
  local function inView(x, y, pad) return x >= ox - pad and x <= ox + w + pad and y >= oy - pad and y <= oy + h + pad end
  local L = M.layers
  P.rect(ox, oy, ox + w, oy + h, COL.bg)
  -- grid: one line per nice distance (about 80 px)
  local step = niceStep(80 / s)
  local gx0 = math.floor((cx - w / 2 / s) / step) * step
  for gx = gx0, cx + w / 2 / s, step do P.line(X(gx), oy, X(gx), oy + h, COL.grid, 1) end
  local gy0 = math.floor((cy - h / 2 / s) / step) * step
  for gy = gy0, cy + h / 2 / s, step do P.line(ox, Y(gy), ox + w, Y(gy), COL.grid, 1) end
  -- roads: micro window band, then the cells
  if L.roads then
    for _, r in ipairs(sc.roads) do
      local wb = math.min(16, math.max(6, 22 * s))
      for i = 1, r.n - 1 do
        if r.win[i] and r.win[i + 1] then
          local x1, y1, x2, y2 = X(r.x[i]), Y(r.y[i]), X(r.x[i + 1]), Y(r.y[i + 1])
          if inView(x1, y1, 50) or inView(x2, y2, 50) then P.line(x1, y1, x2, y2, COL.window, wb) end
        end
      end
    end
    for _, r in ipairs(sc.roads) do
      for i = 1, r.n - 1 do
        local x1, y1, x2, y2 = X(r.x[i]), Y(r.y[i]), X(r.x[i + 1]), Y(r.y[i + 1])
        if inView(x1, y1, 50) or inView(x2, y2, 50) then
          -- 2 px to the right of the direction of travel: the two carriageways stay apart when zoomed out
          local dx, dy = x2 - x1, y2 - y1
          local l = math.sqrt(dx * dx + dy * dy)
          local offx, offy = 0, 0
          if l > 0.01 then offx, offy = -dy / l * 2.5, dx / l * 2.5 end
          tmpCol[1], tmpCol[2], tmpCol[3], tmpCol[4] = speedCol(r.spd[i], 0.95)
          local th = 1.5 + math.min(5, r.dens[i] / 12)
          P.line(x1 + offx, y1 + offy, x2 + offx, y2 + offy, tmpCol, th)
        end
      end
      if L.labels and r.n > 1 then
        local x, y = X(r.x[1]), Y(r.y[1])
        if inView(x, y, 0) then P.text(x + 4, y + 2, COL.dim, (r.name or r.id) .. ' start') end
      end
    end
  end
  -- Earth ground ticks and how far it reaches
  if L.ground then
    local gp = sc.groundPts
    for i = 1, gp.n do
      local x, y = X(gp.x[i]), Y(gp.y[i])
      if inView(x, y, 4) then P.disc(x, y, 2, gp.ok[i] and COL.groundOk or COL.groundNo) end
    end
    if sc.groundR then
      P.circle(X(sc.px), Y(sc.py), sc.groundR * s, COL.groundRing, 1)
      if L.labels then
        P.text(X(sc.px) + sc.groundR * s * 0.71 + 3, Y(sc.py) + sc.groundR * s * 0.71, COL.groundOk,
          string.format('Earth ground %.0f m', sc.groundR))
      end
    end
  end
  -- LOD rings
  if L.rings then
    for i, rg in ipairs(sc.rings) do
      local rp = rg.r * s
      if rp > 6 and rp < 4 * math.max(w, h) then
        P.circle(X(sc.px), Y(sc.py), rp, COL.ring, 1)
        -- each label at its own angle on its ring (upper right, stepping round): rings close together stay readable
        local a = math.rad(-75 + (i - 1) * 28)
        if L.labels then
          P.text(X(sc.px) + math.cos(a) * rp + 3, Y(sc.py) + math.sin(a) * rp - 7, COL.dim,
            string.format('%s %.0f m', rg.label, rg.r))
        end
      end
    end
  end
  -- cars: farthest LOD first so the near ones stay on top
  local best, bestD = nil, (hover and hover.r or 0) ^ 2
  if L.cars or L.pool or L.world then
    for pass = #M.KINDS, 1, -1 do
      local show = (pass <= K.lod2 or pass == K.wreck) and L.cars or (pass == K.lod3 and L.cars and L.lod3)
        or ((pass == K.standby or pass == K.parked) and L.pool) or (pass == K.world and L.world)
      if show then
        local col = M.KINDS[pass].col
        for i = 1, sc.n do
          if sc.kind[i] == pass then
            local x, y = X(sc.x[i]), Y(sc.y[i])
            if inView(x, y, 6) then
              local lp = sc.len[i] * s
              if lp >= 5 then
                -- zoomed in: the car as a bar along its heading
                local hx, hy = sc.hx[i], -sc.hy[i]
                local hl = math.sqrt(hx * hx + hy * hy)
                if hl < 1e-3 then hx, hy, hl = 0, -1, 1 end
                hx, hy = hx / hl * lp / 2, hy / hl * lp / 2
                P.line(x - hx, y - hy, x + hx, y + hy, col, math.max(2, 1.9 * s))
                P.disc(x + hx, y + hy, math.max(1, 0.6 * s), col)
              else
                P.disc(x, y, pass == K.lod3 and 1.3 or 2.2, col)
              end
              if hover then
                local d = (x - hover.x) ^ 2 + (y - hover.y) ^ 2
                if d < bestD then best, bestD = i, d end
              end
            end
          end
        end
      end
    end
  end
  -- swaps: a ring that shrinks over SWAP_SHOW_S
  if L.swaps then
    local sw = sc.swaps
    for i = 1, sw.n do
      local f = 1 - sw.age[i] / M.SWAP_SHOW_S
      P.circle(X(sw.x[i]), Y(sw.y[i]), 4 + 10 * f, sw.dir[i] == 'in' and COL.swapIn or COL.swapOut, 1.5)
    end
  end
  -- the player: a white arrow
  local px, py = X(sc.px), Y(sc.py)
  local hx, hy = sc.pdx, -sc.pdy
  local hl = math.sqrt(hx * hx + hy * hy)
  if hl < 1e-3 then hx, hy, hl = 0, -1, 1 end
  hx, hy = hx / hl, hy / hl
  local a = math.max(7, 4.8 * s)
  P.line(px - hx * a * 0.6, py - hy * a * 0.6, px + hx * a, py + hy * a, COL.player, 3)
  P.line(px + hx * a, py + hy * a, px + (hx * 0.3 - hy * 0.55) * a, py + (hy * 0.3 + hx * 0.55) * a, COL.player, 3)
  P.line(px + hx * a, py + hy * a, px + (hx * 0.3 + hy * 0.55) * a, py + (hy * 0.3 - hx * 0.55) * a, COL.player, 3)
  -- scale bar
  local bar = niceStep(100 / s)
  local bx, by = ox + 12, oy + h - 14
  P.line(bx, by, bx + bar * s, by, COL.text, 2)
  P.text(bx, by - 16, COL.text, bar >= 1000 and string.format('%g km', bar / 1000) or string.format('%g m', bar))
  P.text(ox + w - 18, oy + 6, COL.text, 'N')
  if best then
    local x, y = X(sc.x[best]), Y(sc.y[best])
    P.circle(x, y, 7, COL.hover, 2)
  end
  return best
end

-- one line about the dot under the mouse
function M.describe(sc, i)
  local k = M.KINDS[sc.kind[i]]
  local ref = sc.ref[i]
  local d = math.sqrt((sc.x[i] - sc.px) ^ 2 + (sc.y[i] - sc.py) ^ 2)
  if type(ref) == 'table' and ref.cwId then
    return string.format('car %s  %s  %.0f km/h  lane %s  %s %.2f km  %.0f m from you%s%s', tostring(ref.id), k.label,
      (ref.v or 0) * 3.6, tostring(ref.lane), tostring(ref.cwId), (ref.s or 0) / 1000, d,
      ref.reachT and string.format('  reach %.1f s', ref.reachT) or '', ref.vid and ('  vid ' .. ref.vid) or ''), ref.id
  elseif type(ref) == 'table' then
    return string.format('vehicle %s  %s  %.0f m from you', tostring(ref.vid), k.label, d)
  end
  return string.format('vehicle %s  %s  %.0f m from you', tostring(ref), k.label, d)
end

-- ------------------------------------------------------------------ ImGui
local im
local view = { ox = 0, oy = 0, w = 0, h = 0, scale = 1, cx = 0, cy = 0 }
M.view = view
M.radius = 1000        -- metres from the centre to the nearer edge; 0 = fit everything
M.panX, M.panY = 0, 0  -- metres the view is dragged off the player
local lastBuild = -1
local v2a, v2b, v2c
local colCache = setmetatable({}, { __mode = 'k' })

local function u32(c)
  local u = colCache[c]
  if u and c ~= tmpCol then return u end
  local function b(x) return math.floor(math.max(0, math.min(1, x or 1)) * 255 + 0.5) end
  u = b(c[4]) * 16777216 + b(c[3]) * 65536 + b(c[2]) * 256 + b(c[1])
  if c ~= tmpCol then colCache[c] = u end
  return u
end
M.u32 = u32

local imPainter = {}
local dl
local function V(v, x, y) v.x, v.y = x, y; return v end
function imPainter.line(x1, y1, x2, y2, c, th) im.ImDrawList_AddLine(dl, V(v2a, x1, y1), V(v2b, x2, y2), u32(c), th or 1) end
function imPainter.circle(x, y, r, c, th) im.ImDrawList_AddCircle(dl, V(v2a, x, y), r, u32(c), 0, th or 1) end
function imPainter.disc(x, y, r, c) im.ImDrawList_AddCircleFilled(dl, V(v2a, x, y), r, u32(c), 8) end
function imPainter.rect(x0, y0, x1, y1, c) im.ImDrawList_AddRectFilled(dl, V(v2a, x0, y0), V(v2b, x1, y1), u32(c), 0, 0) end
function imPainter.text(x, y, c, s)
  if im.ImDrawList_AddText1 then im.ImDrawList_AddText1(dl, V(v2a, x, y), u32(c), s)
  elseif im.ImDrawList_AddText then im.ImDrawList_AddText(dl, V(v2a, x, y), u32(c), s) end
end

-- the draw-list calls this needs; the map says so instead of failing when a game version lacks one
function M.apiMissing()
  im = im or rawget(_G, 'ui_imgui')
  if not im then return 'ui_imgui' end
  for _, f in ipairs({ 'GetWindowDrawList', 'ImDrawList_AddLine', 'ImDrawList_AddCircle', 'ImDrawList_AddCircleFilled',
    'ImDrawList_AddRectFilled', 'GetCursorScreenPos', 'GetContentRegionAvail', 'InvisibleButton', 'ImVec2' }) do
    if type(rawget(im, f) or im[f]) ~= 'function' then return f end
  end
  return nil
end

-- fit: the scale that shows radius r (m) from the centre to the nearer edge
local function fitScale(w, h, r) return math.min(w, h) / 2 / math.max(20, r) end

-- The map inside the current ImGui window (a tab or the map's own window); fills the space left, minus `below` px.
-- Returns the text line for the hovered car (or nil) and the car id to inspect when one was clicked.
function M.drawIn(S, below)
  im = im or ui_imgui
  local miss = M.apiMissing()
  if miss then
    im.Text('The map needs ImGui draw lists (' .. miss .. ' missing in this game version).')
    return nil
  end
  v2a, v2b, v2c = v2a or im.ImVec2(0, 0), v2b or im.ImVec2(0, 0), v2c or im.ImVec2(0, 0)
  local now = world.now()
  if now - lastBuild >= M.REBUILD_S or scene.t < 0 then lastBuild = now; M.build(S) end
  local p0 = im.GetCursorScreenPos()
  local avail = im.GetContentRegionAvail()
  local w, h = math.max(200, avail.x), math.max(160, avail.y - (below or 0))
  im.InvisibleButton('##hwmap', V(v2c, w, h))
  local hovered = im.IsItemHovered and im.IsItemHovered()
  local io = im.GetIO and im.GetIO()
  local r = M.radius > 0 and M.radius or math.max(200, scene.extent * 1.05)
  view.ox, view.oy, view.w, view.h = p0.x, p0.y, w, h
  view.scale = fitScale(w, h, r)
  -- mouse: wheel zooms, left drag pans, double click re-centres on the player
  if hovered and io then
    local wheel = io.MouseWheel or 0
    if wheel ~= 0 then
      M.radius = math.max(40, math.min(60000, r * (wheel > 0 and 0.8 or 1.25)))
      view.scale = fitScale(w, h, M.radius)
    end
    if im.IsMouseDragging and im.IsMouseDragging(0) and io.MouseDelta then
      M.panX = M.panX - io.MouseDelta.x / view.scale
      M.panY = M.panY + io.MouseDelta.y / view.scale
    end
    if im.IsMouseDoubleClicked and im.IsMouseDoubleClicked(0) then M.panX, M.panY = 0, 0 end
  end
  view.cx, view.cy = scene.px + M.panX, scene.py + M.panY
  dl = im.GetWindowDrawList()
  if im.ImDrawList_PushClipRect then im.ImDrawList_PushClipRect(dl, V(v2a, p0.x, p0.y), V(v2b, p0.x + w, p0.y + h), true) end
  local hover
  if hovered and im.GetMousePos then
    local mp = im.GetMousePos()
    hover = { x = mp.x, y = mp.y, r = 10 }
  end
  local best = M.paint(scene, view, imPainter, hover)
  if im.ImDrawList_PopClipRect then im.ImDrawList_PopClipRect(dl) end
  local line, clicked
  if best then
    local id
    line, id = M.describe(scene, best)
    if im.SetTooltip then im.SetTooltip((line:gsub('%%', '%%%%'))) end
    if id and im.IsMouseClicked and im.IsMouseClicked(1) then clicked = id end
  end
  return line, clicked
end

-- the bar of physics cars against the cap (Aidan's 10), drawn on the window's draw list
function M.budgetBar(width)
  local b = scene.budget
  if not b.cap or not dl then return end
  local p0 = im.GetCursorScreenPos()
  local h = 14
  local total = math.max(b.cap, b.active)
  local x = p0.x
  local function seg(n, c)
    if n <= 0 then return end
    local x1 = x + width * n / total
    imPainter.rect(x, p0.y, x1 - 1, p0.y + h, c)
    x = x1
  end
  dl = im.GetWindowDrawList()
  imPainter.rect(p0.x, p0.y, p0.x + width, p0.y + h, { 1, 1, 1, 0.08 })
  seg(b.bound, M.KINDS[K.real].col)
  seg(b.standby, M.KINDS[K.standby].col)
  seg(b.world, M.KINDS[K.world].col)
  local capX = p0.x + width * b.cap / total
  imPainter.line(capX, p0.y - 2, capX, p0.y + h + 2, COL.text, 2)
  im.Dummy(V(v2c, width, h + 4))
end

return M
