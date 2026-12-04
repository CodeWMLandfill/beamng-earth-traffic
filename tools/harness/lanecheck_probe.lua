-- Lane check (owner 2026-12-04: "cars still don't line up with lanes"; the game AI stays in its lanes). For every
-- model car (not a soft body) within RANGE_M of the player, where it is drawn (micro.pose) against the nearest lane
-- centre of the game's road graph (the lanes BeamNG's AI drives: the edge under the car that runs its way, lanes
-- string and radius; computed here on its own, not with lanefix). Pass: p95 under 0.5 m.
--   sample   adds one look at every car in range
--   summary  percentiles of the lateral error (m), and the share within 0.3 / 0.6 m
local MODE = '%s'
local RANGE_M = 250
local P = function(n) return package.loaded['hwTraffic/' .. n] end
local micro = P('micro')
local main = rawget(_G, 'hwTraffic_main')
if not (micro and main and main.S and main.S.W and main.S.cor) then return { err = 'mod not loaded' } end
local S = main.S
local L = rawget(_G, '__hwtLanes') or { errs = {}, errsRamp = {}, none = 0, wrongWay = 0, unloaded = 0, far = 0, looks = 0, bad = {} }
rawset(_G, '__hwtLanes', L)
local function pct(t, q)
  if #t == 0 then return nil end
  local c = {}
  for i, v in ipairs(t) do c[i] = v end
  table.sort(c)
  return math.floor(c[math.max(1, math.min(#c, math.floor(#c * q + 0.5)))] * 1000 + 0.5) / 1000
end
if MODE == 'sample' then
  local m = map.getMap()
  local pp = be:getPlayerVehicle(0):getPosition()
  -- the error to the nearest lane centre of our direction on edge (n1, n2), or nil + why
  local function errOn(n1, n2, x, y, dx, dy)
    local A, B = m.nodes[n1], m.nodes[n2]
    local e = A and B and ((A.links or {})[n2] or (B.links or {})[n1])
    if not e then return nil, 'none' end
    local inN = e.inNode == n2 and n2 or n1
    local outN = inN == n1 and n2 or n1
    local pa = e.inPos or m.nodes[inN].pos
    local pb = e.outPos or m.nodes[outN].pos
    local ra = e.inRadius or m.nodes[inN].radius
    local rb = e.outRadius or m.nodes[outN].radius
    local ex, ey = pb.x - pa.x, pb.y - pa.y
    local l = math.sqrt(ex * ex + ey * ey)
    if l <= 1 then return nil, 'none' end
    local ux, uy = ex / l, ey / l
    if math.abs(ux * dx + uy * dy) <= 0.95 then return nil, 'crossing' end
    local fwd = ux * dx + uy * dy > 0
    local tRaw = ((x - pa.x) * ux + (y - pa.y) * uy) / l
    local t = math.max(0, math.min(1, tRaw))
    local r = ra + (rb - ra) * t
    local off = (x - (pa.x + ex * t)) * uy - (y - (pa.y + ey * t)) * ux
    -- the closest edge ends far from the car: the game's graph is not loaded there yet (Earth streams it round the
    -- player; diag-ut-edges 2026-12-04: I-80's own edges appeared there once he drove near), not a lane error
    local gx, gy = x - (pa.x + ex * t), y - (pa.y + ey * t)
    -- (only past the edge's end: a car beside a loaded edge, however far, is an error: contrarian on the round 6 #4)
    if (tRaw < 0 or tRaw > 1) and gx * gx + gy * gy > (r + 10) ^ 2 then return nil, 'unloaded' end
    -- beside a loaded edge but far off it: another road (a frontage road while ours is not loaded), its own bucket so
    -- it neither hides nor skews the lane errors (contrarian on the round 7 code #5)
    if gx * gx + gy * gy > (r + 10) ^ 2 then return nil, 'far' end
    local lanes = e.lanes or ''
    local N = #lanes
    local best
    for i = 1, N do
      if (lanes:sub(i, i) == '+') == fwd then
        local centre = -r + (i - 0.5) * 2 * r / N
        local d = math.abs(off - centre)
        if not best or d < best then best = d end
      end
    end
    if not best then return nil, 'wrongWay' end
    return best, lanes, r
  end
  for _, id in ipairs(S.cor.order) do
    local ms = S.W.mic[id]
    for _, car in ipairs(ms and ms.cars or {}) do
      if car ~= S.player and not car.vid and (car.tier == 'near' or car.tier == 'puppet') and (car.lcT == nil) then
        local x, y, z, dx, dy = micro.pose(ms, car, S.W.alpha)
        if x and (x - pp.x) ^ 2 + (y - pp.y) ^ 2 < RANGE_M * RANGE_M then
          L.looks = L.looks + 1
          -- the game edges at the car and one lane to each side (a ramp or a collector beside the carriageway can be the
          -- closest edge to a car on the carriageway): the nearest lane centre of our direction on any of them
          local best, lanesB, rB, why
          for _, k in ipairs({ 0, 3.65, -3.65 }) do
            local ok, n1, n2 = pcall(map.findClosestRoad, vec3(x + dy * k, y - dx * k, z + 1))
            if ok and n1 and n2 then
              local e, ln, r = errOn(n1, n2, x, y, dx, dy)
              if e and (not best or e < best) then best, lanesB, rB = e, ln, r elseif not e then why = why or ln end
            end
          end
          if not best then
            if why == 'wrongWay' then L.wrongWay = L.wrongWay + 1
            elseif why == 'unloaded' then L.unloaded = L.unloaded + 1
            elseif why == 'far' then L.far = L.far + 1 else L.none = L.none + 1 end
          else
            local key = (car.lane or 0) < 0 and 'errsRamp' or 'errs'
            L[key][#L[key] + 1] = best
            if best > 0.6 and #L.bad < 40 then
              local lf = P('lanefix')
              local g = lf and lf.state[id]
              local sc = car.s - car.len / 2
              local i = math.floor(sc / lf.STEP + 0.5)
              local smp = g and g.k[i]
              L.bad[#L.bad + 1] = { err = math.floor(best * 100) / 100, cw = id, s = math.floor(sc), lane = car.lane,
                n = micro.lanesSmooth and micro.lanesSmooth(ms.cw, sc), lanes = lanesB, r = math.floor(rB * 10) / 10,
                known = smp and smp.ok or false, why = smp and smp.why,
                a = smp and smp.ok and math.floor(smp.a * 100) / 100 or nil }
            end
          end
        end
      end
    end
  end
  return { looks = L.looks, n = #L.errs }
else
  local within = function(x)
    local k = 0
    for _, v in ipairs(L.errs) do if v <= x then k = k + 1 end end
    return #L.errs > 0 and math.floor(k / #L.errs * 1000 + 0.5) / 10 or nil
  end
  local lf = P('lanefix')
  return { looks = L.looks, n = #L.errs, none = L.none, wrongWay = L.wrongWay, unloaded = L.unloaded, far = L.far, p50 = pct(L.errs, 0.5), p95 = pct(L.errs, 0.95),
    within03 = within(0.3), within06 = within(0.6), lanefix = lf and lf.stats or nil, bad = L.bad, jumps = lf and lf.jumps,
    ramp = { n = #L.errsRamp, p50 = pct(L.errsRamp, 0.5), p95 = pct(L.errsRamp, 0.95) } }
end
