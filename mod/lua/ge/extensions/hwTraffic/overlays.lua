-- hwTraffic overlays: what the model thinks, drawn in the world. Each layer has a checkbox (config.o):
--   tiers    a marker over every model car near the camera: green real, blue puppet, grey micro, orange yielding
--   reach    reach time (s) over the candidates for a real slot
--   swaps    a flash where a swap happened in the last 2 s (green in, red out)
--   macro    the macro cells along the road, coloured by speed, with density/speed text near the camera
--   micro    the micro window edges and blocks
--   routes   the corridor line ahead of each real car (where its route goes)
--   overlap  the player's padded box and puppets that touch it
--   replay   ghost markers from a loaded recording
--   quality  the corridor coloured by data-quality grade (A green .. E red), a label where the data source changes
local config = require('hwTraffic/config')
local usdata = require('hwTraffic/usdata')
local world = require('hwTraffic/world')
local geo = require('hwTraffic/geo')
local micro = require('hwTraffic/micro')
local real = require('hwTraffic/real')
local recorder = require('hwTraffic/recorder')

local M = {}

local CYAN = { 0.1, 0.9, 0.9, 0.9 }
local GREEN, BLUE, GREY, ORANGE, RED, WHITE, YELLOW = { 0.1, 0.9, 0.2, 0.9 }, { 0.2, 0.5, 1, 0.9 },
  { 0.6, 0.6, 0.6, 0.7 }, { 1, 0.55, 0.1, 0.95 }, { 1, 0.15, 0.1, 0.95 }, { 1, 1, 1, 1 }, { 1, 0.9, 0.1, 0.9 }

local function speedColour(kmh, vf)
  local r = math.max(0, math.min(1, kmh / math.max(vf, 1)))
  return { 1 - r, r, 0.1, 0.8 }
end

local function poseText(e)
  local veh = world.getObj(e.vid)
  if not veh then return nil end
  local p = veh:getPosition()
  return p.x, p.y, p.z
end

local function near(cam, x, y, r) return (x - cam.x) ^ 2 + (y - cam.y) ^ 2 < r * r end

local function gradeCol(g, a)
  local c = usdata.GRADE_COLOUR[g] or { 0.6, 0.6, 0.6 }
  return { c[1], c[2], c[3], a or 0.9 }
end

