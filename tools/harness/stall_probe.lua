-- Stall probe (long-i405 2026-12-03: at 12:30 the whole queue round the player stood for 18 minutes). The cars
-- ahead of the player on his carriageway, per lane: gap, speed, tier, pinned, soft-body state; the micro window's
-- blocks; the macro cells under and ahead of the player (density, speed). Changes nothing.
local P = function(n) return package.loaded['hwTraffic/' .. n] end
local main = rawget(_G, 'hwTraffic_main')
local S = main and main.S
local real = P('real')
if not (S and S.W and S.playerCw and S.player) then return { err = 'no corridor or player' } end
local ms = S.W.mic[S.playerCw]
local st = S.W.mac[S.playerCw]
local ps = S.player.s
local out = { cw = S.playerCw, s = math.floor(ps), lane = S.player.lane, v = S.player.v, wa = ms.wa, wb = ms.wb, lanes = {} }
local by = {}
for _, c in ipairs(ms.cars) do
  if c ~= S.player and c.s > ps - 5 and c.s < ps + 250 then
    local l = c.lane or -9
    by[l] = by[l] or {}
    local e = c.vid and real.byVid[c.vid]
    local t = by[l]
    t[#t + 1] = { d = math.floor(c.s - ps), v = math.floor((c.v or 0) * 10) / 10, tier = c.tier, pin = c.pinned or nil,
      st = e and e.state or nil, wreck = c.wrecked and true or nil, guest = c.guest, yieldTo = c.yieldTo and true or nil,
      mode = e and e.driveMode or nil }
  end
end
for l, t in pairs(by) do
  table.sort(t, function(a, b) return a.d < b.d end)
  local keep = {}
  for i = 1, math.min(6, #t) do keep[i] = t[i] end
  out.lanes[tostring(l)] = keep
end
out.blocks = {}
for _, b in ipairs(ms.blocks or {}) do out.blocks[#out.blocks + 1] = { lane = b.lane, s0 = math.floor(b.s0), s1 = math.floor(b.s1) } end
if st then
  local cw = S.cor.cways[S.playerCw]
  local i0 = math.floor(ps / cw.cells.len) + 1
  out.cells = {}
  for i = i0 - 2, i0 + 8 do
    if i >= 1 and i <= st.n then
      out.cells[#out.cells + 1] = { i = i, k = math.floor(st.k[i] * 1000), v = math.floor(st.v[i] * 10) / 10,
        cong = st.cong[i] and true or nil, block = st.block and st.block[i] or nil }
    end
  end
end
return out
