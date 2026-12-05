-- hwTraffic ground: the road surface height along each carriageway, so puppets, impostors and swapped-in real cars
-- sit on the road and never on an overpass, a sign gantry or a tree (v1 test feedback: "puppets in the sky").
--
-- How: a height profile every STEP m along the line, built outward from the player's own wheels. Each new sample is
-- a downward ray that starts only UP m above the height expected from its neighbour (road grades stay under ~8 %,
-- overpass decks and gantries are 5 m or more above the road), and the hit is accepted only inside a narrow band.
-- A sample with no acceptable hit is extrapolated and retried later (terrain tiles may still be streaming in).
-- The pack's own elevations and the global offset are only a fallback.
local world = require('hwTraffic/world')
local geo = require('hwTraffic/geo')

local M = {}

M.STEP = 10
M.UP = 2.5            -- ray start above the expected road height
M.DOWN = 2.5          -- accepted below the expected height
M.MAX_GRADE = 0.08
-- BeamNG.Earth (I-405 harness run 2026-12-02, every puppet at height 0): the ground streams in after the profile is
-- built, and before that every ray hits a flat placeholder at z 0. So measured samples are measured again after
-- REMEASURE_S, and a seed more than RESEED_M off the profile (the player put on the real road) starts it over.
M.REMEASURE_S = 5
M.RESEED_M = 4
M.prof = {}           -- cwId -> { line, z = {}, est = {}, t = {} }
M.stats = { rays = 0, hits = 0, estimated = 0, seeds = 0, seedFail = 0, budgetHit = 0 }

local floor, max, min = math.floor, math.max, math.min

function M.reset() M.prof = {}; M.far = {} end

local function P(cw)
  local p = M.prof[cw.id]
  if not p or p.line ~= cw.line then
    p = { line = cw.line, z = {}, est = {}, t = {} }
    M.prof[cw.id] = p
  end
  return p
end

-- downward ray starting `up` m above zRef; nil unless the hit is within [zRef - down, zRef + up]
local function probe(x, y, zRef, up, down)
  M.stats.rays = M.stats.rays + 1
  local g = world.groundZ(x, y, zRef + up - 4)           -- world.groundZ starts its ray 4 m above the given z
  if g and g <= zRef + up + 0.01 and g >= zRef - down then
    M.stats.hits = M.stats.hits + 1
    return g
  end
  return nil
end
M.probe = probe

-- Seed a carriageway's profile at s from a known road height (the player's wheels).
function M.seed(cw, s, zRoad, now)
  local p = P(cw)
  local i = floor(s / M.STEP + 0.5)
  local x, y = geo.sample(cw.line, i * M.STEP, 0)
  local g = probe(x, y, zRoad, M.UP, 4.0)
  if g and p.z[i] and not p.est[i] and math.abs(p.z[i] - g) > M.RESEED_M then
    p = { line = cw.line, z = {}, est = {}, t = {} }
    M.prof[cw.id] = p
    M.stats.reseeds = (M.stats.reseeds or 0) + 1
  end
  if g then
    p.z[i], p.est[i], p.t[i] = g, nil, now
  else
    -- no road within reach of the player's wheel height (another carriageway on another level, a jump, a spin):
    -- keep a measured sample, else put in a guess that is retried (0.7.1: a forced guess here dragged a whole
    -- carriageway's profile up or down every 2 s, and the LOD 1 cars on it with it)
    M.stats.seedFail = M.stats.seedFail + 1
    if p.z[i] == nil or p.est[i] then p.z[i], p.est[i], p.t[i] = zRoad, true, now end
  end
  M.stats.seeds = M.stats.seeds + 1
  return i
end

-- The height to seed carriageway cw at s with, from the road under the player's wheels (zRoad, on carriageway refCw
-- at refS): zRoad moved by the difference of the two lines' heights there. West Coast USA harness runs 2026-12-02
-- (lod1_no_ground about 3 %, all on carriageway B at s 7360-7500): the player on A, B on a viaduct 6.4 m higher.
-- Seeded at the player's height, B's ray started under its deck, the profile took the ground under the viaduct and
-- ran on downhill at the capped grade, 14 m under the road 300 m on. Packs without heights (line flat) give a
-- difference of 0; a difference over SEED_LINE_MAX is not trusted (bad line heights).
M.SEED_LINE_MAX = 30
function M.seedZ(cw, s, zRoad, refCw, refS)
  if not refCw or refCw == cw or not refS then return zRoad end
  local _, _, zc = geo.sample(cw.line, s, 0)
  local _, _, zr = geo.sample(refCw.line, refS, 0)
  local d = (zc or 0) - (zr or 0)
  if math.abs(d) > M.SEED_LINE_MAX then return zRoad end
  return zRoad + d
