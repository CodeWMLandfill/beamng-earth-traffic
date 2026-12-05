-- hwTraffic world: every engine call the mod makes that is not tier-specific, in one place, each guarded, so a
-- missing or renamed API shows up in the debug window ("api" list) instead of breaking the frame.
local M = {}

M.api = {}            -- name -> 'ok' | 'missing' | error text (shown in the debug window)
local function mark(name, ok, err) M.api[name] = ok and 'ok' or (err and tostring(err) or 'missing') end

function M.now() return os.clockhp and os.clockhp() or os.clock() end

-- ------------------------------------------------------------------ vehicles
function M.getObj(id)
  if not id then return nil end
  if getObjectByID then return getObjectByID(id) end
  return be:getObjectByID(id)
end

function M.playerVehicle()
  local v = getPlayerVehicle and getPlayerVehicle(0) or (be and be:getPlayerVehicle(0))
  return v
end

-- pose of a vehicle: pos (vec3), vel (vec3), dir (vec3 forward), up
function M.vehPose(veh)
  local p = veh:getPosition()
  local v = veh:getVelocity()
  local d = veh:getDirectionVector()
  local u = veh:getDirectionVectorUp()
  return p, v, d, u
end

-- centre of the vehicle's bounding box when the engine offers it (the ref node is near the front axle)
function M.vehCentre(veh)
  local ok, c = pcall(function()
    local bb = veh:getSpawnWorldOOBB()
    return bb:getCenter()
  end)
  if ok and c then return c end
  return veh:getPosition()
end

-- Height of the vehicle's reference node above the bottom of its bounding box (the tyres), the per-model ride
-- height a teleport needs to put the wheels on the road. nil when the engine does not say.
function M.vehRefClear(veh)
  local ok, c = pcall(function()
    local bb = veh:getSpawnWorldOOBB()
    local cz, hz = bb:getCenter().z, bb:getHalfExtents().z
    return veh:getPosition().z - (cz - hz)
  end)
  if ok and c and c > 0.05 and c < 2.5 then return c end
  return nil
end

-- Where the middle of the vehicle's bounding box sits from its reference node, in the vehicle's own frame
-- (along = forward, side = right), metres. The refnode is not the middle of the car (often near the front axle),
-- so a swap that puts the refnode on the model car's centre moved the body 0.5-2 m (LOD-cycle trace, L0>R).
-- nil when the engine does not say.
function M.vehRefOffset(veh)
  local ok, a, sd = pcall(function()
    local c, p, d = veh:getSpawnWorldOOBB():getCenter(), veh:getPosition(), veh:getDirectionVector()
    local n = math.sqrt(d.x * d.x + d.y * d.y)
    if n < 0.5 then return nil end
    local fx, fy = d.x / n, d.y / n
    local ox, oy = c.x - p.x, c.y - p.y
    return ox * fx + oy * fy, ox * fy - oy * fx
  end)
  if ok and a and math.abs(a) < 4 and math.abs(sd) < 1.5 then return a, sd end
  return nil
end

function M.vehLength(veh)
  local ok, l = pcall(function()
    local bb = veh:getSpawnWorldOOBB()
    local h = bb:getHalfExtents()
    return 2 * math.max(h.x, h.y)
  end)
  if ok and l and l > 1 then return l end
  return 4.6
end

function M.vehWidth(veh)
  local ok, w = pcall(function()
    local h = veh:getSpawnWorldOOBB():getHalfExtents()
    return 2 * math.min(h.x, h.y)
  end)
  if ok and w and w > 0.8 and w < 4 then return w end
  return 2.0
end

-- ------------------------------------------------------------------ camera
-- returns {x,y,z,fx,fy,fz,cosHalfFov}
local camT = { x = 0, y = 0, z = 0, fx = 0, fy = 1, fz = 0, cosHalfFov = 0.5 }
function M.camera()
  local ok = pcall(function()
    local p = core_camera.getPosition()
    local f = core_camera.getForward()
    camT.x, camT.y, camT.z = p.x, p.y, p.z
    camT.fx, camT.fy, camT.fz = f.x, f.y, f.z
    local fov = core_camera.getFovDeg and core_camera.getFovDeg() or 60
    -- horizontal half angle at 16:9 is wider than the vertical fov: use the diagonal-ish half angle
    local tanV = math.tan(math.rad(fov) * 0.5)
    local half = math.atan(tanV * 1.9)
    camT.cosHalfFov = math.cos(half)
    camT.fovDeg = fov
  end)
  mark('core_camera', ok)
  return camT
