-- hwTraffic tiers: decides which model cars are real cars (physics), which are puppets (meshes) and which are only
-- drawn as impostors, following the tier-assignment study (2026-12-01):
--   real cars: ranked by reach time (time until the car could touch the player) on the player's own carriageway,
--     promoted 5 s ahead while slots are free and 3 s when busy, at a hidden moment (out of view or > 30 m from the
--     camera) unless forced at 1 s, at most one per frame, 0.3 s incumbent bonus, 0.5 s minimum residency; a car
--     that needs a slot and has none yields; a puppet overlapping the player promotes at once.
--   puppets: ranked by screen size (length / distance), off-screen x0.35, opposing carriageway x0.7, 15% hysteresis,
--     range 400 m in view (scaled by the same weights), count from the preset and auto mode.
-- Pure Lua: the engine passes positions in and executes the promote / demote lists it gets back.
local config = require('hwTraffic/config')

local M = {}

local min, max, abs, sqrt, huge = math.min, math.max, math.abs, math.sqrt, math.huge

function M.new()
  return { real = {}, nReal = 0, puppets = {}, nPuppets = 0, promote = {}, demote = {}, lastPuppetT = -1,
    stats = { promotions = 0, demotions = 0, forced = 0, overlaps = 0, yields = 0, misses = 0, deferred = 0 },
    horizon = config.v.promoteHorizonFree_s, busy = false, candidates = {} }
end

-- Reach time (s) of car c to the player p on the same carriageway. 0 = within contact distance.
function M.reach(c, p)
  local v = config.v
  local laneDiff = abs((c.lane or 0) - (p.lane or 0))
  local extra = max(0, laneDiff - 1) * v.laneChange_s
  if c.s >= p.s then
    local gap = c.s - c.len - p.s - v.contactGap_m
    if gap <= 0 then return extra * 0.5, gap end
    local closing = (p.v - c.v) + v.vMargin_ms
    return gap / max(closing, 0.5) + extra, gap
  else
    local gap = p.s - p.len - c.s - v.contactGap_m
    if gap <= 0 then return extra * 0.5, gap end
    local closing = (c.v - p.v) + v.vMargin_ms
    return gap / max(closing, 0.5) / v.behindWeight + extra, gap
  end
end

-- camera visibility: is world point (x, y, z) inside the view cone, and its distance
local function view(cam, x, y, z)
  local dx, dy, dz = x - cam.x, y - cam.y, z - cam.z
  local d = sqrt(dx * dx + dy * dy + dz * dz)
  if d < 1e-3 then return true, d end
  local dot = (dx * cam.fx + dy * cam.fy + dz * cam.fz) / d
  return dot > (cam.cosHalfFov or 0.5), d
end
M.view = view

-- Oriented boxes overlap (2D, padded): car a {x,y,dx,dy,len,width}, b same. Separating axis test.
function M.overlap(a, b, pad)
  pad = pad or 0
  local function axes(o) return { { o.dx, o.dy }, { -o.dy, o.dx } } end
  local function proj(o, ax)
    local c = o.x * ax[1] + o.y * ax[2]            -- x, y is the car's centre
    local r = abs(o.dx * ax[1] + o.dy * ax[2]) * (o.len / 2 + pad) + abs(-o.dy * ax[1] + o.dx * ax[2]) * (o.width / 2 + pad)
    return c - r, c + r
  end
  for _, o in ipairs({ a, b }) do
    for _, ax in ipairs(axes(o)) do
      local a0, a1 = proj(a, ax)
      local b0, b1 = proj(b, ax)
      if a1 < b0 or b1 < a0 then return false end
    end
  end
  return true
end