end

-- 0.8.2 (owner, Earth: "floating cars in the sky"): across a gap where no ray finds the road (a bridge with no deck
-- in the ground mesh, a tunnel, a cut the ray misses) every sample used to go on at the last grade, and so did every
-- sample after the gap, since each was checked only +-2.5 m round a neighbour that was itself a guess: 400 m of
-- gap on a 5 % approach put the road beyond it 20 m in the air (or under the ground), for good. Now a guess carries
-- on at a grade that fades out (GAP_FADE per sample), and each sample after a guess looks in a wider band
-- (GAP_WIDEN m per guessed sample, at most GAP_MAX), under a deck if the first hit is above the road, so the profile
-- lands on the road again where the ground is back.
M.GAP_FADE = 0.7
M.GAP_WIDEN = 1.0
M.GAP_MAX = 15
local function reacquire(x, y, zExp, band)
  local g = world.groundZ(x, y, zExp + band - 4)
  if not g or g > zExp + band + 0.01 then return nil end
  if g > zExp + M.UP then
    -- the first surface is well above the road (a deck, a gantry): the one under it, if that is nearer
    local g2 = world.groundZ(x, y, g - 0.3 - 4)
    if g2 and g2 >= zExp - band and math.abs(g2 - zExp) < math.abs(g - zExp) then g = g2 end
  end
  if g < zExp - band then return nil end
  return g
end

-- Bridges and stacked roads (structures run 2026-12-03, I-5 Ship Canal Bridge / I-90 floating bridge): where the road
-- has two levels, the profile could follow the wrong one. The game's road graph (map.getMap, what the AI drives on;
-- BeamNG.Earth has it some 450 m round the player) is the tie-break: where an edge of it lies within GRAPH_XY m of
-- the line in plan and more than GRAPH_DZ m off the height the profile expects, the sample is measured at the
-- graph's height instead, if a ray finds the road there. M.GRAPH = false turns it off.
M.GRAPH = true
M.GRAPH_XY = 6
M.GRAPH_DZ = 3
-- 2026-12-04 drive (I-5 WA s 5400, I-215 UT): the closest graph edge under an overpass is the CROSSING road (in plan
-- it lies right on our line). Its height was taken, and every REMEASURE_S the profile under the overpass jumped up
-- to the deck (cars snapped ~4-10 m up and back). An edge counts only when it runs along our line (|cos| above
-- GRAPH_COS against the line direction ldx, ldy).
M.GRAPH_COS = 0.85
function M.graphZ(x, y, z, ldx, ldy)
  local mp = rawget(_G, 'map')
  if not (mp and mp.findClosestRoad and mp.getMap) then return nil end
  local ok, n1, n2 = pcall(mp.findClosestRoad, vec3(x, y, z))
  if not ok or not n1 or not n2 then return nil end
  local okm, m = pcall(mp.getMap)
  local nodes = okm and m and m.nodes
  local a, b = nodes and nodes[n1], nodes and nodes[n2]
  if not (a and b and a.pos and b.pos) then return nil end
  local ax, ay, bx, by = a.pos.x, a.pos.y, b.pos.x, b.pos.y
  local dx, dy = bx - ax, by - ay
  local l2 = dx * dx + dy * dy
  local t = l2 > 0 and max(0, min(1, ((x - ax) * dx + (y - ay) * dy) / l2)) or 0
  local px, py = ax + dx * t, ay + dy * t
  if (px - x) ^ 2 + (py - y) ^ 2 > M.GRAPH_XY ^ 2 then return nil end
  if ldx and ldy and l2 > 1 then
    local ln = math.sqrt(ldx * ldx + ldy * ldy)
    if ln > 1e-6 and math.abs((dx * ldx + dy * ldy) / (math.sqrt(l2) * ln)) < M.GRAPH_COS then
      M.stats.graphCross = (M.stats.graphCross or 0) + 1
      return nil
    end
  end
  return a.pos.z + (b.pos.z - a.pos.z) * t
end

