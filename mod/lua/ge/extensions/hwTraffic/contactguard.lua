-- hwTraffic contact guard: the last line before a model car is drawn (Aidan, 2026-12-04: the player must NEVER touch
-- a model car; any contact is total failure). Every frame, before the puppets and near models are posed, the player's
-- box is taken from the engine (spawn OOBB centre, heading, length, width) and swept over the time the frame is on
-- screen (his motion relative to the car, and his turning). puppets.lua / nearmodels.lua ask hits() with the box they
-- are about to draw (the mesh's own size, not the traffic model's) and hide that object for the frame when it meets
-- his. tiers.lua still binds soft bodies and gives way early; this only catches what its predictions miss (a curved
-- path the straight-line reach cannot see, the frame of lag, a mesh wider than the model car, a ghost of a slid
-- stand-in). Offline stress (tests/lua/stress, 2026-12-04) found each of those.
local world = require('hwTraffic/world')

local M = {}
M.stats = { hidden = 0, frames = 0 }
M.PAD_M = 0.03          -- metres: kept tiny, a car pacing him 0.28 m off his side in the next lane must not blink
M.Z_M = 3.0             -- another level (an overpass, a ramp above) is not him
local P = nil           -- this frame's player: { x, y, z, ux, uy, hl, hw, vx, vy, T, rot }
local last = nil        -- last frame's heading, for his yaw rate

-- dt: the frame time. Call once per frame before the models are posed.
function M.update(dt)
  P = nil
  local veh = world.playerVehicle and world.playerVehicle()
  if not veh then return end
  local ok = pcall(function()
    local c = world.vehCentre(veh)
    local d = veh:getDirectionVector()
    local vel = veh:getVelocity()
    local n = math.sqrt(d.x * d.x + d.y * d.y)
    if not c or n < 1e-3 then return end
    local ux, uy = d.x / n, d.y / n
    local len = world.vehLength(veh) or 4.6
    local wid = world.vehWidth(veh) or 1.9
    local T = 2 * math.max(dt or 0, 1 / 30)     -- GE reads his physics up to a frame old
    -- yaw rate from the heading change over the last frame (a weave turns the corners out by omega x half diagonal)
    local om = 0
    if last and dt and dt > 1e-4 then
      local cr = last.ux * uy - last.uy * ux
      local dp = last.ux * ux + last.uy * uy
      om = math.abs(math.atan2(cr, dp)) / dt
    end
    last = { ux = ux, uy = uy }
    local hd = math.sqrt((len / 2) ^ 2 + (wid / 2) ^ 2)
    P = { x = c.x, y = c.y, z = c.z, ux = ux, uy = uy, hl = len / 2, hw = wid / 2, vx = vel.x, vy = vel.y, T = T,
      rot = math.min(1.0, om * hd * T) }
  end)
  if not ok then P = nil end
  M.stats.frames = M.stats.frames + 1
end

-- Would a model car drawn at centre (x, y, z) heading (dx, dy), len x width, moving at (cvx, cvy) m/s (its drawn
-- velocity: lane changes included; 0 for a ghost frozen where its car was) meet him while this frame is on screen?
-- An exact swept test (contrarian on the guard, 2026-12-04): his box moves by w = (his velocity - the car's) x T; on
-- every axis his range is widened only on the side he moves to, plus the axis across w. No box grown around a diagonal
-- move (that flickered cars passing a stopped car at an angle).
local function proj(cx, cy, fx, fy, hl, hw, ax, ay)
  local c = cx * ax + cy * ay
  local r = hl * math.abs(fx * ax + fy * ay) + hw * math.abs(-fy * ax + fx * ay)
  return c - r, c + r
end
function M.hits(x, y, z, dx, dy, len, width, cvx, cvy)
  local p = P
  if not p or not x then return false end
  if z and p.z and math.abs(z - p.z) > M.Z_M then return false end
  cvx, cvy = cvx or 0, cvy or 0
  local wx, wy = (p.vx - cvx) * p.T, (p.vy - cvy) * p.T
  local rx, ry = x - p.x, y - p.y
  local reach = p.hl + p.hw + len / 2 + width / 2 + 2 + math.sqrt(wx * wx + wy * wy)
  if rx * rx + ry * ry > reach * reach then return false end
  local n = math.sqrt(dx * dx + dy * dy)
  if n < 1e-6 then return false end
  local fx, fy = dx / n, dy / n
  local hl, hw = p.hl + p.rot + M.PAD_M, p.hw + p.rot + M.PAD_M
  local wl = math.sqrt(wx * wx + wy * wy)
  local axes = { p.ux, p.uy, -p.uy, p.ux, fx, fy, -fy, fx }
  if wl > 1e-6 then axes[9], axes[10] = -wy / wl, wx / wl end
  for i = 1, #axes, 2 do
    local ax, ay = axes[i], axes[i + 1]
    local a0, a1 = proj(p.x, p.y, p.ux, p.uy, hl, hw, ax, ay)
    local m = wx * ax + wy * ay
    if m < 0 then a0 = a0 + m else a1 = a1 + m end
    local b0, b1 = proj(x, y, fx, fy, len / 2, width / 2, ax, ay)
    if a1 <= b0 or b1 <= a0 then return false end
  end
  return true
end

-- the guard is off without a player (main.lua: while the capture's top-down shots hide him)
function M.clear() P = nil end

return M
