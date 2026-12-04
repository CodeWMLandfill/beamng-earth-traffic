-- hwTraffic lanefix: our lanes onto the game's own lanes, the ones BeamNG's AI drives (owner 2026-12-04: "cars not
-- lined up in the lanes"; "snap cars to Earth's lanes - use the same lane data BeamNG's own AI drives on").
--
-- Our lanes come from the traffic pack: lanes x laneWidth_m centred on the pack's line. BeamNG.Earth's road graph
-- (map.getMap(), the graph the game AI drives) carries, per edge, its half width (inRadius / outRadius) and its lanes
-- string ('+' along in -> out, '-' against, left to right in that direction); the AI drives the centre of one of the
-- 2r / #lanes wide strips, and Earth paints its lane lines on the same strips (server navgraph.py driving_width /
-- markings.lane_plan). Every STEP m round the player the edge under our line that runs our way is found and the
-- affine map from our lateral offset to the game's is stored:
--   latGame = a + b x lat     (b = game lane width / ours; our leftmost lane on the game's leftmost lane of our
--                              direction: the median side is the steady edge, extra lanes are added on the right)
-- M.map / M.unmap convert at any s (interpolated between samples, the nearest known sample's map where one is
-- missing, no change where nothing is known). A sample is measured again while the graph is missing (Earth streams
-- it in round the player), and a new value is eased in at EASE_MS so no drawn car jumps sideways.
--
-- 0.9.3's version only shifted our centre line onto the edge's centre (any lane count, any lane width), took the
-- nearest edge whichever way it ran (the opposite carriageway, a ramp beside us), and a sample looked at before the
-- graph had loaded stayed "unknown" for good: the cars kept the pack's lanes.
local geo = require('hwTraffic/geo')
local config = require('hwTraffic/config')

local M = {}

