-- hwTraffic lineup: a visual check of the puppet meshes in game (debug window > Models). Places every mesh variant
-- in a row beside the player or across the road ahead at a chosen distance, as puppets would be drawn (TSStatic,
-- paint through the instance colour), with a label over each. Two rows: the one-detail-level files (<name>.dae,
-- what puppets use by default) and the two-level files (<name>_lod.dae, config.t.puppetLodShapes). Driving away from
-- the row, or the distance buttons, show where the far level takes over and whether the meshes face forward
-- (the yellow arrows point the way puppets drive; if the cars face the other way, puppetFlip is needed).
-- Nothing here touches the traffic model. Every engine call is pcall'd.
local config = require('hwTraffic/config')
local world = require('hwTraffic/world')
local shapes = require('hwTraffic/shapes')
local cars = require('hwTraffic/cars')
local puppets = require('hwTraffic/puppets')

local M = {}

M.GROUP = 'hwTrafficLineup'
M.items = {}          -- { id, variant, lod, x, y, z, dx, dy }
M.paint = 0           -- paint offset into cars.COLORS (cycled by the button)
M.distance = nil      -- nil = beside the player, else metres ahead
M.error = nil

local function group()
  local g = scenetree.findObject(M.GROUP)
  if g then return g end
  puppets.loadMaterials()
  g = createObject('SimGroup')
  g.canSave = false
  g:registerObject(M.GROUP)
  scenetree.MissionGroup:addObject(g)
  return g
end

function M.clear()
  for _, it in ipairs(M.items) do
    local o = scenetree.findObjectById(it.id)
    if o then pcall(function() o:delete() end) end
  end
  M.items = {}
  local g = scenetree.findObject(M.GROUP)
  if g then pcall(function() g:delete() end) end
end

local function colorFor(i)
  local c = cars.COLORS[((i - 1 + M.paint) % #cars.COLORS) + 1]
  return string.format('%.3f %.3f %.3f 1', c[1], c[2], c[3])
end

-- Slots: beside the player = two rows parallel to the car, 9 m and 14 m to the right; ahead = two rows across the
-- view at the chosen distance (near-level row first). Returns a list of { x, y, dx, dy } per variant per row.
local function slots(p, dir, right, n, distance)
  local out = {}
  if not distance then
    for row = 1, 2 do
      local off = 9 + (row - 1) * 5
      local along = 0
      for i = 1, n do
        local vr = shapes.VARIANTS[i]
        along = along + vr.len / 2
        out[#out + 1] = { x = p.x + right.x * off + dir.x * along, y = p.y + right.y * off + dir.y * along,
          dx = dir.x, dy = dir.y, row = row, i = i }
        along = along + vr.len / 2 + 2.5
      end
    end
  else
    for row = 1, 2 do
      local fwd = distance + (row - 1) * 25
      local total = 0
      for i = 1, n do total = total + shapes.VARIANTS[i].width + 1.6 end
      local across = -total / 2
      for i = 1, n do
        local vr = shapes.VARIANTS[i]
        across = across + vr.width / 2 + 0.8
        out[#out + 1] = { x = p.x + dir.x * fwd + right.x * across, y = p.y + dir.y * fwd + right.y * across,
          dx = dir.x, dy = dir.y, row = row, i = i }
        across = across + vr.width / 2 + 0.8
      end
    end
  end
  return out
end

-- distance = nil (beside the player) or metres ahead
function M.show(distance)
  M.clear()
  M.error = nil
  local veh = world.playerVehicle()
  if not veh then M.error = 'no player vehicle'; return false end
  local ok, err = pcall(function()
    local p, _, d = world.vehPose(veh)
    local dl = math.sqrt(d.x * d.x + d.y * d.y)
    local dir = { x = d.x / dl, y = d.y / dl }
    local right = { x = dir.y, y = -dir.x }
    local g = group()
    for _, s in ipairs(slots(p, dir, right, #shapes.VARIANTS, distance)) do
      local vr = shapes.VARIANTS[s.i]
      local lod = s.row == 2
      local o = createObject('TSStatic')
      o:setField('shapeName', 0, puppets.shapeFile(vr, lod))
      o:setField('collisionType', 0, 'None')
      o:setField('decalType', 0, 'None')
      o.useInstanceRenderData, o.canSave = true, false
      o:setField('instanceColor', 0, colorFor(s.i))
      o:registerObject('')
      g:addObject(o)
      local z = world.groundZ(s.x, s.y, p.z + 2) or p.z
      local fx, fy = s.dx, s.dy
      if config.t.puppetFlip then fx, fy = -fx, -fy end
      local q = quatFromDir(vec3(fx, fy, 0), vec3(0, 0, 1))
      o:setPosRot(s.x, s.y, z, q.x, q.y, q.z, q.w)
      o:updateInstanceRenderData()
      M.items[#M.items + 1] = { id = o:getID(), variant = vr, lod = lod, x = s.x, y = s.y, z = z, dx = s.dx, dy = s.dy }
    end
  end)
  if not ok then M.error = tostring(err); return false end
  M.distance = distance
  return true
end

function M.repaint()
  M.paint = M.paint + 1
  for k, it in ipairs(M.items) do
    local o = scenetree.findObjectById(it.id)
    if o then
      pcall(function()
        o:setField('instanceColor', 0, colorFor(((k - 1) % #shapes.VARIANTS) + 1))
        o:updateInstanceRenderData()
      end)
    end
  end
end

-- labels and arrows, every frame while the lineup is out (called from the debug window)
function M.update(cam)
  if #M.items == 0 then return end
  for _, it in ipairs(M.items) do
    local vr = it.variant
    local h = it.z + vr.height + 0.6
    local d = cam and math.sqrt((it.x - cam.x) ^ 2 + (it.y - cam.y) ^ 2) or 0
    world.drawText(it.x, it.y, h, string.format('%s%s  %d m', vr.name, it.lod and ' (2 LOD)' or '', math.floor(d + 0.5)),
      { 1, 1, 1, 1 })
    world.drawLine(it.x, it.y, h - 0.3, it.x + it.dx * 3, it.y + it.dy * 3, h - 0.3, { 1, 1, 0, 1 })
  end
end

function M.count() return #M.items end

return M
