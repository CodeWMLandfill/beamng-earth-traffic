-- A fake BeamNG engine, just enough to run hwTraffic_main frame by frame offline: vectors, quaternions, vehicles
-- with trivial physics (position += velocity * dt), the scene tree, TSStatic objects, the debug drawer, a road
-- graph (a divided highway with ramps), gameplay_traffic and an ImGui stand-in that enters every tab and table.
-- It checks that the engine-side code runs without Lua errors; it says nothing about how the real engine behaves.
local E = { frame = 0, calls = {}, vehicles = {}, objects = {}, nextId = 1000, dt = 1 / 60 }
_G.__E = E

-- ------------------------------------------------------------------ vec3 / quat
local V = {}
V.__index = V
function vec3(x, y, z)
  if type(x) == 'table' then return setmetatable({ x = x.x, y = x.y, z = x.z }, V) end
  return setmetatable({ x = x or 0, y = y or 0, z = z or 0 }, V)
end
V.__add = function(a, b) return vec3(a.x + b.x, a.y + b.y, a.z + b.z) end
V.__sub = function(a, b) return vec3(a.x - b.x, a.y - b.y, a.z - b.z) end
V.__mul = function(a, b)
  if type(a) == 'number' then return vec3(b.x * a, b.y * a, b.z * a) end
  return vec3(a.x * b, a.y * b, a.z * b)
end
V.__div = function(a, b) return vec3(a.x / b, a.y / b, a.z / b) end
V.__unm = function(a) return vec3(-a.x, -a.y, -a.z) end
function V:length() return math.sqrt(self.x ^ 2 + self.y ^ 2 + self.z ^ 2) end
function V:normalized() local l = self:length(); if l < 1e-9 then return vec3(0, 0, 0) end; return self / l end
function V:dot(b) return self.x * b.x + self.y * b.y + self.z * b.z end
function V:cross(b) return vec3(self.y * b.z - self.z * b.y, self.z * b.x - self.x * b.z, self.x * b.y - self.y * b.x) end
function V:lengthGuarded() return math.max(self:length(), 1e-9) end
float3 = vec3

local Q = {}
Q.__index = Q
function quat(x, y, z, w) return setmetatable({ x = x or 0, y = y or 0, z = z or 0, w = w or 1 }, Q) end
Q.__mul = function(a, b)
  return quat(a.w * b.x + a.x * b.w + a.y * b.z - a.z * b.y, a.w * b.y - a.x * b.z + a.y * b.w + a.z * b.x,
    a.w * b.z + a.x * b.y - a.y * b.x + a.z * b.w, a.w * b.w - a.x * b.x - a.y * b.y - a.z * b.z)
end
function Q:inversed() return quat(-self.x, -self.y, -self.z, self.w) end
-- yaw-only quaternion: +Y forward maps to dir
function quatFromDir(dir, up)
  local yaw = math.atan2(-dir.x, dir.y)
  return quat(0, 0, math.sin(yaw / 2), math.cos(yaw / 2))
end
local function yawOf(q) return 2 * math.atan2(q.z, q.w) end

function ColorF(r, g, b, a) return { r, g, b, a } end
function ColorI(r, g, b, a) return { r, g, b, a } end
function String(s) return s end
function Point2F(x, y) return { x = x, y = y } end
function hptimer() local t0 = os.clock(); return { stop = function() return (os.clock() - t0) * 1000 end } end
os.clockhp = function() return E.frame * E.dt end
RESET_PHYSICS = 1