-- ctx = {
--   now, cam = {x,y,z,fx,fy,fz,cosHalfFov},
--   player = { car = pinned model car (s, v, lane, len), cw = carriageway id, x, y, dx, dy, onCorridor },
--   lists = { [cwId] = { cars = {...} } },         -- micro states
--   posOf = function(car, cwId) -> x, y, z, dx, dy  -- render pose
--   freeSlots = number of real vehicles the engine can bind now (incl. standby)
-- }
function M.update(T, ctx)
  local v, tg = config.v, config.t
  local now = ctx.now
  T.promote, T.demote = {}, {}
  local p = ctx.player
  local pc = p and p.car
  local cands = {}
  T.candidates = cands
  -- 1) reach times on the player's carriageway
  local own = p and p.onCorridor and ctx.lists[p.cw]
  local nClose = 0
  if own then
    for _, c in ipairs(own.cars) do
      if c ~= pc and (not c.pinned or c.tier == 'real') then
        local r, gap = M.reach(c, pc)
        c.reachT, c.gap = r, gap
        if r < v.promoteHorizonFree_s then nClose = nClose + 1 end
        if r < v.candidateRange_m / 10 and abs(c.s - pc.s) < v.candidateRange_m then cands[#cands + 1] = c end
      end
    end
  end
  T.busy = nClose > v.busyCount
  T.horizon = T.busy and v.promoteHorizonBusy_s or v.promoteHorizonFree_s
  -- rank: incumbents get the bonus
  local function key(c) return c.reachT - (c.tier == 'real' and v.incumbentBonus_s or 0) end
  table.sort(cands, function(a, b) return key(a) < key(b) end)
  local want = {}
  local nWant = 0
  for _, c in ipairs(cands) do
    if key(c) < T.horizon and nWant < v.realSlots then nWant = nWant + 1; want[c] = nWant end
  end
  -- 2) demotions: real cars no longer wanted (min residency; hidden or far), or cars that left the carriageway
  local nReal = 0
  for c in pairs(T.real) do
    nReal = nReal + 1
    c.yieldTo = nil
    if not tg.noDemotions and not tg.freezeTiers then
      local resident = now - (c.realSince or now) >= v.minResidency_s
      local gone = not own or c.cwId ~= p.cw or c.removed
      if gone or (resident and not want[c] and (c.reachT or huge) > v.demoteAt_s) then
        T.demote[#T.demote + 1] = c
      end
    end
  end
  -- displacement: a wanted car without a slot pushes out the worst unwanted incumbent (counted above) or, failing
  -- that, the worst incumbent whose reach is clearly larger
  local freeSlots = ctx.freeSlots or 0
  local demoting = {}
  for _, c in ipairs(T.demote) do demoting[c] = true end
  -- 3) promotions (at most one per frame unless an overlap forces it)
  local promoted = 0
  local overlapForced = {}
  if pc and own and not tg.freezeTiers then
    local pb = { x = p.x, y = p.y, dx = p.dx, dy = p.dy, len = pc.len, width = pc.width or 1.9 }
    for _, c in ipairs(cands) do
      if c.tier ~= 'real' and (c.gap or huge) < 3 and ctx.posOf then
        local x, y, _, dx, dy = ctx.posOf(c, p.cw)
        if x and M.overlap(pb, { x = x, y = y, dx = dx, dy = dy, len = c.len, width = c.width }, v.overlapPad_m) then
          overlapForced[c] = true
        end
      end
    end
  end
  for _, c in ipairs(cands) do
    local wanted = want[c] or overlapForced[c]
    if wanted and c.tier ~= 'real' and not c.promoting then
      local x, y, z = 0, 0, 0
      if ctx.posOf then x, y, z = ctx.posOf(c, p.cw) end
      local inView, dist = true, 0
      if ctx.cam and x then inView, dist = view(ctx.cam, x, y, z + 0.8) end
      local hidden = (not inView) or dist > v.hiddenDist_m
      local forced = (c.reachT or huge) <= v.forceAt_s or overlapForced[c]
      local slot = freeSlots > 0
      if not slot then
        -- free one: the worst incumbent not wanted, else the worst incumbent with reach > this car's + 1 s
        local worst, wk = nil, -huge
        for r in pairs(T.real) do
          if not demoting[r] and now - (r.realSince or now) >= v.minResidency_s then
            local k = want[r] and (key(r) > key(c) + 1 and key(r) or -huge) or (key(r) + 100)
            if k > wk then worst, wk = r, k end
          end
        end
        if worst and wk > -huge and not tg.noDemotions then
          T.demote[#T.demote + 1] = worst
          demoting[worst] = true
        end
      end
      if tg.noPromotions then
        -- keep reach info only
      elseif slot and (forced or hidden) and (promoted < v.maxPromotionsPerFrame or overlapForced[c]) then
        T.promote[#T.promote + 1] = c
        c.promoting = true
        promoted = promoted + 1
        freeSlots = freeSlots - 1
        if forced and not hidden then T.stats.forced = T.stats.forced + 1 end
        if overlapForced[c] then T.stats.overlaps = T.stats.overlaps + 1 end
      elseif slot then
        T.stats.deferred = T.stats.deferred + 1
      end
      -- no slot and close: yield (keep clear of the player) until a slot frees
      if not slot and (c.reachT or huge) < v.yieldAt_s + v.forceAt_s then
        if not c.yieldTo then T.stats.yields = T.stats.yields + 1 end
        c.yieldTo = pc
      elseif slot then
        c.yieldTo = nil
      end
      -- a miss: the car is within contact distance and still not real
      if (c.gap or 1) <= 0 and c.tier ~= 'real' and not c.missCounted then
        c.missCounted = true
        T.stats.misses = T.stats.misses + 1
      end
    elseif c.yieldTo and not wanted then
      c.yieldTo = nil
    end
  end
  T.nReal = nReal
  return T
end

-- Engine callbacks: keep T.real in sync with what actually happened.
function M.onPromoted(T, c, now)
  c.promoting = nil
  c.tier, c.pinned, c.realSince, c.yieldTo = 'real', true, now, nil
  T.real[c] = true
  T.stats.promotions = T.stats.promotions + 1
end
function M.onPromoteFailed(T, c)
  c.promoting = nil
end
function M.onDemoted(T, c, now)
  T.real[c] = nil
  c.pinned, c.realSince, c.vid = false, nil, nil
  c.tier = 'micro'
  c.demotedAt = now
  T.stats.demotions = T.stats.demotions + 1
end

-- Puppets: every model car (any carriageway) not real is scored by screen size; the top K get meshes.
-- ctx.all = array of { car, cwId, x, y, z } with render positions; returns the set of puppet cars.
function M.updatePuppets(T, ctx)
  local v = config.v
  local K = config.puppetBudget()
  local cam = ctx.cam
  local scored = T._scored or {}
  T._scored = scored
  local n = 0
  local pcw = ctx.player and ctx.player.cw
  for _, e in ipairs(ctx.all) do
    local c = e.car
    if c.tier ~= 'real' and c.tier ~= 'player' then
      local inView, d = true, 0
      if cam then inView, d = view(cam, e.x, e.y, e.z + 0.8) end
      local w = inView and 1 or v.offscreenWeight
      if pcw and e.cwId ~= pcw then w = w * v.opposingWeight end
      if d <= v.puppetRange_m * w then
        local score = w * c.len / max(d, 1)
        if c.tier == 'puppet' then score = score * (1 + v.puppetHysteresis) end
        n = n + 1
        local sc = scored[n]
        if not sc then sc = {}; scored[n] = sc end
        sc.c, sc.score, sc.d = c, score, d
      end
    end
  end
  for i = n + 1, #scored do scored[i] = nil end
  table.sort(scored, function(a, b) return a.score > b.score end)
  local set = {}
  local np = 0
  for i = 1, min(K, n) do set[scored[i].c] = true; np = np + 1 end
  T.puppets, T.nPuppets = set, np
  T.puppetFarthest = 0
  for i = 1, min(K, n) do T.puppetFarthest = max(T.puppetFarthest, scored[i].d) end
  return set
end

return M
