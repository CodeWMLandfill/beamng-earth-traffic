-- stall probe (overnight 2026-12-04, long-i405: every car round the player stood still for 20 min). For each soft
-- body: lane, s, speed, the speed asked, IDM acceleration in its lane, its leader (id, tier, gap, speed) and lean.
local real = package.loaded['hwTraffic/real']
local micro = package.loaded['hwTraffic/micro']
local m = rawget(_G, 'hwTraffic_main')
local S = m and m.S
local out = { cars = {} }
if not (real and micro and S and S.W) then return { err = 'not loaded' } end
for _, e in ipairs(real.pool) do
  if e.state == 'bound' and e.car then
    local c = e.car
    local ms = S.W.mic[c.cwId]
    local r = { vid = e.vid, id = c.id, lane = c.lane, s = c.s and math.floor(c.s), v = c.v, ask = e.lastSpeed,
      wreck = c.wrecked and true or nil, sh = c.shoulder, lcT = c.lcT, wm = c.wantsMerge }
    if ms and ms.by and c.lane then
      local ok, a = pcall(micro.accIn, ms, c, c.lane, c.s, c.v, ms.by)
      r.a = ok and a or tostring(a)
      local best
      for _, o in ipairs(ms.by[c.lane] or {}) do
        if o ~= c and o.s > c.s and (not best or o.s < best.s) then best = o end
      end
      if best then r.lead = { id = best.id, tier = best.tier, gap = best.s - best.len - c.s, v = best.v, pinned = best.pinned,
        slowV = best.slowV, wreck = best.wrecked and true or nil } end
      r.blocks = #(ms.blocks or {})
    end
    out.cars[#out.cars + 1] = r
  end
end
local p = S.player
out.player = p and { lane = p.lane, s = p.s and math.floor(p.s), v = p.v, cw = S.playerCw }
return out