local function fill(cw, p, i, from, dirn, now)
  local zPrev = p.z[from]
  local zPrev2 = p.z[from - dirn]
  local slope = 0
  if zPrev2 then slope = max(-M.MAX_GRADE * M.STEP, min(M.MAX_GRADE * M.STEP, zPrev - zPrev2)) end
  local run = p.est[from] and (p.run and p.run[from] or 1) or 0     -- guessed samples between i and the last ray hit
  if run > 0 then slope = slope * M.GAP_FADE end
  local zExp = zPrev + slope
  local s = i * M.STEP
  p.run = p.run or {}
  if s < 0 or s > cw.line.length then p.z[i], p.est[i], p.t[i], p.run[i] = zExp, true, now, run + 1; return end
  local x, y, _, ldx, ldy = geo.sample(cw.line, s, 0)
  local g
  if M.GRAPH then
    local gz = M.graphZ(x, y, zExp, ldx or 0, ldy or 0)
    if gz and math.abs(gz - zExp) > M.GRAPH_DZ then
      g = probe(x, y, gz, M.UP, M.DOWN)
      if g then
        M.stats.graphFix = (M.stats.graphFix or 0) + 1
        if not M.graphLogged then
          M.graphLogged = true
          require('hwTraffic/diag').log('I', 'ground', '%s s=%.0f: road height %.1f m from the game road graph (profile expected %.1f)',
            tostring(cw.id), s, g, zExp)
        end
      end
    end
  end
  g = g or probe(x, y, zExp, M.UP, M.DOWN)
  if not g and run > 0 then
    g = reacquire(x, y, zExp, min(M.GAP_MAX, M.UP + run * M.GAP_WIDEN))
    if g then M.stats.reacquired = (M.stats.reacquired or 0) + 1 end
  end
  if g then p.z[i], p.est[i], p.run[i] = g, nil, nil
  else p.z[i], p.est[i], p.run[i] = zExp, true, run + 1; M.stats.estimated = M.stats.estimated + 1 end
  p.t[i] = now
end

-- Extend / refresh the profile around sCentre (ahead and behind in m), at most `budget` rays this call.
-- Walks outward from the seed so every sample is checked against a known neighbour.
function M.update(cw, i0, ahead, behind, now, budget)
  local p = P(cw)
  if not p.z[i0] then return end
  local used = 0
  for _, dirn in ipairs({ 1, -1 }) do
    local last = dirn > 0 and i0 + floor(ahead / M.STEP) or i0 - floor(behind / M.STEP)
    local i = i0 + dirn
    while (dirn > 0 and i <= last) or (dirn < 0 and i >= last) do
      local known = p.z[i] ~= nil
      local age = now - (p.t[i] or 0)
      local stale = known and (p.est[i] and age > 2 or age > M.REMEASURE_S)
      if not known or stale then
        if used >= budget then M.stats.budgetHit = M.stats.budgetHit + 1; return end
        fill(cw, p, i, i - dirn, dirn, now)
        used = used + 1
      end
      i = i + dirn
    end
  end
end

-- The carriageway moved on (stream.lua): cw.line is the new line, old s = new s + off. The profile is resampled
-- onto the new s, so the cars round the player stay on the road with no new rays.
M.SHIFT_XY = 3
function M.shift(cw, oldLine, off)
  local p = M.prof[cw.id]
  if not p or p.line ~= oldLine then return end
  local lo, hi
  for i in pairs(p.z) do lo, hi = min(lo or i, i), max(hi or i, i) end
  local n = { line = cw.line, z = {}, est = {}, t = {} }
  if lo then
    for j = floor((lo * M.STEP - off) / M.STEP), floor((hi * M.STEP - off) / M.STEP) + 1 do
      local u = (j * M.STEP + off) / M.STEP
      local i = floor(u)
      local a, b = p.z[i], p.z[i + 1]
      -- 2026-12-04 (I-5 WA, a re-chain at 205.8 km): a new line need not lie where the old one did at s + off; a
      -- sample whose point moved more than SHIFT_XY m is dropped and measured again, not carried to another place
      if a and b then
        local nx, ny = geo.sample(cw.line, j * M.STEP, 0)
        local ox, oy = geo.sample(oldLine, u * M.STEP, 0)
        if nx and ox and (nx - ox) ^ 2 + (ny - oy) ^ 2 > M.SHIFT_XY ^ 2 then
          a = nil
          M.stats.shiftDrop = (M.stats.shiftDrop or 0) + 1
        end
      end
      if a and b then
        n.z[j] = a + (b - a) * (u - i)
        n.est[j] = p.est[i] or p.est[i + 1]
        n.t[j] = min(p.t[i] or 0, p.t[i + 1] or 0)
      end
    end
  end
  M.prof[cw.id] = n
