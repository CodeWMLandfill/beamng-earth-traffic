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
-- why a soft body ahead does not move (stall-i405 run 20261203_132929: two bound cars at 0 km/h, empty road ahead):
-- its speed decision as real.updateBound makes it, the leader it follows, the vehicle's own speed and route state
local micro = P('micro')
local world = P('world')
local by = micro.sortLanes(ms)
out.soft = {}
local inMs = {}
for _, c in ipairs(ms.cars) do inMs[c] = true end
for _, e in ipairs(real.pool) do
  local c = e.car
  if e.state == 'bound' and c and inMs[c] and c.s > ps - 30 and c.s < ps + 250 and c.lane then
    local okA, a = pcall(micro.accIn, ms, c, c.lane, c.s, c.v, by)
    local lead = micro.neigh(by[c.lane] or {}, c.s, c)
    local veh = world.getObj(e.vid)
    local vel = veh and veh:getVelocity()
    out.soft[#out.soft + 1] = { vid = e.vid, d = math.floor(c.s - ps), lane = c.lane, v = math.floor((c.v or 0) * 10) / 10,
      vveh = vel and math.floor(math.sqrt(vel.x ^ 2 + vel.y ^ 2) * 10) / 10,
      a = okA and math.floor(a * 100) / 100 or tostring(a), last = e.lastSpeed, slowV = c.slowV, yield = c.yieldTo and true or nil,
      leadD = lead and math.floor(lead.s - lead.len - c.s), leadV = lead and math.floor(lead.v * 10) / 10,
      leadTier = lead and lead.tier, leadPin = lead and lead.pinned or nil, leadIsPlayer = lead == S.player or nil,
      wreck = c.wrecked and true or nil, aiOff = e.wreckAiOff, mode = e.driveMode, route = e.routeKey, wp = e.wpPos,
      since = e.since and math.floor(world.now() - e.since), check = e.check and true or nil, edgeV = ms.edgeV,
      sB = ms.sB and math.floor(ms.sB - c.s) }
  end
end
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
