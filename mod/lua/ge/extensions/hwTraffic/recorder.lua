-- hwTraffic recorder: keeps the last 10 minutes of the model (every car twice a second, the macro cells every 5 s,
-- tier counts) so a bug can be saved to a file and replayed as ghosts over the live game. Pure Lua; main.lua gives
-- it the file writer.
local M = {}

M.PERIOD_S = 0.5
M.CELL_PERIOD_S = 5
M.MAX = 1200                  -- 10 min of snapshots
M.FIELDS = 7                  -- numbers per car in a snapshot's flat array
M.on = true
M.buf = {}
M.replay = nil                -- { snaps, idx, t0 } when replaying
local acc, cellAcc = 0, 0

local TIER = { micro = 0, puppet = 1, real = 2, player = 3 }
M.TIER = TIER

-- W = model, T = tiers, extra = { frameMs, ours }
function M.update(W, T, dt, extra)
  if not M.on then return end
  acc, cellAcc = acc + dt, cellAcc + dt
  if acc < M.PERIOD_S then return end
  acc = 0
  -- the cars as one flat array, FIELDS numbers a car (export() turns it into one array per car). Harness long-i405
  -- 2026-12-03: a table per car per snapshot (300 cars twice a second) kept ~90 MB for the 10 minutes and gave the
  -- garbage collector 600 new tables a second to sweep.
  local flat = {}
  local snap = { t = W.t, hour = (W.hour0 + W.t / 3600) % 24, flat = flat, nReal = T and T.nReal or 0,
    nPuppets = T and T.nPuppets or 0, frameMs = extra and extra.frameMs, ours = extra and extra.ours }
  local n = 0
  for ci, id in ipairs(W.cor.order) do
    for _, c in ipairs(W.mic[id].cars) do
      local tier = TIER[c.tier] or 0
      if T and T.puppets and T.puppets[c] and tier == 0 then tier = 1 end
      flat[n + 1], flat[n + 2], flat[n + 3], flat[n + 4] = c.id, ci, math.floor(c.s * 10 + 0.5) / 10, c.lane or 0
      flat[n + 5], flat[n + 6], flat[n + 7] = math.floor(c.v * 10 + 0.5) / 10, tier, math.floor((c.lat or 0) * 100 + 0.5) / 100
      n = n + M.FIELDS
    end
  end
  if cellAcc >= M.CELL_PERIOD_S then
    cellAcc = 0
    snap.cells = {}
    for ci, id in ipairs(W.cor.order) do
      local st = W.mac[id]
      local k, v = {}, {}
      for i = 1, st.n do k[i] = math.floor(st.k[i] * 1e4 + 0.5) / 1e4; v[i] = math.floor(st.v[i] * 10 + 0.5) / 10 end
      snap.cells[ci] = { k = k, v = v, upQ = st.upQ }
    end
  end
  M.buf[#M.buf + 1] = snap
  if #M.buf > M.MAX then table.remove(M.buf, 1) end
end

function M.clear() M.buf = {}; acc, cellAcc = 0, 0 end

-- a table ready for jsonWriteFile
function M.export(W, meta)
  local snaps = {}
  for i, sn in ipairs(M.buf) do
    local o = {}
    for k, x in pairs(sn) do if k ~= 'flat' then o[k] = x end end
    local cars, f = {}, sn.flat or {}
    for j = 1, #f, M.FIELDS do cars[#cars + 1] = { f[j], f[j + 1], f[j + 2], f[j + 3], f[j + 4], f[j + 5], f[j + 6] } end
    o.cars = sn.cars or cars
    snaps[i] = o
  end
  return { version = 1, corridor = W.cor.name, order = W.cor.order, meta = meta, snaps = snaps,
    fields = { 'id', 'carriageway', 's', 'lane', 'v', 'tier(0 micro,1 puppet,2 real,3 player)', 'lat' } }
end

function M.startReplay(data)
  if type(data) ~= 'table' or type(data.snaps) ~= 'table' or #data.snaps == 0 then return false end
  M.replay = { snaps = data.snaps, idx = 1, playing = true, speed = 1, t = data.snaps[1].t, data = data }
  return true
end

function M.stopReplay() M.replay = nil end

-- advance the replay clock; returns the current snapshot
function M.replayStep(dt)
  local r = M.replay
  if not r then return nil end
  if r.playing then r.t = r.t + dt * (r.speed or 1) end
  while r.idx < #r.snaps and r.snaps[r.idx + 1].t <= r.t do r.idx = r.idx + 1 end
  if r.idx >= #r.snaps then r.playing = false end
  return r.snaps[r.idx]
end

function M.seek(frac)
  local r = M.replay
  if not r then return end
  r.idx = math.max(1, math.min(#r.snaps, math.floor(frac * (#r.snaps - 1)) + 1))
  r.t = r.snaps[r.idx].t
end

return M