end

-- Road height at s on carriageway cw (centreline), or nil if the profile does not cover s yet.
function M.at(cw, s)
  local p = M.prof[cw.id]
  if not p or p.line ~= cw.line then return nil end
  local u = s / M.STEP
  local i = floor(u)
  local a, b = p.z[i], p.z[i + 1]
  if a and b then return a + (b - a) * (u - i) end
  return a or b
end

-- Height for a model car at (x, y): profile height plus a small per-car correction (cross slope, lane offset)
-- from an occasional ray inside a +-1 m band around the profile. Off the profile's ends: the nearest profile
-- sample within EDGE_M (held flat), and only past that the line height (zLine).
-- v1 test feedback "cars jumping up and down, in and out of the ground": the correction used to be replaced by
-- each new ray (a hit on the road mesh one time, the terrain under it the next) and set to 0 on a miss, and cars
-- just past the profile's end swapped between the profile and the line height (metres apart). Now a miss keeps
-- the last correction, a hit only moves it part of the way (CORR_BLEND), it is capped at CORR_MAX, and the ends
-- hold the nearest sample.
M.CORR_MAX = 0.6
M.CORR_BLEND = 0.35
M.EDGE_M = 300
-- 0.7.1: past the end the profile goes on at its last grade (capped at MAX_GRADE), not flat: held flat, a car
-- 300 m out on an 8 % grade was drawn 24 m off and jumped when the profile reached it.
function M.near(cw, s)
  local p = M.prof[cw.id]
  if not p or p.line ~= cw.line then return nil end
  local i = floor(s / M.STEP + 0.5)
  for k = 1, floor(M.EDGE_M / M.STEP) do
    local a, b = p.z[i - k], p.z[i + k]
    if a or b then
      local j, dirn = a and i - k or i + k, a and 1 or -1      -- the edge sample, and which way s lies from it
      -- grade over up to 50 m of profile (single steps are noisy: road mesh vs terrain under it)
      local z0, g = p.z[j], 0
      for back = 5, 1, -1 do
        local z1 = p.z[j - dirn * back]
        if z1 then g = max(-M.MAX_GRADE, min(M.MAX_GRADE, (z0 - z1) / (back * M.STEP))); break end
      end
      return z0 + g * dirn * (s - j * M.STEP)
    end
  end
  return nil
end

-- A drawn car's height changes no faster than a car can climb: |v| x RATE_GRADE + RATE_BASE m/s. Whatever the
-- source of a jump (a new profile sample, a correction ray on another surface, the profile's edge), the car glides
-- instead of bouncing (0.7.0-test: "LOD 1 cars bouncing way up and down"). Past SNAP_M it is put there at once.
M.RATE_GRADE = 0.12
M.RATE_BASE = 1.0
M.SNAP_M = 12
local function limit(car, z, now)
  local zp, tp = car.zSmooth, car.zSmoothT
  car.zSmoothT = now
  if not zp or not tp or now - tp > 1.0 or math.abs(z - zp) > M.SNAP_M then car.zSmooth = z; return z end
  local step = (math.abs(car.v or 0) * M.RATE_GRADE + M.RATE_BASE) * max(now - tp, 1 / 120)
  z = zp + max(-step, min(step, z - zp))
  car.zSmooth = z
  return z
end
M.limit = limit

-- sc: the centre's s where the car is drawn this frame (micro.pose: interpolated between model steps). Without it
-- the model's step position (5 Hz): on a grade the drawn car stood still in height and jumped every 0.2 s (jitter,
-- owner 2026-12-04; jitter-i405 trace on 0.9.3)
function M.carZ(cw, car, x, y, zLine, refresh, now, sc)
  now = now or world.now()
  return limit(car, M.rawCarZ(cw, car, x, y, zLine, refresh, sc, now), now)
end

M.ZR_RATE = 0.5       -- m/s the drawn correction moves toward the measured one