end

-- ------------------------------------------------------------------ ground
function M.groundZ(x, y, z)
  local ok, h = pcall(function() return be:getSurfaceHeightBelow(vec3(x, y, (z or 0) + 4)) end)
  if ok and h and h > -1e5 then return h end
  return nil
end

-- ------------------------------------------------------------------ BeamNG.Earth
function M.earth()
  local api = rawget(_G, 'beamngEarth_api')
  if not api or type(api.version) ~= 'function' then return nil end
  local ok, major = pcall(api.version)
  if not ok or major ~= 1 then return nil end
  return api
end

function M.earthReady()
  local api = M.earth()
  if not api then return false end
  local ok, r = pcall(api.ready)
  return ok and r and true or false
end

function M.toGame(lat, lon, h)
  local api = M.earth()
  if not api or not api.toGame then return nil end
  local ok, x, y, z = pcall(api.toGame, lat, lon, h or 0)
  if ok and x then
    if type(x) == 'table' or type(x) == 'cdata' then return x.x, x.y, x.z end
    return x, y, z
  end
  return nil
end

-- Where the player (or the free camera) is: { lat, lon, alt, heading (degrees from north, nil without a car), ... }
function M.pose()
  local api = M.earth()
  if not api or not api.pose then return nil end
  local ok, p = pcall(api.pose)
  if ok and type(p) == 'table' and p.lat and p.lon then return p end
  return nil
end

function M.rebasing()
  local api = M.earth()
  if not api or not api.rebasing then return false end
  local ok, r = pcall(api.rebasing)
  return ok and r
end

-- ------------------------------------------------------------------ time of day -> model hour, night
-- BeamNG time of day: 0 = noon, 0.5 = midnight.
function M.todHour()
  local ok, h = pcall(function()
    local t = core_environment.getTimeOfDay()
    return ((t.time or 0) * 24 + 12) % 24
  end)
  mark('core_environment', ok)
  if ok and h then return h end
  local d = os.date('*t')
  return d.hour + d.min / 60
end

function M.isNight(hour)
  hour = hour or M.todHour()
  return hour < 6.3 or hour > 19.7
end

function M.dayType()
  local corridor = require('hwTraffic/corridor')
  return corridor.dayType(os.date('*t').wday, false)
end

-- ------------------------------------------------------------------ files
function M.userPath(rel) return '/settings/hwTraffic/' .. rel end

function M.readJson(path)
  if not jsonReadFile then return nil, 'jsonReadFile missing' end
  local ok, t = pcall(jsonReadFile, path)
  if ok and t then return t end
  return nil, ok and 'empty or missing' or tostring(t)
end

function M.writeJson(path, t)
  if not jsonWriteFile then return false end
  return pcall(jsonWriteFile, path, t, true)
end

function M.findFiles(dir, pattern)
  local ok, list = pcall(function() return FS:findFiles(dir, pattern, 0, false, false) end)
  if ok and list then return list end
  return {}
end

-- line-appending file writer for the logs (kept open, flushed every second by main)
local files = {}
function M.appendLine(stream, line)
  local f = files[stream]
  if f == nil then
    local path = M.userPath('logs/' .. stream .. '.jsonl')
    if FS and FS.directoryCreate then pcall(FS.directoryCreate, FS, M.userPath('logs'), true) end
    -- The game's Lua sandbox refuses io.open on a real path (C:\...: the logs were never written, found by the test
    -- harness on 2026-12-02) but opens the virtual path, which maps to the user folder. The real path stays as a
    -- fallback for tools that run the mod outside the game.
    f = io.open(path, 'a')
    if not f and FS and FS.getUserPath then
      local ok, up = pcall(function() return FS:getUserPath() end)
      if ok and up then f = io.open(up .. path:sub(2), 'a') end
    end
    f = f or false
    mark('logFile.' .. stream, f and true or false, 'cannot open ' .. path)
    files[stream] = f
  end
  if f then f:write(line, '\n') end
