-- Road audit (0.8.2 overnight, Aidan's list: floating cars, cars not on their lanes, cars off the road on I-90, no
-- traffic on the other carriageway). One chunk for the harness `lua {code}` command; changes nothing.
-- Within AUDIT_M of the player, every STEP_M along each carriageway of the loaded corridor:
--   align    distance from our line to the nearest road of the game's own road graph (map.findClosestRoad), and the
--            game road's width against ours (lanes x laneWidth). Earth builds its roads from OSM, our lines come from
--            the US data: a big distance = our cars drive beside the road the player sees.
--   profile  our road height (ground.at, what LOD 1 / LOD 2 cars stand on) against a ray onto the surface there
--   cars     every model car drawn as LOD 0 / LOD 1 (zSmooth = its drawn height) against the surface under it
--   counts   cars on each carriageway within 1.5 km of the player (the other direction empty = "no oncoming")
local AUDIT_M, STEP_M = 2000, 50
local out = {}
local main = rawget(_G, 'hwTraffic_main')
local S = main and main.S
local P = function(n) return package.loaded['hwTraffic/' .. n] end
local geo, world, ground, micro, config = P('geo'), P('world'), P('ground'), P('micro'), P('config')
if not (S and S.W and S.cor) then return { err = 'no corridor' } end
local pv = world.playerVehicle()
if not pv then return { err = 'no player' } end
local pp = pv:getPosition()
local function r1(x) return x and math.floor(x * 10 + 0.5) / 10 or nil end
local function pct(xs, p)
  if #xs == 0 then return nil end
  table.sort(xs)
  return xs[math.max(1, math.min(#xs, math.floor(#xs * p / 100 + 0.5)))]
end
out.player = { cw = S.playerCw, s = S.player and r1(S.player.s), lane = S.player and S.player.lane, onC = S.onCorridor,
  x = r1(pp.x), y = r1(pp.y), z = r1(pp.z), name = S.cor.name, us = S.cor.us and { s0 = S.cor.us.s0, s1 = S.cor.us.s1 } }
local hasMap = rawget(_G, 'map') and map.findClosestRoad and map.getMap
local mapNodes = hasMap and map.getMap().nodes
out.cways = {}
for _, id in ipairs(S.cor.order) do
  local cw = S.cor.cways[id]
  local L = cw.line.length
  local r = { id = id, name = cw.name, len = math.floor(L), cars = #S.W.mic[id].cars }
  local sP = geo.project(cw.line, pp.x, pp.y)
  r.sPlayer = r1(sP)
  if sP then
    local offs, wid, worst, nBadAlign = {}, {}, {}, 0
    local pErr, nEst, nBadProf, worstP = {}, 0, 0, {}
    for s = math.max(0, sP - AUDIT_M), math.min(L, sP + AUDIT_M), STEP_M do
      local x, y, zl = geo.sample(cw.line, s, 0)
      local zp = ground.at(cw, s)
      -- profile
      if zp then
        local prof = ground.prof[cw.id]
        local i = math.floor(s / ground.STEP + 0.5)
        if prof and prof.est[i] then nEst = nEst + 1 end
        local gNear = world.groundZ(x, y, zp - 2.5)          -- ray from 1.5 m over our height
        local gTop = world.groundZ(x, y, zp + 21)            -- the first surface from 25 m up
        local e
        if gNear and math.abs(gNear - zp) < 0.8 then e = gNear - zp
        elseif gTop then e = gTop - zp
        elseif gNear then e = gNear - zp end
        if e then
          pErr[#pErr + 1] = math.abs(e)
          if math.abs(e) > 1.5 then
            nBadProf = nBadProf + 1
            if #worstP < 6 then worstP[#worstP + 1] = { s = math.floor(s), err = r1(e), est = prof and prof.est[i] or false } end
          end
        end
      end
      -- alignment against the game's road graph
      if hasMap then
        local ok, n1, n2, d = pcall(map.findClosestRoad, vec3(x, y, zp or zl))
        if ok and n1 and d then
          offs[#offs + 1] = d
          local a, b = mapNodes[n1], mapNodes[n2]
          if a and b then wid[#wid + 1] = (a.radius + b.radius) end
          if d > 4 then
            nBadAlign = nBadAlign + 1
            if #worst < 6 then worst[#worst + 1] = { s = math.floor(s), d = r1(d), x = r1(x), y = r1(y) } end
          end
        end
      end
    end
    local nl = cw.cells.lanes[math.max(1, math.min(cw.cells.n, math.floor(sP / cw.cells.len) + 1))]
    r.align = { n = #offs, p50 = r1(pct(offs, 50)), p90 = r1(pct(offs, 90)), max = r1(pct(offs, 100)), over4m = nBadAlign,
      worst = worst, gameWidth_p50 = r1(pct(wid, 50)), ourWidth = r1(nl * config.v.laneWidth_m), lanes = nl }
    r.profile = { n = #pErr, p50 = r1(pct(pErr, 50)), p90 = r1(pct(pErr, 90)), max = r1(pct(pErr, 100)), over1_5m = nBadProf,
      estimated = nEst, worst = worstP }
    -- cars on this carriageway within 1.5 km of the player
    local near, drawn, bad, worstC = 0, 0, 0, {}
    for _, c in ipairs(S.W.mic[id].cars) do
      if math.abs(c.s - sP) < 1500 then near = near + 1 end
      if (c.tier == 'puppet' or c.tier == 'near') and c.zSmooth then
        drawn = drawn + 1
        local x, y = micro.pose(S.W.mic[id], c, S.W.alpha)
        local g = world.groundZ(x, y, c.zSmooth - 1)        -- ray from 3 m over the drawn height
        local dz = g and (c.zSmooth - g) or nil
        if dz and math.abs(dz) > 1.0 then
          bad = bad + 1
          if #worstC < 6 then worstC[#worstC + 1] = { id = c.id, tier = c.tier, s = math.floor(c.s), dz = r1(dz) } end
        elseif not dz then
          bad = bad + 1
          if #worstC < 6 then worstC[#worstC + 1] = { id = c.id, tier = c.tier, s = math.floor(c.s), dz = 'no surface 3 m under' } end
        end
      end
    end
    r.cars = { within1500 = near, drawnLod01 = drawn, offSurface = bad, worst = worstC }
  end
  out.cways[#out.cways + 1] = r
end
out.ground = ground.stats
out.stream = P('stream') and P('stream').stats
out.hasMap = hasMap and true or false
return require('hwTraffic/diag').json(out)