function M.rawCarZ(cw, car, x, y, zLine, refresh, sc, now)
  sc = sc or car.s - (car.len or 4.6) / 2
  local zp = cw and M.at(cw, sc)
  if not zp then
    local zn = cw and (M.near(cw, sc) or M.farAt(cw, sc) or M.farGuess(cw, sc))
    if zn then return zn + (car.zr or 0) end
    return zLine + (car.zc or 0)
  end
  if refresh or car.zr == nil then
    local g = probe(x, y, zp, 1.2, 1.2)
    if g then
      local c = max(-M.CORR_MAX, min(M.CORR_MAX, g - zp))
      car.zrT = car.zrT and (car.zrT + (c - car.zrT) * M.CORR_BLEND) or c
      if car.zr == nil then car.zr = car.zrT end
    else
      car.zrT = car.zrT or car.zr or 0
      car.zr = car.zr or car.zrT
    end
  end
  -- the drawn correction eases toward the measured one at ZR_RATE (contrarian review 2 #10: it moved in one step of
  -- up to 0.2 m at each refresh, a bob on the near models), by the time since the last ease: the same at any frame
  -- rate and however often a car is drawn in a frame (contrarian on the round 2 code #5)
  now = now or world.now()
  local tgt = car.zrT or car.zr
  local dt = car.zrEaseT and max(0, min(0.1, now - car.zrEaseT)) or 0
  car.zrEaseT = now
  if tgt ~= car.zr and dt > 0 then
    local dz, step = tgt - car.zr, M.ZR_RATE * dt
    car.zr = math.abs(dz) <= step and tgt or car.zr + (dz > 0 and step or -step)
  end
  return zp + car.zr
end


-- ------------------------------------------------------------------ far heights (0.8.2)
-- The all-US data has no heights: every line runs flat at the player's altitude when it loaded. The profile above
-- covers the micro window; LOD 2 cars past it were drawn on the flat line, so on I-90 down to the Columbia (250 m
-- of grade) the far traffic hung in the sky or sank into the hill (owner: "floating cars in the sky", "cars driving
-- off the road around I-90 near the Columbia river"). Now a sparse far profile: one ray every FAR_STEP m from
-- FAR_UP m above the line straight down (any surface: at that distance a bridge deck is as good as the road), a few
-- per frame, each kept FAR_KEEP_S. farAt() interpolates it; nil where nothing was hit (the caller keeps the line).
M.FAR_STEP = 200
M.FAR_UP = 800
M.FAR_KEEP_S = 30
M.far = {}            -- cwId -> { line, z = {}, t = {} }
-- I-90 gap probe 2026-12-03: BeamNG.Earth has ground to hit only some 600 m round the player; past that every ray
-- hits a flat placeholder at z 0, and LOD 2 cars were drawn 470 m under the road. A far hit counts only within a
-- road grade of the road height it is checked against (FAR_GRADE x distance from the player + FAR_SLACK), and never
-- the placeholder (0 exactly) unless the road itself is near 0.
M.FAR_GRADE = 0.08
M.FAR_SLACK = 20
function M.farOk(g, zRef, dist)
  if not g then return false end
  if math.abs(g) < 0.01 and math.abs(zRef) > M.FAR_SLACK then return false end
  return math.abs(g - zRef) <= M.FAR_GRADE * (dist or 0) + M.FAR_SLACK
end
function M.updateFar(cw, sCam, range, now, budget)
  local f = M.far[cw.id]
  if not f or f.line ~= cw.line then f = { line = cw.line, z = {}, t = {} }; M.far[cw.id] = f end
  local n = floor(cw.line.length / M.FAR_STEP)
  local i0 = floor(sCam / M.FAR_STEP + 0.5)
  local k = floor(range / M.FAR_STEP) + 1
  local used = 0
  for d = 0, k do
    for _, i in ipairs({ i0 + d, i0 - d }) do
      if i >= 0 and i <= n and (d > 0 or i == i0) and (not f.t[i] or now - f.t[i] > M.FAR_KEEP_S) then
        if used >= budget then return used end
        used = used + 1
        local x, y, zl = geo.sample(cw.line, i * M.FAR_STEP, 0)
        local zRef = M.at(cw, i * M.FAR_STEP) or M.near(cw, i * M.FAR_STEP) or zl
        local g = world.groundZ(x, y, zRef + M.FAR_UP - 4)
        M.stats.farRays = (M.stats.farRays or 0) + 1
        if M.farOk(g, zRef, math.abs(i * M.FAR_STEP - sCam)) then
          if f.z[i] ~= g then f.gc = nil end
          f.z[i] = g; M.stats.farHits = (M.stats.farHits or 0) + 1
        else
          -- owner 2026-12-03: cars "visible past the map load distance". 0.8.2 kept a hit after BeamNG.Earth
          -- unloaded the ground there (behind the player), and LOD 2 cars drove on in the void: now a miss drops it
          if f.z[i] then f.gc = nil end
          f.z[i] = false
        end
        f.t[i] = now
      end
    end
  end
  return used
end
function M.farAt(cw, s)
  local f = M.far[cw.id]
  if not f or f.line ~= cw.line then return nil end
  local u = s / M.FAR_STEP
  local i = floor(u)
  local a, b = f.z[i], f.z[i + 1]
  if a and b then return a + (b - a) * (u - i) end
  return nil
end

-- Past the measured heights (BeamNG.Earth has ground only round the player, the US data no heights): the road goes
-- on at the grade of the last measured kilometre, the grade fading out over FAR_FADE_M, for at most FAR_EXTRA_M.
-- A long descent (I-90 down to the Columbia, 6 %) is then drawn going down instead of flat in the air.
M.FAR_EXTRA_M = 4000
M.FAR_FADE_M = 6000
-- per far index: the measured sample it goes on from (index, height, grade) or false; cleared when the far
-- profile changes (a few hundred LOD 2 cars ask every frame)
local function guessFrom(f, i)
  local span = floor(M.FAR_EXTRA_M / M.FAR_STEP)
  local back = floor(1000 / M.FAR_STEP)
  for k = 1, span do
    for _, dirn in ipairs({ -1, 1 }) do          -- dirn: which way the measured sample lies from s
      local j = i + dirn * k
      local z0 = f.z[j]
      if z0 then
        local g = 0
        for b = back, 1, -1 do
          local z1 = f.z[j + dirn * b]
          if z1 then g = max(-M.FAR_GRADE, min(M.FAR_GRADE, (z0 - z1) / (-dirn * b * M.FAR_STEP))); break end
        end
        return { j * M.FAR_STEP, z0, g }
      end
    end
  end
  return false
end
function M.farGuess(cw, s)
  local f = M.far[cw.id]
  if not f or f.line ~= cw.line or s ~= s then return nil end
  local i = floor(s / M.FAR_STEP + 0.5)
  f.gc = f.gc or {}
  local c = f.gc[i]
  if c == nil then c = guessFrom(f, i); f.gc[i] = c end
  if not c then return nil end
  local D = math.abs(s - c[1])
  return c[2] + c[3] * (s - c[1]) * max(0, 1 - D / (2 * M.FAR_FADE_M))
end

-- Height for a drawn LOD 2 car, or nil where there is no ground to put it on (owner 2026-12-03: cars "visible past
-- the map load distance"; BeamNG.Earth has ground only some 600 m round the player). Only a measured profile sample
-- (not an estimate), a far sample hit on the last ray, or the far guess within one FAR_STEP of such a sample. A
-- carriageway never measured at all (no rays yet, or a test without an engine) keeps the line height zLine.
function M.zShown(cw, s, zLine)
  if not cw or s ~= s then return nil end
  local p = M.prof[cw.id]
  if not p and not M.far[cw.id] then return zLine end
  if p and p.line == cw.line then
    local i = floor(s / M.STEP + 0.5)
    if p.z[i] and not p.est[i] then return M.at(cw, s) end
  end
  local z = M.farAt(cw, s)
  if z then return z end
  local f = M.far[cw.id]
  if not f or f.line ~= cw.line then return nil end
  local i = floor(s / M.FAR_STEP + 0.5)
  if f.z[i] or f.z[i - 1] or f.z[i + 1] then return M.farGuess(cw, s) end
  return nil
end

-- Profile height, else the far height, else the far guess, else the line height (no ray).
function M.zAt(cw, s, zLine)
  return (cw and (M.at(cw, s) or M.farAt(cw, s) or M.farGuess(cw, s))) or zLine
end

-- Profile coverage for the debug window: samples, estimated share
function M.summary()
  local n, e = 0, 0
  for _, p in pairs(M.prof) do for i in pairs(p.z) do n = n + 1; if p.est[i] then e = e + 1 end end end
  return n, e
end

return M
