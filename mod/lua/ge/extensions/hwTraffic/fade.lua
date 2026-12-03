-- hwTraffic fade: cross-fades between the LODs (0.9; Aidan, 2026-12-03: "please introduce fades between changes").
-- When a car changes LOD, its old look fades out while the new one fades in over config.v.fade_s, so no change is a
-- pop: soft body <- LOD 0 (the soft body fades in, the LOD 0 model out), LOD 0 <-> LOD 1, LOD 1 <-> LOD 2 (the far
-- box or lights). A car that appears from nothing (a new puppet at the edge of the range) fades in too.
--
-- How a mesh fades (UNVERIFIED in game, the overnight `lod1` suite checks it):
--   TSStatic   Torque's distance fade, alphaFadeEnable / alphaFadeStart / alphaFadeEnd / alphaFadeInverse: the engine
--              draws the object at alpha 1 - (d - start) / (end - start) for camera distance d, and not at all past
--              end. Setting start and end round the object's distance each frame gives any alpha we want:
--              start = d - (1 - a) * W, end = start + W. The fields are set only on the few objects fading this
--              frame; at alpha 1 alphaFadeEnable goes back off.
--   vehicle    veh:setMeshAlpha(a, '', false) (the soft body fading in at a swap).
--   LOD 2      the debug drawer's colour alpha.
-- config.t.fadeMode: 'auto' (the above), 'off' (no fades, the old instant change).
local config = require('hwTraffic/config')
local world = require('hwTraffic/world')

local M = {}

M.WIDTH = 4                   -- the alpha ramp's length in metres (any value works; small keeps start > 0.1)
M.stats = { fading = 0, started = 0, set = 0, vehicles = 0, errors = 0 }
M.hold = nil                  -- debug / in-game test: every LOD 0 and LOD 1 object drawn at this alpha (nil = off)

function M.on() return config.t.fadeMode ~= 'off' and (config.v.fade_s or 0) > 0 end
function M.duration() return config.v.fade_s or 0.5 end

-- An item (puppets.lua / nearmodels.lua object record) starts fading in (dir 1) or out (dir -1) from its current
-- alpha. Returns the item.
function M.start(it, dir, now)
  if not M.on() then it.a, it.fadeDir = dir > 0 and 1 or 0, nil; return it end
  it.a = it.a or (dir > 0 and 0 or 1)
  it.fadeDir, it.fadeT = dir, now
  M.stats.started = M.stats.started + 1
  return it
end

-- Advance an item's alpha by dt. Returns its alpha and whether the fade has finished.
function M.step(it, dt)
  local dir = it.fadeDir
  if not dir then return it.a or 1, true end
  local d = M.duration()
  local a = (it.a or 0) + dir * (d > 0 and dt / d or 1)
  if a >= 1 then a = 1; if dir > 0 then it.fadeDir = nil end end
  if a <= 0 then a = 0; if dir < 0 then it.fadeDir = nil end end
  it.a = a
  return a, it.fadeDir == nil
end

-- Pure: alphaFadeStart / alphaFadeEnd that make the engine draw an object at distance d with alpha a.
-- nil = draw it plainly (a = 1, or the camera is inside the car).
function M.window(a, d, w)
  w = w or M.WIDTH
  if a >= 0.999 then return nil end
  local start = d - (1 - a) * w
  if start <= 0.15 then
    -- very close: a shorter ramp so that start stays above the engine's 0.1 m floor
    w = (d - 0.15) / math.max(1 - a, 1e-3)
    if w < 0.02 then return nil end
    start = d - (1 - a) * w
  end
  return start, start + w
end

local function fmt(x) return string.format('%.3f', x) end

-- Puts alpha a on TSStatic o whose origin is at (ox, oy, oz) for camera cam. it.faded remembers whether the
-- object's fade fields are on, so nothing is set on objects at full alpha.
function M.apply(o, it, a, ox, oy, oz, cam)
  if M.hold then a = M.hold end
  if config.t.fadeMode == 'off' then a = 1 end
  local s, e
  if cam and a < 0.999 then
    local d = math.sqrt((ox - cam.x) ^ 2 + (oy - cam.y) ^ 2 + (oz - cam.z) ^ 2)
    s, e = M.window(a, d)
  end
  local ok, err = pcall(function()
    if s then
      if not it.faded then
        o:setField('alphaFadeInverse', 0, '0')
        o:setField('alphaFadeEnable', 0, '1')
        it.faded = true
      end
      o:setField('alphaFadeStart', 0, fmt(s))
      o:setField('alphaFadeEnd', 0, fmt(e))
      M.stats.set = M.stats.set + 1
    elseif it.faded then
      o:setField('alphaFadeEnable', 0, '0')
      it.faded = false
    end
  end)
  if not ok then
    M.stats.errors = M.stats.errors + 1
    M.lastError = tostring(err)
  end
end

-- ------------------------------------------------------------------ soft bodies
-- vid -> { a }: a vehicle that just took a model car's place fades in (its LOD 0 model fades out at the same rate)
M.vehicles = {}

local function setVehAlpha(vid, a)
  local veh = world.getObj(vid)
  if not veh then return false end
  local ok = pcall(function() veh:setMeshAlpha(a, '', false) end)
  if not ok then M.stats.errors = M.stats.errors + 1 end
  return ok
end

function M.vehicleIn(vid)
  if not vid or not M.on() then return end
  if setVehAlpha(vid, 0) then M.vehicles[vid] = { a = 0 }; M.stats.vehicles = M.stats.vehicles + 1 end
end

-- a vehicle leaving our hands (unbound, parked, deleted) is set back to full alpha
function M.vehicleDone(vid)
  if M.vehicles[vid] then M.vehicles[vid] = nil; setVehAlpha(vid, 1) end
end

function M.update(dt)
  local d = M.duration()
  for vid, f in pairs(M.vehicles) do
    f.a = math.min(1, f.a + (d > 0 and dt / d or 1))
    setVehAlpha(vid, f.a)
    if f.a >= 1 then M.vehicles[vid] = nil end
  end
end

function M.reset()
  for vid in pairs(M.vehicles) do setVehAlpha(vid, 1) end
  M.vehicles = {}
end

return M