M.ON = true
M.STEP = 25
M.RANGE_M = 450
M.MAX_M = 4.0          -- a shift at our line larger than this is another road or a bad sample: not used
M.B_MIN, M.B_MAX = 0.75, 1.35   -- game lane width / ours outside this: a bad sample
M.RETRY_S = 1.5        -- an unknown sample is measured again after this long (the graph streams in)
M.REMEASURE_S = 8.0    -- a known sample is measured again after this long (a graph rebuilt by Earth)
M.EASE_MS = 0.8        -- m/s: how fast a sample's map moves to a new measurement (no sideways jump of drawn cars)
M.ALIGN_PREF_M = 1.0  -- another lane alignment must fit our line this much better than the median-side one
M.LEVEL_M = 3.5      -- an edge this far above or below our road is another level
M.STICK_M = 0.6      -- a re-measure keeps a sample's own pick while the game still offers it within this
M.SWITCH_M = 1.5     -- ... unless the new pick is this much nearer our line (a wrong first pick: another road; under
                     -- half a game lane, contrarian on the round 14 code #1: 2.5 m locked in a C-D road 1.8 m off).
                     -- Only ever to a pick nearer our line, so two edges cannot take turns (1.5, not 1.2: the I-405
                     -- taper offered 1.16 and -2.36, exactly 1.2 apart, round 14d review).
M.FLIP_M = 1.5      -- a re-measure moving a sample's own pick less than this is a refinement, not another edge
M.CONFIRM_S = 2.0   -- ... a smaller change is taken when a re-measure this much later agrees
M.MISS_N = 2        -- ... and its own pick through this many re-measures that do not offer it at all (the probes found
                     -- another edge once: contrarian on the round 14b code #1); after that the game's road changed
M.KEEP_M = 0.5       -- a re-measure moving a sample less than this keeps the old target
M.ALONG = 0.95         -- the edge must run within ~18 deg of our line
M.state = {}           -- cwId -> { line, k = { [i] = sample } }; sample = { a, b (shown), ta, tb (target), ok, t }
M.stats = { checks = 0, used = 0, wrongWay = 0, far = 0, none = 0 }

local floor, abs, sqrt, max, min = math.floor, math.abs, math.sqrt, math.max, math.min

function M.reset() M.state = {} end

local sampleAB, mapG, choose, joints

-- A streamed reload replaces cw.line (stream.lua): the samples move to the new line where it runs over the old one,
-- so drawn cars do not all jump back to the pack's lanes at once (contrarian review 2026-12-04). Every new grid point
-- takes the old map where it projects onto the old line (contrarian review 2 #7: only samples landing within 2 m of
-- the new grid were kept, ~84 % dropped), less the offset between the lines (a lane is the same lane on either line:
-- the game's lane centre lO further right of the old line is lO nearer the new one)
-- a sample's candidates (a1, b1, a2, b2, ...) less a line offset
local function shifted(cands, lO)
  local out = {}
  for c = 1, #cands, 2 do out[c], out[c + 1] = cands[c] - lO, cands[c + 1] end
  return out
end

local function st(cw)
  local g = M.state[cw.id]
  if not g or g.line ~= cw.line then
    local old = g
    g = { line = cw.line, k = {} }
    if old then M.stats.reloads = (M.stats.reloads or 0) + 1 end
    M.state[cw.id] = g
    if old and old.line and old.line.length and cw.line and cw.line.length then
      local lo, hi
      for i, smp in pairs(old.k) do
        if smp.ok then lo, hi = min(lo or i, i), max(hi or i, i) end
      end
      if lo then
        local s0, s1 = lo * M.STEP, hi * M.STEP
        local xa, ya = geo.sample(old.line, s0, 0)
        local xb, yb = geo.sample(old.line, s1, 0)
        local ja, jb = geo.project(cw.line, xa, ya), geo.project(cw.line, xb, yb)
        local nJ = floor(cw.line.length / M.STEP)
        local j0 = ja and jb and max(0, floor(min(ja, jb) / M.STEP) - 1) or 0
        local j1 = ja and jb and min(nJ, floor(max(ja, jb) / M.STEP) + 2) or nJ
        local hint
        for j = j0, j1 do
          local x, y = geo.sample(cw.line, j * M.STEP, 0)
          local sO, lO = geo.project(old.line, x, y, hint, 400)
          if sO and lO and sO >= s0 and sO <= s1 and abs(lO) < 2 then
            hint = sO
            local a, b = mapG(old, sO)
            if a then
              local smp = old.k[floor(sO / M.STEP + 0.5)]
              -- (its own pick too, so the next re-measure keeps it: contrarian on the stickiness plan #3)
              g.k[j] = { a = a - lO, b = b, ta = a - lO, tb = b, ok = true, t = smp and smp.t or 0, k = smp and smp.k,
                free = smp and smp.free and smp.free - lO, cands = smp and smp.cands and shifted(smp.cands, lO) }
            end
          end
        end
      end
    end
  end
  return g
end

local function clock()
  local w = package.loaded['hwTraffic/world']
  if w and w.now then local ok, t = pcall(w.now); if ok and t then return t end end
  return os.clock()
end

-- our lane count at s (the through lanes, blended at a change) and our lane width
local function ours(cw, s)
  local micro = package.loaded['hwTraffic/micro']
  local n = micro and micro.lanesSmooth and micro.lanesSmooth(cw, s)
  if not n and cw.cells then
    local c = cw.cells
    local i = max(1, min(c.n, floor(s / c.len) + 1))
    n = (c.lanesRef or c.lanes)[i]
  end
  return n or 3, config.v.laneWidth_m or 3.65
end

-- Pure: the map (a, b) for our line point (x, y, travel dx, dy) and lane count n of width w, from graph edge
-- (pa, pb: its in / out positions, ra, rb: radii there, lanes string, oneWay). nil + why when unusable.
function M.fromEdge(x, y, dx, dy, n, w, pa, pb, ra, rb, lanes, oneWay)
  local ex, ey = pb.x - pa.x, pb.y - pa.y
  local l2 = ex * ex + ey * ey
  if l2 < 1 then return nil, 'short' end
  local l = sqrt(l2)
  local cosA = (ex * dx + ey * dy) / l
  if abs(cosA) < M.ALONG then return nil, 'crossing' end
  local fwd = cosA > 0
  if oneWay and not fwd then return nil, 'wrong way' end
  lanes = lanes or ''
  local N = #lanes
  if N == 0 then return nil, 'no lanes' end
  local mine = fwd and '+' or '-'
  -- left to right in our direction of travel
  local seq = fwd and lanes or lanes:reverse()
  local idx = seq:find(mine, 1, true)
  if not idx then return nil, 'wrong way' end
  local t = max(0, min(1, ((x - pa.x) * ex + (y - pa.y) * ey) / l2))
  local r = (ra or 0) + ((rb or ra or 0) - (ra or 0)) * t
  if r <= 0.5 then return nil, 'no width' end
  local cx, cy = pa.x + ex * t, pa.y + ey * t
  local c = (cx - x) * dy - (cy - y) * dx            -- the edge's centre, m right of our line
  local wE = 2 * r / N
  local nE = 0
  for k = 1, #seq do if seq:sub(k, k) == mine then nE = nE + 1 end end
  -- the game has fewer lanes than we draw: one fewer (our pack's extra lane is a separate ramp edge in the game, I-80
  -- SLC 2026-12-04) is used, our left lanes on the game's and the extra one on the right at the game's lane width,
  -- flagged short (measure takes a full road first); a one-lane edge, or two lanes fewer, is another road
  local nR = math.floor(n + 0.5)
  local short = nE < nR
  if short and (nE < 2 or nE < nR - 1) then return nil, 'fewer lanes' end
  local b = wE / w
  if b < M.B_MIN or b > M.B_MAX then return nil, 'width' end
  -- which of the game's lanes ours sit on: left-aligned (the median side, k = 0) unless lining up k lanes further
  -- right fits our line clearly better (an HOV or left-exit lane on the left: contrarian review 2026-12-04)
  local bestA
  local all = {}
  -- (a short edge: also our lanes one game lane further left, the game's missing lane being on the left, an HOV lane
  -- split off: contrarian on the round 6 code #3)
  -- (counted with the lanes still on the road: mid-taper of our lane count the dropping lane is still there, and the
  -- right-aligned position fitted better and moved every car a game lane right, ramps_i80 2026-12-04)
  local nUp = math.ceil(n - 0.05)
  local ks = { 0 }
  for k = 1, nE - max(nR, nUp) do ks[#ks + 1] = k end
  if short then ks[#ks + 1] = -1 end
  for _, k in ipairs(ks) do
    local left = c - r + (idx - 1 + k) * wE          -- left edge of the lanes ours sit on, m right of our line
    local a = left + n / 2 * w * b                    -- latGame = left + (lat + n w / 2) b
    -- (the right-aligned position of a short road only when it fits half a game lane better: the median side is the
    -- default, contrarian on the round 7 code #3)
    if not bestA or abs(a) < abs(bestA) - (k < 0 and max(M.ALIGN_PREF_M, wE / 2) or M.ALIGN_PREF_M) then bestA = a end
    if abs(a) <= M.MAX_M then all[#all + 1] = a end
  end
  if abs(bestA) > M.MAX_M then return nil, 'far' end
  -- every alignment within reach too (measure picks the one nearest its neighbours)
  return bestA, b, all, short
end

local function edgeOf(m, n1, n2)
  local A, B = m.nodes[n1], m.nodes[n2]
  if not (A and B) then return nil end
  local e = (A.links and A.links[n2]) or (B.links and B.links[n1])
  if not e then return nil end
  local inN = e.inNode
  if inN ~= n1 and inN ~= n2 then inN = n1 end
  local outN = inN == n1 and n2 or n1
  local nin, nout = m.nodes[inN], m.nodes[outN]
  return e.inPos or nin.pos, e.outPos or nout.pos, e.inRadius or nin.radius, e.outRadius or nout.radius, e.lanes, e.oneWay
end

-- the map (a, b) at s, or false: the smallest shift (the median-side alignment preferred), and every candidate (edge of
-- the three probes x lane alignment, a1, b1, a2, b2, ...) for the choice below
local function measure(cw, s, zAt)
  local mp = rawget(_G, 'map')
  if not (mp and mp.findClosestRoad and mp.getMap) then return false end
  local okm, m = pcall(mp.getMap)
  if not (okm and m and m.nodes) then return false end
  local x, y, z, dx, dy = geo.sample(cw.line, s, 0)
  if zAt then
    z = zAt(cw, s)
    if not z then return false end          -- no road height here yet: another level could not be told apart
  end
  local n, w = ours(cw, s)
  local best, bestB, why
  local cands = {}
  -- each candidate's edge (n1, n2 per candidate, in the candidates' order): where the game's lane layout changes (joints)
  local edges, sEdges = {}, {}
  local sBest, sB, sCands = nil, nil, {}
  -- the closest edge to our centre, our rightmost and our leftmost lane: one of them is ours even where our line is a
  -- lane off and the other carriageway or a ramp lies nearer to it
  for _, k in ipairs({ 0, (n - 1) / 2, -(n - 1) / 2 }) do
    local px, py = x + dy * k * w, y - dx * k * w
    local ok, n1, n2 = pcall(mp.findClosestRoad, vec3(px, py, z + 1))
    if ok and n1 and n2 then
      local pa, pb, ra, rb, lanes, oneWay = edgeOf(m, n1, n2)
      -- another level (stacked carriageways, I-5 express lanes under the mainline): not ours
      local level = true
      if pa and pb and pa.z and pb.z then
        local ex, ey = pb.x - pa.x, pb.y - pa.y
        local l2 = ex * ex + ey * ey
        local t = l2 > 0 and max(0, min(1, ((x - pa.x) * ex + (y - pa.y) * ey) / l2)) or 0
        level = abs(pa.z + (pb.z - pa.z) * t - z) < M.LEVEL_M
      end
      if pa and pb and not level then why = 'level' end
      if pa and pb and level then
        local a, b, all, short = M.fromEdge(x, y, dx, dy, n, w, pa, pb, ra, rb, lanes, oneWay)
        if a and short then
          for _, ak in ipairs(all) do
            sCands[#sCands + 1] = ak; sCands[#sCands + 1] = b; sEdges[#sEdges + 1] = n1; sEdges[#sEdges + 1] = n2
          end
          if not sBest or abs(a) < abs(sBest) then sBest, sB = a, b end
        elseif a then
          for _, ak in ipairs(all) do
            cands[#cands + 1] = ak; cands[#cands + 1] = b; edges[#edges + 1] = n1; edges[#edges + 1] = n2
          end
          if not best or abs(a) < abs(best) then best, bestB = a, b end
        else why = b end
      end
    end
  end
  if best then M.stats.used = M.stats.used + 1; return best, bestB, cands, edges end
  if sBest then M.stats.used = M.stats.used + 1; M.stats.short = (M.stats.short or 0) + 1; return sBest, sB, sCands, sEdges end
  if why == 'wrong way' then M.stats.wrongWay = M.stats.wrongWay + 1
  elseif why == 'far' then M.stats.far = M.stats.far + 1 else M.stats.none = M.stats.none + 1 end
  return false, why or 'no road'
end

-- Which candidate each sample takes (contrarian reviews 2 #5 and on the round 2 code #4): the one nearest the value most
-- of the samples within +-VOTE agree on (each sample's smallest shift, within VOTE_M of each other). A road of our
-- direction beside ours for a few samples (a collector, a ramp) is outvoted by the road on both sides of it, and one
-- wrong first pick where our own road is missing from the graph does not spread along the road (a pick from the
-- neighbours alone did). Small changes are noise: a sample keeps its target unless the choice moves over KEEP_M.
M.VOTE, M.VOTE_M = 8, 1.0
-- (the majority overrides a sample's own pick only when it is found on both sides of it: a real change of the game's
-- lanes and the end of the measured range keep their own picks, contrarian on the round 3 code #5)
local vals, sides = {}, {}
local function majority(g, i)
  local nV = 0
  for j = i - M.VOTE, i + M.VOTE do
    local q = g.k[j]
    if q and q.ok and q.free then nV = nV + 1; vals[nV] = q.free; sides[nV] = j - i end
  end
  local own = g.k[i].free
  local bestV, bestN
  for a = 1, nV do
    local f = vals[a]
    local c, left, right = 0, false, false
    for b = 1, nV do
      if abs(vals[b] - f) <= M.VOTE_M then
        c = c + 1
        if sides[b] < 0 then left = true elseif sides[b] > 0 then right = true end
      end
    end
    if (left and right or abs(f - own) <= M.VOTE_M) and
      (not bestN or c > bestN or (c == bestN and abs(f - own) < abs(bestV - own))) then bestV, bestN = f, c end
  end
  return bestV or own
end

function choose(g, measured)
  local lo, hi
  for _, i in ipairs(measured) do lo, hi = min(lo or i, i - M.VOTE), max(hi or i, i + M.VOTE) end
  for i = lo, hi do
    local smp = g.k[i]
    if smp and smp.ok and smp.cands then
      local m = majority(g, i)
      local a, b
      for c = 1, #smp.cands, 2 do
        local ak = smp.cands[c]
        if not a or abs(ak - m) < abs(a - m) then a, b = ak, smp.cands[c + 1] end
      end
      -- the majority falls between this sample's alignments (its neighbours are on another lane layout of the game's
      -- road): none agrees with it, the sample keeps its own pick (lanes-i405 2026-12-04: flips of a whole game lane)
      if a and abs(a - m) > M.VOTE_M and smp.free then
        for c = 1, #smp.cands, 2 do
          if smp.cands[c] == smp.free then a, b = smp.cands[c], smp.cands[c + 1] end
        end
      end
      if a and (abs(a - smp.ta) > M.KEEP_M or abs(b - smp.tb) > 0.05) then
        -- (a jump over a game lane width is logged: lanes-i405 2026-12-04, samples seen half-way between two lanes)
        if abs(a - smp.ta) > 1.0 then
          M.jumps = M.jumps or {}
          if #M.jumps < 60 then
            M.jumps[#M.jumps + 1] = string.format('%s i=%d ta %.2f->%.2f shown %.2f maj %.2f free %.2f t=%.1f', g.line and
              (g.id or '') or '', i, smp.ta, a, smp.a, m, smp.free or 0 / 0, clock())
          end
        end
        smp.ta, smp.tb = a, b
      end
    end
  end
end

-- Joints (lane tapers, PR 32's known limit; lanes-i405 2026-12-04, cw A s 5260-5270: a 5-lane edge, r 10, then a
-- 6-lane one, r 12). Where the game's lane count or width changes at a node, its lane strips jump sideways there, and
-- our two samples either side, 25 m apart, were interpolated straight across: cars up to 20 m from the node sat
-- between the two layouts, 0.6-1.8 m off. The node is found in the game's graph itself (contrarian on the plan #1: no
-- extra findClosestRoad probes): from the edges sample i measured, along the road our way, the first node where the
-- edge's lane count or radius changes, if it lies between the two samples and the road on from it reaches an edge
-- sample i + 1 measured. The change is then made close round that node (mapG), over JOINT_PER_M m per m of the largest
-- sideways change across our lanes, JOINT_MIN..JOINT_MAX m (at most ~0.15 m sideways per m, ~9 deg: physics cars
-- steer to points on this map, contrarian #7). A pair with no node found is marked and looked at again
-- only after REMEASURE_S or a change of either sample's target (no search every frame: contrarian #3, #4).
M.JOINT_M = 0.3
M.JOINT_PER_M = 10
M.JOINT_MIN, M.JOINT_MAX = 12, 20
M.JOINT_HOPS = 6
M.stats.joints = 0

local function ekey(a, b) return a < b and a .. '|' .. b or b .. '|' .. a end

local function nodeS(cw, m, id, hint)
  local nd = m.nodes[id]
  if not (nd and nd.pos) then return nil end
  return geo.project(cw.line, nd.pos.x, nd.pos.y, hint, 200)
end

-- the edge's lane count and its radius at node id
local function edgeAt(m, a, b, id)
  local A, B = m.nodes[a], m.nodes[b]
  local e = A and B and ((A.links and A.links[b]) or (B.links and B.links[a]))
  if not e then return nil end
  local r
  if e.inNode == id then r = e.inRadius elseif e.outNode == id then r = e.outRadius end
  r = r or (m.nodes[id] and m.nodes[id].radius) or 0
  return #(e.lanes or ''), r
end

-- the edge (n1, n2) of a sample's candidate equal to (a, b), or nil (a target carried over a reload, or one the
-- majority took from a neighbour, has none)
local function edgeOfTarget(smp)
  local c, e = smp.cands, smp.edges
  if not (c and e) then return nil end
  for k = 1, #c, 2 do
    if c[k] == smp.ta and c[k + 1] == smp.tb and e[k] then return e[k], e[k + 1] end
  end
  return nil
end

-- the node between samples i and i + 1 where the game's lanes change, or nil. Contrarian on the joint code: the walk
-- starts on the edge sample i's target came from (an outer probe's ramp edge started walks that found the ramp's merge
-- node: a false joint at every gore), goes on along the road with the least sideways change per metre (a short ramp
-- edge beat the mainline on absolute offset), and the node counts only where the layout changes once, straight to the
-- one of the edge sample i + 1's target came from (a taper stepping at several nodes stays linear).
local function findJoint(cw, m, P, Q, s0, s1)
  local a, b = edgeOfTarget(P)
  local qa, qb = edgeOfTarget(Q)
  if not (a and qa) then return nil end
  local qN, qR = edgeAt(m, qa, qb, qa)
  local qK = ekey(qa, qb)
  if ekey(a, b) == qK or not qN then return nil end
  local sa, la = nodeS(cw, m, a, s0)
  local sb, lb = nodeS(cw, m, b, s0)
  if not (sa and sb) or sa == sb then return nil end
  if sa > sb then a, b, sa, sb, la, lb = b, a, sb, sa, lb, la end
  local cur, ahead, sAh, lAh = a, b, sb, lb
  local found
  for _ = 1, M.JOINT_HOPS do
    if sAh > s1 + 1 then return nil end
    local nd = m.nodes[ahead]
    local nN, nR = edgeAt(m, cur, ahead, ahead)
    if not (nd and nN) then return nil end
    local nxt, sN, lN, bestK
    for id in pairs(nd.links or {}) do
      if id ~= cur then
        local si, li = nodeS(cw, m, id, sAh)
        if si and li and si > sAh + 0.5 then
          local ds = si - sAh
          local d = sqrt(ds * ds + (li - lAh) ^ 2)
          local k = abs(li - lAh) / ds
          if ds / d > M.ALONG and (not bestK or k < bestK) then nxt, sN, lN, bestK = id, si, li, k end
        end
      end
    end
    if not nxt then return nil end
    local n2, r2 = edgeAt(m, ahead, nxt, ahead)
    if not n2 then return nil end
    local changed = n2 ~= nN or abs(r2 - nR) > 0.25
    if changed then
      if found or sAh < s0 - 1 or sAh > s1 + 1 then return nil end   -- a second change: a stepped taper, linear
      -- (the layout after it must be sample i + 1's)
      local nR2 = select(2, edgeAt(m, ahead, nxt, nxt))
      if n2 ~= qN or abs(nR2 - qR) > 0.25 and abs(r2 - qR) > 0.25 then return nil end
      found = sAh
    end
    if found and ekey(ahead, nxt) == qK then return found end
    cur, ahead, sAh, lAh = ahead, nxt, sN, lN
  end
  return nil
end

function joints(cw, g, i0, K, now)
  local mp = rawget(_G, 'map')
  if not (mp and mp.getMap) then return end
  local m
  for i = i0 - K, i0 + K - 1 do
    local P, Q = g.k[i], g.k[i + 1]
    if P and Q and P.ok and Q.ok and P.ta and Q.ta then
      local jt = P.joint
      if not jt or jt.ta0 ~= P.ta or jt.tb0 ~= P.tb or jt.ta1 ~= Q.ta or jt.tb1 ~= Q.tb or now - jt.t >= M.REMEASURE_S then
        local n, w = ours(cw, (i + 0.5) * M.STEP)
        local hw = (n - 1) / 2 * w
        local d = max(abs(Q.ta - P.ta + (Q.tb - P.tb) * hw), abs(Q.ta - P.ta - (Q.tb - P.tb) * hw))
        local old = jt
        jt = { ta0 = P.ta, tb0 = P.tb, ta1 = Q.ta, tb1 = Q.tb, t = now }
        if d > M.JOINT_M and P.edges and Q.edges then
          if not m then
            local ok, r = pcall(mp.getMap)
            m = ok and r and r.nodes and r or false
          end
          if not m then return end
          M.stats.jointSearches = (M.stats.jointSearches or 0) + 1
          local sJ = findJoint(cw, m, P, Q, i * M.STEP, (i + 1) * M.STEP)
          if sJ then
            jt.s = sJ
            jt.T = max(M.JOINT_MIN, min(M.JOINT_MAX, M.JOINT_PER_M * d))
            if not (old and old.s) then M.stats.joints = M.stats.joints + 1 end
          end
        end
        P.joint = jt
      end
    end
  end
end

-- measure up to `budget` samples nearest sCentre first (new ones, then unknown ones due a retry), and ease every
-- known sample in range towards its measurement (dt: s since the last call)
function M.update(cw, sCentre, budget, zAt, dt)
  if not M.ON then return 0 end
  local g = st(cw)
  local now = clock()
  if not dt then dt = g.lastT and min(0.25, max(0, now - g.lastT)) or 0; g.lastT = now end
  local i0 = floor(sCentre / M.STEP + 0.5)
  local n = floor(cw.line.length / M.STEP)
  local used = 0
  local K = floor(M.RANGE_M / M.STEP)
  local stepA = M.EASE_MS * dt
  local measured = {}
  for k = 0, K do
    for j = 1, (k == 0 and 1 or 2) do
      local i = (k == 0 and i0) or (j == 1 and i0 + k or i0 - k)
      if i >= 0 and i <= n then
        local smp = g.k[i]
        if (not smp or now - smp.t >= (smp.ok and M.REMEASURE_S or M.RETRY_S)) and used < budget then
          used = used + 1
          M.stats.checks = M.stats.checks + 1
          local a, b, cands, edges = measure(cw, i * M.STEP, zAt)
          local missed = false
          if a and smp and smp.ok and smp.free and cands then
            local offered = false
            for c = 1, #cands, 2 do if abs(cands[c] - smp.free) <= M.STICK_M then offered = true end end
            -- a flip back to the pick this sample last left waits out MISS_N like a lane-sized jump (two edges a metre
            -- apart offered in turn flipped it every 8 s: contrarian on the FLIP_M change)
            local back = smp.prev and abs(a - smp.prev) <= M.STICK_M
            if offered then smp.miss, smp.pend = nil, nil
            elseif abs(a) < abs(smp.free) - M.SWITCH_M and not back then
              -- a pick clearly nearer our line is taken at once: a first pick on another road that is gone once ours
              -- streams in (contrarian on the round 14c code #1)
              smp.miss, smp.pend = nil, nil
            elseif abs(a - smp.free) < M.FLIP_M and not back then
              -- a change under a lane-sized FLIP_M (a refinement of the same edge) is taken once a quick re-measure,
              -- CONFIRM_S later, agrees (lanes-ut-i80: samples 0.8 m off for 24 s)
              -- (a confirm that disagrees counts as a miss: re-measures alternating around a pick no longer offered
              -- re-pended forever, contrarian on the confirm rule #1)
              if smp.pend and (abs(a - smp.pend) <= M.STICK_M or (smp.miss or 0) >= M.MISS_N) then
                smp.miss, smp.pend = nil, nil
              else
                if smp.pend then smp.miss = (smp.miss or 0) + 1 end
                smp.pend, smp.t, missed = a, now - M.REMEASURE_S + M.CONFIRM_S, true
              end
            elseif (smp.miss or 0) < M.MISS_N then smp.miss, smp.pend, smp.t, missed = (smp.miss or 0) + 1, nil, now, true
            else smp.miss, smp.pend = nil, nil end
          end
          if a and not missed then
            if smp and smp.ok then
              -- a re-measure keeps the sample's own pick while the game still offers it: at a lane-count taper on
              -- I-405 the closest-road probes found another edge of the game's road at every other re-measure and
              -- whole stretches flipped a game lane and back (lanes-i405, round 13 run)
              if smp.free and cands then
                local keep, kb
                for c = 1, #cands, 2 do
                  if abs(cands[c] - smp.free) <= M.STICK_M and (not keep or abs(cands[c] - smp.free) < abs(keep - smp.free))
                  then keep, kb = cands[c], cands[c + 1] end
                end
                if keep and abs(a) >= abs(keep) - M.SWITCH_M then a, b = keep, kb end
              end
              if smp.free and abs(a - smp.free) > M.STICK_M then smp.prev = smp.free end
              smp.free, smp.cands, smp.t, smp.why, smp.edges = a, cands, now, nil, edges
            else
              -- first measurement: start from what the neighbours show, so nothing jumps
              local na, nb = M.mapAB(cw, i * M.STEP)
              smp = { a = na, b = nb, ta = a, tb = b, ok = true, t = now, free = a, cands = cands, edges = edges }
              g.k[i] = smp
            end
            measured[#measured + 1] = i
          elseif missed then
            smp.why = nil                -- kept as it is (smp.miss / smp.pend set above)
          elseif not smp then
            g.k[i] = { ok = false, t = now, why = b }
          else
            smp.t, smp.why = now, b
          end
        elseif smp and smp.ok and (smp.a ~= smp.ta or smp.b ~= smp.tb) then
          local da = smp.ta - smp.a
          smp.a = abs(da) <= stepA and smp.ta or smp.a + (da > 0 and stepA or -stepA)
          local db = smp.tb - smp.b
          local stepB = stepA / 6
          smp.b = abs(db) <= stepB and smp.tb or smp.b + (db > 0 and stepB or -stepB)
        end
      end
    end
  end
  if #measured > 0 then choose(g, measured) end
  joints(cw, g, i0, K, now)
  return used
end

-- a sample's shown (a, b); where it is unknown the nearest known one, held for HOLD samples and then eased to no change
-- over FADE samples (contrarian review 2026-12-04: a hard edge after 2 samples moved cars up to 4 m at once)
-- A gap with known samples on both sides (within GAP samples) is interpolated between them (contrarian review 2 #8:
-- each side held its value and they met in one 25 m step)
M.HOLD, M.FADE, M.GAP = 4, 8, 16
function sampleAB(g, i)
  local smp = g.k[i]
  if smp and smp.ok then return smp.a, smp.b end
  local L, R, dl, dr
  for d = 1, M.GAP do
    if not L then local p = g.k[i - d]; if p and p.ok then L, dl = p, d end end
    if not R then local q = g.k[i + d]; if q and q.ok then R, dr = q, d end end
    if L and R then break end
  end
  if L and R then
    local f = dl / (dl + dr)
    return L.a + (R.a - L.a) * f, L.b + (R.b - L.b) * f
  end
  local hit, d = L or R, dl or dr
  if hit and d <= M.HOLD + M.FADE then
    local f = d <= M.HOLD and 1 or 1 - (d - M.HOLD) / M.FADE
    return hit.a * f, 1 + (hit.b - 1) * f
  end
  return nil
end

-- the map of state g at s, or nil where nothing is known
function mapG(g, s)
  local u = s / M.STEP
  local i = floor(u)
  local a0, b0 = sampleAB(g, i)
  local a1, b1 = sampleAB(g, i + 1)
  if not a0 and not a1 then return nil end
  a0, b0 = a0 or a1, b0 or b1
  a1, b1 = a1 or a0, b1 or b0
  local f = u - i
  -- a joint (see joints): the change made close round the game's node, not across the whole 25 m
  local P, Q = g.k[i], g.k[i + 1]
  local jt = P and P.joint
  if jt and jt.s and Q and Q.ok and P.ok and jt.ta0 == P.ta and jt.ta1 == Q.ta and jt.tb0 == P.tb and jt.tb1 == Q.tb then
    local s0 = i * M.STEP
    local t0 = max(s0, min(s0 + M.STEP - jt.T, jt.s - jt.T / 2))
    f = max(0, min(1, (s - t0) / jt.T))
    f = f * f * (3 - 2 * f)
  end
  return a0 + (a1 - a0) * f, b0 + (b1 - b0) * f
end

-- the map at s: (a, b) with latGame = a + b lat; (0, 1) where nothing is known
function M.mapAB(cw, s)
  if not M.ON or not cw or s ~= s then return 0, 1 end
  local g = M.state[cw.id]
  if not g or g.line ~= cw.line then return 0, 1 end
  local a, b = mapG(g, s)
  if a then return a, b end
  return 0, 1
end

-- our lateral offset (m right of our line, micro's lat) -> the game's (m right of our line, where it is drawn)
function M.map(cw, s, lat)
  local a, b = M.mapAB(cw, s)
  return a + b * (lat or 0)
end

-- the inverse: where the game's lateral offset (e.g. the player's) falls in our lanes
function M.unmap(cw, s, latGame)
  local a, b = M.mapAB(cw, s)
  return ((latGame or 0) - a) / b
end

-- 0.9.3 API: the shift at our centre line
function M.at(cw, s)
  local a = M.mapAB(cw, s)
  return a
end

M._choose = function(g, measured) return choose(g, measured) end

return M