end
function M.flush() for _, f in pairs(files) do if f then f:flush() end end end
function M.closeFiles() for k, f in pairs(files) do if f then f:close() end; files[k] = nil end end

-- ------------------------------------------------------------------ debug drawing
local dd
local function drawer()
  dd = dd or rawget(_G, 'debugDrawer')
  return dd
end

-- Scratch engine values reused by every draw call: the debug drawer copies them when queued, and the impostors make
-- thousands of draw calls a second (perf-probe 2026-12-02: impostors allocated 5 MB/s of GE Lua garbage, mostly a
-- vec3 / Point2F / ColorF per box). Built lazily (the engine types do not exist offline).
-- If a type's fields cannot be written (checked once), that type falls back to a new value per call.
local sA, sB, sP, sC
local okV, okP, okC
local function scratch()
  if sA ~= nil then return end
  okV = pcall(function() sA, sB = vec3(0, 0, 0), vec3(0, 0, 0); sA.x, sA.y, sA.z = 1, 2, 3; assert(sA.z == 3) end)
  okP = pcall(function() sP = Point2F(0, 0); sP.x, sP.y = 1, 2; assert(sP.y == 2) end)
  okC = pcall(function() sC = ColorF(0, 0, 0, 1); sC.r, sC.g, sC.b, sC.a = 0.5, 0.5, 0.5, 1; assert(math.abs(sC.g - 0.5) < 1e-6) end)
  sA = sA or false
end
local function setV(v, x, y, z)
  scratch()
  if not okV then return vec3(x, y, z) end
  v = v or sA
  v.x, v.y, v.z = x, y, z
  return v
end
local function setC(c)
  scratch()
  if not okC then return ColorF(c[1], c[2], c[3], c[4] or 1) end
  sC.r, sC.g, sC.b, sC.a = c[1], c[2], c[3], c[4] or 1
  return sC
end
local function setP(x, y)
  scratch()
  if not okP then return Point2F(x, y) end
  sP.x, sP.y = x, y
  return sP
end
local function colF(c) return ColorF(c[1], c[2], c[3], c[4] or 1) end
local function colI(c) return ColorI(math.floor(c[1] * 255), math.floor(c[2] * 255), math.floor(c[3] * 255), math.floor((c[4] or 1) * 255)) end

function M.drawLine(x1, y1, z1, x2, y2, z2, c)
  local d = drawer(); if not d then return end
  d:drawLine(vec3(x1, y1, z1), vec3(x2, y2, z2), colF(c))
end
function M.drawSphere(x, y, z, r, c)
  local d = drawer(); if not d then return end
  local col = setC(c)
  d:drawSphere(setV(nil, x, y, z), r, col)
end
function M.drawText(x, y, z, txt, c, bg)
  local d = drawer(); if not d then return end
  d:drawTextAdvanced(vec3(x, y, z), String(txt), colF(c), true, false, colI(bg or { 0, 0, 0, 0.6 }))
end
-- a box from a (x,y,z) base centre, direction (dx,dy), length, width, height
function M.drawBox(x, y, z, dx, dy, len, width, h, c)
  local d = drawer(); if not d then return end
  local hx, hy = dx * len / 2, dy * len / 2
  local col = setC(c)
  local p = setP(h, width)
  local a = setV(nil, x - hx, y - hy, z + h / 2)
  local b = setV(okV and sB or nil, x + hx, y + hy, z + h / 2)
  d:drawSquarePrism(a, b, p, p, col)
end
function M.drawDot(x, y, z, size, c)
  local d = drawer(); if not d then return end
  local col = setC(c)
  if d.drawDot then d:drawDot(setV(nil, x, y, z), size, col) else d:drawSphere(setV(nil, x, y, z), size * 0.05, col) end
end

return M
