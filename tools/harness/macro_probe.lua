-- Macro state per carriageway (I-405 drive 2026-12-03: southbound empty round the player at 17:00, northbound
-- jammed at ~140 cars in 300 m, same HPMS volume both ways). Per km of each carriageway: cars (macro k + micro),
-- mean speed, lanes, block; the entry queue and the totals. Changes nothing.
local main = rawget(_G, 'hwTraffic_main')
local S = main and main.S
local P = function(n) return package.loaded['hwTraffic/' .. n] end
if not (S and S.W) then return require('hwTraffic/diag').json({ err = 'no corridor' }) end
local geo, world = P('geo'), P('world')
local pp = world.playerVehicle():getPosition()
local out = { cways = {}, clock = S.W.clock or S.W.tod }
for _, id in ipairs(S.W.cor.order) do
  local st, ms = S.W.mac[id], S.W.mic[id]
  local cw = S.W.cor.cways[id]
  local c = cw.cells
  local sP = geo.project(cw.line, pp.x, pp.y)
  local km = {}
  for i = 1, c.n do
    local b = math.floor((i - 1) * c.len / 1000) + 1
    km[b] = km[b] or { cars = 0, v = 0, n = 0, lanes = c.lanes[i], block = 0, cap = 0 }
    km[b].cars = km[b].cars + (st.k[i] or 0) * c.len
    km[b].v = km[b].v + (st.v[i] or 0)
    km[b].n = km[b].n + 1
    km[b].block = math.max(km[b].block, st.block and st.block[i] or 0)
    km[b].cap = math.min(km[b].cap == 0 and 9 or km[b].cap, st.dayCap and st.dayCap[i] or 1)
  end
  local rows = {}
  for b, r in ipairs(km) do
    rows[#rows + 1] = string.format('km %2d: %5.1f cars, %3.0f km/h, %d lanes, block %.2f, cap %.2f', b - 1, r.cars,
      r.v / r.n * 3.6, r.lanes, r.block, r.cap)
  end
  out.cways[#out.cways + 1] = { id = id, name = cw.name, sPlayer = sP and math.floor(sP), micro = #ms.cars,
    window = { ms.sA, ms.sB }, upQ = st.upQ, pendingIn = st.pendingIn, totalIn = st.totalIn, totalOut = st.totalOut,
    diverted = st.diverted, km = rows }
end
return require('hwTraffic/diag').json(out)