log = function(lvl, tag, msg) if lvl == 'E' then print('LOG E', tag, msg) end end
jsonWriteFile = function(path, t) E.calls.jsonWrite = (E.calls.jsonWrite or 0) + 1; return true end
-- a virtual file system for the game's files the mod reads (E.files: path -> string, or table for json / .pc) and
-- what it writes (writeFile)
E.files = {}
jsonReadFile = function(path) local f = E.files[path]; return type(f) == 'table' and f or nil end
readFile = function(path) local f = E.files[path]; return type(f) == 'string' and f or nil end
writeFile = function(path, data) E.files[path] = data; E.calls.writeFile = (E.calls.writeFile or 0) + 1; return true end
FS = {
  fileExists = function(_, p)
    if E.files[p] ~= nil then return true end
    for _, x in ipairs(E.shots or {}) do if x == p then return true end end
    return false
  end,
  findFiles = function(_, dir, pattern)
    local ext = pattern:match('%*(%..+)$') or ''
    local out = {}
    for path in pairs(E.files) do
      if path:sub(1, #dir) == dir and not path:sub(#dir + 1):find('/') and path:sub(-#ext) == ext then out[#out + 1] = path end
    end
    table.sort(out)
    return out
  end,
  directoryCreate = function() end,
  getUserPath = function() return '/tmp/hwtraffic_test_user/' end,
}
loadJsonMaterialsFile = function() end

-- ------------------------------------------------------------------ vehicles
local Veh = {}
Veh.__index = Veh
function E.newVehicle(pos, dir, speed)
  E.nextId = E.nextId + 1
  local v = setmetatable({ id = E.nextId, pos = vec3(pos), dir = vec3(dir):normalized(), vel = vec3(dir):normalized() * (speed or 0),
    active = true, cmds = {} }, Veh)
  E.vehicles[v.id] = v
  return v
end
function Veh:getId() return self.id end
function Veh:setMeshAlpha(a) self.alpha = a end
function Veh:getID() return self.id end
function Veh:getPosition() return vec3(self.pos) end
function Veh:getVelocity() return vec3(self.vel) end
function Veh:getDirectionVector() return vec3(self.dir) end
function Veh:getDirectionVectorUp() return vec3(0, 0, 1) end
function Veh:getSpawnWorldOOBB()
  local c, h = self.pos, self.half or { 0.95, 2.3, 0.75 }
  return { getCenter = function() return vec3(c) end, getHalfExtents = function() return vec3(h[1], h[2], h[3]) end }
end
function Veh:getJBeamFilename() return self.model or 'fake' end
function Veh:getField(k) if k == 'color' then return self.color or '0.5 0.5 0.5 1' end end
function Veh:setHidden(h) self.hidden = h end
function Veh:setPositionRotation(x, y, z) self.pos = vec3(x, y, z); self.vel = vec3(0, 0, 0) end
function Veh:setActive(a) self.active = (a == 1 or a == true) end
function Veh:getActive() return self.active end
function Veh:queueLuaCommand(s)
  self.cmds[#self.cmds + 1] = s
  E.calls.vlua = (E.calls.vlua or 0) + 1
  if s:find('requestReset') then self.resetAt = E.frame + 2 end
  local sp = s:match('ai%.setSpeed%(([%d%.]+)%)')
  if sp then self.aiSpeed = tonumber(sp) end
  if s:find('driveUsingPath') then self.ai = 'path'; E.calls.route = (E.calls.route or 0) + 1 end
  if s:find('ai.setMode%("stop"%)') then self.ai = nil end
end
function Veh:setClusterPosRelRot(node, x, y, z, qx, qy, qz, qw)
  self.pos = vec3(x, y, z)
  local cur = quatFromDir(self.dir)
  local q = cur * quat(qx, qy, qz, qw)
  local yaw = yawOf(q)
  self.dir = vec3(-math.sin(yaw), math.cos(yaw), 0)
  E.calls.teleport = (E.calls.teleport or 0) + 1
end
function Veh:applyClusterVelocityScaleAdd(node, scale, vx, vy, vz) self.vel = self.vel * scale + vec3(vx, vy, vz) end
function Veh:delete() E.vehicles[self.id] = nil end

function getObjectByID(id) return E.vehicles[id] or E.objects[id] end
function getPlayerVehicle() return E.player end

be = {
  getPlayerVehicle = function(_, i) return E.player end,
  getPlayerVehicleID = function() return E.player and E.player.id or -1 end,
  getObjectByID = function(_, id) return E.vehicles[id] end,
  getSurfaceHeightBelow = function(_, p) return 0 end,
  getObjectActive = function(_, id) return E.vehicles[id] and E.vehicles[id].active end,
}

-- ------------------------------------------------------------------ scene objects
local Obj = {}
Obj.__index = Obj
function createObject(cls)
  E.nextId = E.nextId + 1
  local o = setmetatable({ id = E.nextId, cls = cls, fields = {}, hidden = false }, Obj)
  E.objects[o.id] = o
  E.calls.createObject = (E.calls.createObject or 0) + 1
  return o
end
function Obj:setField(k, i, v) self.fields[k] = v end
function Obj:registerObject(name) if name and name ~= '' then E.named = E.named or {}; E.named[name] = self end end
function Obj:setHidden(h) self.hidden = h end
function Obj:setPosRot(x, y, z, qx, qy, qz, qw) self.pos = vec3(x, y, z); E.calls.setPosRot = (E.calls.setPosRot or 0) + 1 end
function Obj:updateInstanceRenderData() end
function Obj:addObject(o) end
function Obj:delete() E.objects[self.id] = nil end
function Obj:getID() return self.id end
function Obj:getPosition() return self.pos and vec3(self.pos) or vec3(0, 0, 0) end
function Obj:getCount() local n = 0; for _ in pairs(E.objects) do n = n + 1 end; return n end
function Obj:getWorldBox() return { getExtents = function() return vec3(4, 2, 1.5) end } end
-- a LOD 0 model built by nearbuild: a 4.6 x 1.9 x 1.4 m car facing -Y, its box centre 0.1 m behind the origin
function Obj:getObjBox()
  local sh = self.fields.shapeName or ''
  if E.badShapes and E.badShapes[sh] then return { minExtents = vec3(0, 0, 0), maxExtents = vec3(0, 0, 0) } end
  return { minExtents = vec3(-0.95, -2.2, 0), maxExtents = vec3(0.95, 2.4, 1.4) }
end
function Obj:setScale(s) self.scale = s end
scenetree = {
  findObject = function(name) return E.named and E.named[name] end,
  findObjectById = function(id) return E.objects[id] end,
  MissionGroup = setmetatable({}, Obj),
}

debugDrawer = setmetatable({}, { __index = function() return function() E.calls.draw = (E.calls.draw or 0) + 1 end end })

core_camera = {
  getPosition = function() local p = E.player.pos; return vec3(p.x - E.player.dir.x * 6, p.y - E.player.dir.y * 6, p.z + 2) end,
  getForward = function() return vec3(E.player.dir) end,
  getFovDeg = function() return 65 end,
}
core_environment = { getTimeOfDay = function() return { time = E.tod or 0.85 } end, setTimeOfDay = function(t) E.tod = t.time end }
-- top-down capture: camera pose, screenshots, hiding the player car
E.shots = {}
core_camera.setPosRot = function(_, x, y, z) E.camPos = { x = x, y = y, z = z }; E.calls.camPosRot = (E.calls.camPosRot or 0) + 1 end
core_camera.setFOV = function() end
core_camera.setByName = function() end
commands = { setFreeCamera = function() E.freeCam = true end, setGameCamera = function() E.freeCam = false end }
createScreenshot = function(path, fmt) E.legacyShots = (E.legacyShots or 0) + 1 end   -- 08:24
-- BeamNG 0.40 screenshot module: user-folder-relative filename without extension, returns a job id
package.loaded.screenshot = { createScreenshotTracked = function(p)
  E.shots[#E.shots + 1] = '/' .. p.filename .. (p.writeJPG and '.jpg' or '.png'); return #E.shots end }

-- ------------------------------------------------------------------ road graph: divided highway along +y
-- northbound one-way at x = 0, southbound one-way at x = -25; nodes every 100 m from y = -5000 to 15000;
-- an on-ramp joining NB at y = 2000 and an off-ramp leaving NB at y = 4000.
local nodes = {}
local function addNode(name, x, y, r) nodes[name] = { pos = vec3(x, y, 0), radius = r or 5.5, links = {} } end
local function link(a, b, oneWay)
  local l = { drivability = 1, oneWay = oneWay, inNode = a, speedLimit = 29 }
  nodes[a].links[b] = l; nodes[b].links[a] = l
end
for i = -50, 150 do addNode('nb' .. i, 0, i * 100); addNode('sb' .. i, -25, i * 100) end
for i = -50, 149 do link('nb' .. i, 'nb' .. (i + 1), true); link('sb' .. (i + 1), 'sb' .. i, true) end
addNode('onr1', 30, 1700, 3); addNode('onr2', 12, 1850, 3); link('onr1', 'onr2', true); link('onr2', 'nb20', true)
addNode('offr1', 12, 4150, 3); addNode('offr2', 30, 4300, 3); link('nb40', 'offr1', true); link('offr1', 'offr2', true)
-- a street crossing over the highway on a bridge at y = 5050, 8 m up: in plan view its middle node lies right on the
-- northbound line, the trap that made real cars turn 90 degrees (0.4)
addNode('xo1', -150, 5050); addNode('xo2', 0, 5050); addNode('xo3', 150, 5050)
for _, n in ipairs({ 'xo1', 'xo2', 'xo3' }) do nodes[n].pos = vec3(nodes[n].pos.x, nodes[n].pos.y, 8) end
link('xo1', 'xo2', false); link('xo2', 'xo3', false)
local mapData = { nodes = nodes }
map = {
  getMap = function() return mapData end,
  -- the nearest road segment (as the game's: the two nodes of the nearest edge and the distance to it)
  findClosestRoad = function(p)
    local bestA, bestB, bd
    for na, a in pairs(nodes) do
      for nb in pairs(a.links) do
        local b = nodes[nb].pos
        -- in 3D like the game's: an overpass crossing right above the road is not the nearest road (in plan view the
        -- two tie, and pairs() order picked either: test_route_impostors failed half the time)
        local ex, ey, ez = b.x - a.pos.x, b.y - a.pos.y, (b.z or 0) - (a.pos.z or 0)
        local l2 = ex * ex + ey * ey + ez * ez
        local pz, az = p.z or 0, a.pos.z or 0
        local u = l2 > 0 and math.max(0, math.min(1, ((p.x - a.pos.x) * ex + (p.y - a.pos.y) * ey + (pz - az) * ez) / l2)) or 0
        local d = (a.pos.x + u * ex - p.x) ^ 2 + (a.pos.y + u * ey - p.y) ^ 2 + (az + u * ez - pz) ^ 2
        if not bd or d < bd then
          bd = d
          if u < 0.5 then bestA, bestB = na, nb else bestA, bestB = nb, na end
        end
      end
    end
    return bestA, bestB, math.sqrt(bd)
  end,
}

-- ------------------------------------------------------------------ traffic
local trafficList = {}
gameplay_traffic = {
  getTrafficList = function() return trafficList end,
  getTrafficData = function() local t = {}; for _, id in ipairs(trafficList) do t[id] = { isAi = true } end; return t end,
  removeTraffic = function(id) for i, x in ipairs(trafficList) do if x == id then table.remove(trafficList, i); break end end end,
  insertTraffic = function(id) trafficList[#trafficList + 1] = id end,
  protectNonReservedVehicle = function() end, unprotectNonReservedVehicle = function() end,
  getState = function() return 'on' end,
}
function E.spawnTraffic(n)
  for i = 1, n do
    local v = E.newVehicle(vec3(-25, 3000 + i * 40, 0.5), vec3(0, -1, 0), 25)
    trafficList[#trafficList + 1] = v.id
  end
end

-- ------------------------------------------------------------------ core_vehicles: our own pool (fleet.lua)
-- model name -> info (Body Style as in the game's info files) and box half extents (x width, y length, z height)
E.models = {
  bastion = { style = 'Sedan', half = { 0.92, 2.4, 0.72 } }, fullsize = { style = 'Sedan', half = { 1.0, 2.65, 0.72 } },
  covet = { style = 'Hatchback', half = { 0.84, 2.0, 0.73 } }, etk800 = { style = 'Wagon', half = { 0.91, 2.42, 0.73 } },
  roamer = { style = 'SUV', half = { 0.95, 2.4, 0.92 } }, hopper = { style = 'Crossover', half = { 0.93, 2.3, 0.85 } },
  pickup = { style = 'Pickup', half = { 1.0, 2.8, 0.94 } }, van = { style = 'Van', half = { 1.0, 2.68, 1.04 } },
  lansdale = { style = 'Minivan', half = { 0.96, 2.52, 0.87 } },
  us_semi = { style = 'Semi Truck', type = 'Truck', half = { 1.27, 3.3, 1.9 } },
  dryvan = { style = 'Trailer', type = 'Trailer', half = { 1.3, 7.3, 2.0 } },
}
core_vehicles = {
  getModel = function(name)
    local m = E.models[name]
    if not m then return {} end
    local configs = {}
    for k, c in pairs(m.configs or {}) do configs[k] = { ['Body Style'] = c.style } end
    return { model = { ['Body Style'] = m.style, Type = m.type or 'Car' }, configs = configs }
  end,
  spawnNewVehicle = function(name, opt)
    local m = E.models[name]
    if not m then return nil end
    local v = E.newVehicle(opt.pos or vec3(0, 0, 0), vec3(0, 1, 0), 0)
    v.model, v.half = name, m.half
    if opt.config then
      v.partConfig = opt.config
      local cfg = opt.config:match('([^/]+)%.pc$')
      local c = m.configs and m.configs[cfg]
      if c and c.half then v.half = c.half end
    end
    E.calls.spawn = (E.calls.spawn or 0) + 1
    return v
  end,
}
be.enterVehicle = function(_, _, veh) E.player = veh end
-- the game's vehicle data per spawned vehicle (flexbodies, props, nodes): E.vdataFor(veh) builds it (tests)
core_vehicle_manager = {
  getVehicleData = function(vid)
    local v = E.vehicles[vid]
    if not v or not E.vdataFor then return nil end
    return { vdata = E.vdataFor(v) }
  end,
}

-- the game's pause menu registry (lua/ge/extensions/ui/pause/actions.lua in 0.40.6), shapes as there
E.pauseTabs, E.pauseButtons = {}, {}
ui_pause_actions = {
  registerModTab = function(tab)
    if not tab or not tab.id then return { success = false, reason = 'missing_id' } end
    E.pauseTabs[tab.id] = tab
    return { success = true }
  end,
  registerModButton = function(b)
    if not b or not b.id or not b.tabId then return { success = false, reason = 'missing_id_or_tab' } end
    if not E.pauseTabs[b.tabId] then return { success = false, reason = 'unknown_tab' } end
    E.pauseButtons[b.id] = b
    return { success = true }
  end,
  unregisterModTab = function(id) E.pauseTabs[id] = nil; return { success = true } end,
  getVisibleModTabs = function()
    local out = {}
    for id in pairs(E.pauseTabs) do out[#out + 1] = { tabId = 'mod:' .. id } end
    return out
  end,
}

-- ------------------------------------------------------------------ ImGui stand-in: every Begin* returns true
local imgui = {}
function imgui.BoolPtr(v) return { [0] = v } end
function imgui.FloatPtr(v) return { [0] = v } end
function imgui.IntPtr(v) return { [0] = v } end
function imgui.ImVec2(x, y) return { x = x, y = y } end
function imgui.ImVec4(x, y, z, w) return { x, y, z, w } end
local depth = { win = 0, tab = 0, tabbar = 0, table = 0 }
E.imguiDepth = depth
imgui.Begin = function() depth.win = depth.win + 1; return true end
imgui.End = function() depth.win = depth.win - 1 end
imgui.BeginTabBar = function() depth.tabbar = depth.tabbar + 1; return true end
imgui.EndTabBar = function() depth.tabbar = depth.tabbar - 1 end
imgui.BeginTabItem = function() depth.tab = depth.tab + 1; return true end
imgui.EndTabItem = function() depth.tab = depth.tab - 1 end
imgui.BeginTable = function() depth.table = depth.table + 1; return true end
imgui.EndTable = function() depth.table = depth.table - 1 end
imgui.CollapsingHeader1 = function() return true end
imgui.Button = function() return false end
imgui.Checkbox = function() return false end
imgui.InputFloat = function() return false end
imgui.SliderFloat = function() return false end
imgui.TableFlags_Borders, imgui.TableFlags_RowBg, imgui.TableFlags_SizingFixedFit, imgui.Cond_FirstUseEver = 1, 2, 4, 4
-- draw lists (the traffic map, debugmap.lua): counted, never drawn
E.drawOps = {}
local function op(name) return function() E.drawOps[name] = (E.drawOps[name] or 0) + 1 end end
imgui.GetWindowDrawList = function() return {} end
imgui.GetCursorScreenPos = function() return { x = 10, y = 40 } end
imgui.GetContentRegionAvail = function() return { x = 600, y = 560 } end
imgui.GetMousePos = function() return { x = 310, y = 260 } end
imgui.GetIO = function() return { MouseWheel = 0, MouseDelta = { x = 0, y = 0 } } end
imgui.IsItemHovered = function() return true end
for _, n in ipairs({ 'ImDrawList_AddLine', 'ImDrawList_AddCircle', 'ImDrawList_AddCircleFilled', 'ImDrawList_AddRectFilled',
  'ImDrawList_AddText1', 'ImDrawList_PushClipRect', 'ImDrawList_PopClipRect', 'InvisibleButton', 'Dummy', 'SetTooltip' }) do
  imgui[n] = op(n)
end
ui_imgui = setmetatable(imgui, { __index = function(t, k) return function() return false end end })

return E