-- the corridor within 2.5 km of the camera, 1.5 m over the road, coloured by grade; a label at each data change
function M.drawQuality(W, cam)
  local nowYear = tonumber(os.date('%Y'))
  for _, id in ipairs(W.cor.order) do
    local cw = W.cor.cways[id]
    local data = cw.spec and cw.spec.data
    local runs = (data and data.runs and #data.runs > 0) and data.runs or { { 0, cw.line.length, -1 } }
    for _, r in ipairs(runs) do
      local info = r[3] >= 0 and data.infos[r[3] + 1] or usdata.infoFromDemand(cw, nowYear)
      local col = gradeCol(info and info.grade)
      local s1 = math.min(r[2], cw.line.length)
      local px, py, pz
      local s = r[1]
      while true do
        local x, y, z = geo.sample(cw.line, s, 0)
        if near(cam, x, y, 2500) then
          if px then world.drawLine(px, py, pz + 1.5, x, y, z + 1.5, col) end
          px, py, pz = x, y, z
          if s == r[1] and info and near(cam, x, y, 700) then
            world.drawText(x, y, z + 4, string.format('%s %d  %s  %s%s  %s/day', info.grade or '?', info.score or 0,
              usdata.RES_LABEL[info.res] or tostring(info.res), tostring(info.src), info.year and (' ' .. info.year) or '',
              info.dirAadt and string.format('%d', math.floor(info.dirAadt + 0.5)) or '?'), col)
          end
        else
          px = nil
        end
        if s >= s1 then break end
        s = math.min(s1, s + 50)
      end
    end
  end
end

function M.draw(S, cam)
  local o = config.o
  if not S.W then return end
  local W = S.W
  -- tiers / reach
  if o.tiers or o.reach then
    for _, id in ipairs(W.cor.order) do
      local ms = W.mic[id]
      for _, c in ipairs(ms.cars) do
        if c.tier ~= 'player' then
          local x, y, z = micro.pose(ms, c, W.alpha)
          z = c.zDraw or z
          if near(cam, x, y, 250) then
            if o.tiers then
              local col = c.tier == 'real' and GREEN or c.tier == 'near' and CYAN or c.tier == 'puppet' and BLUE or GREY
              if c.yieldTo then col = ORANGE end
              if c.promoting then col = YELLOW end
              world.drawSphere(x, y, z + 2.6, 0.25, col)
            end
            if o.reach and c.reachT and c.reachT < 15 then
              world.drawText(x, y, z + 3.2, string.format('%d %.1fs L%d %.0f', c.id, c.reachT, c.lane, c.v * 3.6),
                c.tier == 'real' and GREEN or WHITE)
            end
          end
        end
      end
    end
  end
  -- swaps
  if o.swaps then
    local now = world.now()
    for i = #real.swaps, math.max(1, #real.swaps - 10), -1 do
      local r = real.swaps[i]
      if r.t and now - r.t < 2 and r.x then
        world.drawSphere(r.x, r.y, r.z + 1.5, 1.0 + (now - r.t), r.dir == 'in' and { 0.1, 1, 0.2, 0.35 } or { 1, 0.1, 0.1, 0.35 })
      end
    end
  end
  -- macro cells
  if o.macro then
    for _, id in ipairs(W.cor.order) do
      local cw, st = W.cor.cways[id], W.mac[id]
      local c = cw.cells
      for i = 1, c.n do
        local s0, s1 = (i - 1) * c.len, i * c.len
        local x0, y0, z0 = geo.sample(cw.line, s0, 0)
        if near(cam, x0, y0, 3000) then
          local x1, y1, z1 = geo.sample(cw.line, math.min(s1, cw.line.length), 0)
          local kv, vk, qv = (st.k[i] * 1000 / c.lanes[i]), st.v[i] * 3.6, st.q[i] * 3600 / c.lanes[i]
          local col = speedColour(vk, c.vf[i] * 3.6)
          world.drawLine(x0, y0, z0 + 3, x1, y1, z1 + 3, col)
          world.drawLine(x0, y0, z0 + 3.1, x0, y0, z0 + 3.1 + kv * 0.1, col)
          if near(cam, x0, y0, 900) then
            local inWin = st.windowA and i >= st.windowA and i <= st.windowB
            world.drawText((x0 + x1) / 2, (y0 + y1) / 2, (z0 + z1) / 2 + 4.5,
              string.format('%s%d: %.0f/km/l %.0f km/h %.0f/h/l%s', inWin and '*' or '', i, kv, vk, qv,
                (st.block[i] or 0) > 0 and ' BLOCK' or ''), col)
          end
        end
      end
    end
  end
  -- data quality
  if o.quality then M.drawQuality(W, cam) end
  -- micro window and blocks
  if o.micro then
    for _, id in ipairs(W.cor.order) do
      local ms, cw = W.mic[id], W.cor.cways[id]
      if ms.sA then
        for _, s in ipairs({ ms.sA, ms.sB }) do
          local n = cw.cells.lanes[math.max(1, math.min(cw.cells.n, math.floor(s / cw.cells.len) + 1))]
          local half = n * config.v.laneWidth_m / 2
          local xa, ya, za = geo.sample(cw.line, math.min(s, cw.line.length), -half)
          local xb, yb, zb = geo.sample(cw.line, math.min(s, cw.line.length), half)
          world.drawLine(xa, ya, za + 0.5, xb, yb, zb + 0.5, YELLOW)
          world.drawLine(xa, ya, za + 3, xb, yb, zb + 3, YELLOW)
          world.drawText((xa + xb) / 2, (ya + yb) / 2, za + 3.5, s == ms.sA and 'micro window start' or 'micro window end', YELLOW)
        end
      end
      for _, b in ipairs(ms.blocks) do
        local x, y, z = geo.sample(cw.line, b.s0, micro.laneLat(cw, b.lane, b.s0))
        world.drawBox(x, y, z, 1, 0, 2, 2, 1.2, RED)
        world.drawText(x, y, z + 2, 'block lane ' .. b.lane, RED)
      end
    end
  end
  -- routes of real cars: the next 600 m of the corridor in their lane
  if o.routes then
    for _, e in ipairs(real.pool) do
      if e.state == 'bound' and e.car and e.cw then
        local cw = e.cw
        local px, py, pz
        for d = 0, 600, 50 do
          local s = math.min(cw.line.length, e.car.s + d)
          local x, y, z = geo.sample(cw.line, s, micro.laneLat(cw, math.max(0, e.car.lane), s))
          if px then world.drawLine(px, py, pz + 0.6, x, y, z + 0.6, GREEN) end
          px, py, pz = x, y, z
        end
        if e.routeErr then
          local x, y, z = poseText(e)
          if x then world.drawText(x, y, z + 3.5, 'route: ' .. e.routeErr, RED) end
        end
      end
    end
  end
  -- overlap boxes
  if o.overlap and S.onCorridor and S.playerX then
    local pad = config.v.overlapPad_m
    world.drawBox(S.playerX, S.playerY, (S.playerVeh and S.playerVeh:getPosition().z or 0) - 0.5, S.playerDx, S.playerDy,
      S.player.len + 2 * pad, 1.9 + 2 * pad, 0.1, { 1, 1, 0, 0.35 })
  end
  -- replay ghosts
  local snap = recorder.replay and recorder.replayStep(0)
  if snap then
    for _, row in ipairs(snap.cars) do
      local id = W.cor.order[row[2]]
      local cw = id and W.cor.cways[id]
      if cw then
        local x, y, z = geo.sample(cw.line, math.max(0, row[3] - 2.3), row[7] or 0)
        if near(cam, x, y, 600) then
          local col = row[6] == 2 and GREEN or row[6] == 1 and BLUE or row[6] == 3 and WHITE or GREY
          world.drawBox(x, y, z, 1, 0, 1, 1, 0.3, { col[1], col[2], col[3], 0.5 })
        end
      end
    end
  end
end

return M
