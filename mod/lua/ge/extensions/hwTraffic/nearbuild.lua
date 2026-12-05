-- hwTraffic nearbuild: makes the LOD 0 model file for each simplified traffic config our pool spawned (0.8).
-- For a pool vehicle (simple_traffic + config) it reads the game's own vehicle data (core_vehicle_manager), lists
-- the meshes that config really shows (flexbodies, and the wheels / hubcaps / discs that driving configs carry as
-- props on the axle, placed like the tire of the same corner), finds them in the game's traffic_<body>.dae files and
-- writes one trimmed .dae per config into the player's user folder (daetrim.lua):
--   /settings/hwTraffic/near/<config>_<hash>.dae    hash = the part list, so a game update that changes a config
--                                                   builds a new file; an unchanged one is reused on every start
-- Work runs as a coroutine, one file read per frame, so the pool's spawn hitches are not made longer. A config that
-- cannot be built stays LOD 1 (logged). Engine calls (UNVERIFIED in game, probe P11, all pcall'd):
--   core_vehicle_manager.getVehicleData(vid).vdata (flexbodies, props, nodes)   readFile(path)   writeFile(path, s)
--   FS:fileExists(path)   FS:findFiles(dir, '*.dae', 0, false, false)   FS:directoryCreate(dir, true)
local config = require('hwTraffic/config')
local diag = require('hwTraffic/diag')
local daetrim = require('hwTraffic/daetrim')
local meshlod = require('hwTraffic/meshlod')
local world = require('hwTraffic/world')

local M = {}

M.DIR = '/settings/hwTraffic/near/'
M.done = {}          -- config -> shape path, or false (failed)
M.why = {}           -- config -> reason it failed
M.lamps = {}         -- config -> { brake = { {x, y, z}, ... }, head = { ... } } in the model's frame (lampsOf)
M.stats = { built = 0, cached = 0, failed = 0, ms = 0, files = 0 }
-- LOD 1 (0.9): each LOD 0 file simplified on this PC (meshlod.lua) next to it:
--   /settings/hwTraffic/near/<LOD 0 name>_l1v<meshlod.VERSION>.dae   the model
--   /settings/hwTraffic/lod1/<same>.json                              its outline (box and roof line, for LOD 2); a
--                                                                     folder of its own: no .json next to the models
--                                                                     (the LOD 0 check reads any there as the game's
--                                                                     grey stand-in materials)
M.PROF_DIR = '/settings/hwTraffic/lod1/'
M.lod1 = {}          -- config -> { shape, prof } or false (failed)
M.lod1Why = {}
M.lod1Stats = { built = 0, cached = 0, failed = 0, ms = 0, frames = 0, tris0 = 0, tris1 = 0 }
local job            -- the running coroutine { co, config }
M.boostMs = nil      -- LOD 1 slice per frame while the loading screen is up (main.lua cover), else config.v.lod1BuildMs
local indexCache = {} -- dae path -> daetrim index (kept for the session: the body files are shared by configs)

local function isTire(mesh) return mesh:find('tire', 1, true) ~= nil end
local WHEEL_PROP = { 'wheel', 'hubcap', 'disc', 'caliper', 'rim' }
local function isWheelProp(mesh)
  for _, w in ipairs(WHEEL_PROP) do if mesh:find(w, 1, true) then return true end end
  return false
end

-- node position by cid or name
local function nodePos(nodes, ref)
  if ref == nil or not nodes then return nil end
  local n = nodes[ref] or (type(ref) == 'string' and nil)
  if not n and type(ref) == 'string' then
    for _, x in pairs(nodes) do if type(x) == 'table' and x.name == ref then n = x; break end end
  end
  if type(n) ~= 'table' then return nil end
  local p = n.pos or n
  local x, y, z = daetrim.xyz(p, nil)
  if not x then return nil end
  return x, y, z
end

-- The parts of a configuration from its vehicle data: array of { mesh, matrix }. Pure. Skips damaged-state meshes
-- (_dmg: shown only when broken) and props other than the wheel set (lamp glows, interior).
-- The game loads one mesh once: each further use of it gets a copy named with a 'D' added (traffic_covet_tires_01a,
-- ..._01aD, ..._01aDD, ..._01aDDD for the four corners, probe 2026-12-03). The body files hold only the first name,
-- so the copies were "not found" and LOD 0 cars had one tire and one wheel (owner: "few or no wheels"). A flexbody
-- names its source in originalMesh; a prop does not, so its trailing D's are dropped (the raw name is tried too).
local function sourceMesh(t)
  if type(t.originalMesh) == 'string' and t.originalMesh ~= '' then return t.originalMesh, t.mesh end
  local base = t.mesh:gsub('D+$', '')
  if base ~= t.mesh and base ~= '' then return base, t.mesh end
  return t.mesh, nil
end
M.sourceMesh = sourceMesh

-- A wheel prop's placement (rims facing inward, Aidan 2026-12-04 drive). The game places a prop in its own frame
-- from three nodes (lua/common/jbeam/sections/meshs.lua, 0.40.6): X from idRef to idX (out along the axle), Y from
-- idRef to idY (a hub node, up), Z = Y x X, then baseTranslation along those axes and baseRotation (euler -X -Z +Y,
-- intrinsic). The rim's face is its +X. The rims took the tire's matrix before: identity on the right, z 180 on the
-- left, which a tire (the same both ways) does not mind and a rim does: every rim faced the car. Here: X out, Y up
-- (made square to X), Z = X x Y, a proper rotation (the game's Y x X is a mirror, and a mirrored mesh is drawn inside
-- out: the rim's front and back are alike, so only its face direction matters). Without idX / idY in the vehicle
-- data: X out from the car's centre line on the tire's side, Y up. Pure.
local function norm(x, y, z)
  local l = math.sqrt(x * x + y * y + z * z)
  if l < 1e-9 then return nil end
  return x / l, y / l, z / l
end

local function rot(ax, ay, az, deg)
  -- 3x3 rotation about the unit axis, row-major
  local t = math.rad(deg or 0)
  local c, s = math.cos(t), math.sin(t)
  local k = 1 - c
  return { ax * ax * k + c, ax * ay * k - az * s, ax * az * k + ay * s,
           ay * ax * k + az * s, ay * ay * k + c, ay * az * k - ax * s,
           az * ax * k - ay * s, az * ay * k + ax * s, az * az * k + c }
end

local function mul3(a, b)
  local r = {}
  for i = 0, 2 do
    for j = 1, 3 do r[i * 3 + j] = a[i * 3 + 1] * b[j] + a[i * 3 + 2] * b[3 + j] + a[i * 3 + 3] * b[6 + j] end
  end
  return r
end

M.PROP_MIRROR = false
function M.propMatrix(nodes, p, tire)
  local ox, oy, oz = nodePos(nodes, p.idRef)
  local xx, xy, xz = nodePos(nodes, p.idX)
  local yx, yy, yz = nodePos(nodes, p.idY)
  local X1, X2, X3
  if ox and xx then X1, X2, X3 = norm(xx - ox, xy - oy, xz - oz) end
  if not X1 then X1, X2, X3 = ((ox or tire.x) < 0 and -1 or 1), 0, 0 end
  local Y1, Y2, Y3 = 0, 0, 1
  if ox and yx then Y1, Y2, Y3 = yx - ox, yy - oy, yz - oz end
  local d = Y1 * X1 + Y2 * X2 + Y3 * X3
  Y1, Y2, Y3 = norm(Y1 - d * X1, Y2 - d * X2, Y3 - d * X3)
  if not Y1 then Y1, Y2, Y3 = 0, 0, 1 end
  local Z1, Z2, Z3 = X2 * Y3 - X3 * Y2, X3 * Y1 - X1 * Y3, X1 * Y2 - X2 * Y1
  if M.PROP_MIRROR then Z1, Z2, Z3 = -Z1, -Z2, -Z3 end       -- the game's own Z = Y x X (in-game check pending)
  local F = { X1, Y1, Z1, X2, Y2, Z2, X3, Y3, Z3 }
  local br = p.baseRotation
  local rx, ry, rz = daetrim.xyz(br, 0)
  if rx ~= 0 or ry ~= 0 or rz ~= 0 then
    F = mul3(F, mul3(rot(1, 0, 0, -rx), mul3(rot(0, 0, 1, -rz), rot(0, 1, 0, ry))))
  end
  -- (on the tire's centre unless the prop's own offset is known: idRef alone sits inside the tire, contrarian #1)
  local tx, ty, tz = daetrim.xyz(p.baseTranslation, nil)
  if not (ox and tx) then ox, oy, oz, tx, ty, tz = tire.x, tire.y, tire.z, 0, 0, 0 end
  local px = ox + X1 * tx + Y1 * ty + Z1 * tz
  local py = oy + X2 * tx + Y2 * ty + Z2 * tz
  local pz = oz + X3 * tx + Y3 * ty + Z3 * tz
  return { F[1], F[2], F[3], px, F[4], F[5], F[6], py, F[7], F[8], F[9], pz, 0, 0, 0, 1 }
end

function M.partsOf(vdata)
  local parts, tires = {}, {}
  local seen = {}
  for _, f in pairs(vdata.flexbodies or {}) do
    local mesh = type(f) == 'table' and f.mesh
    if type(mesh) == 'string' and mesh ~= '' and not mesh:find('_dmg', 1, true) then
      local m = daetrim.flexMatrix(f.pos, f.rot, f.scale)
      local alt
      mesh, alt = sourceMesh(f)
      local key = mesh .. table.concat(m, ',')
      if not seen[key] then
        seen[key] = true
        parts[#parts + 1] = { mesh = mesh, alt = alt, matrix = m }
        if isTire(mesh) then
          local x, y, z = daetrim.xyz(f.pos, 0)
          tires[#tires + 1] = { x = x, y = y, z = z, matrix = m }
        end
      end
    end
  end
  -- wheel-set props sit on the axle like the tire of their corner: the tire whose position is nearest the prop's
  -- reference node takes it
  for _, p in pairs(vdata.props or {}) do
    local mesh = type(p) == 'table' and p.mesh
    if type(mesh) == 'string' and mesh ~= '' and not mesh:find('_dmg', 1, true) and isWheelProp(mesh) and #tires > 0 then
      local x, y = nodePos(vdata.nodes, p.idRef)
      local best, bd = nil, math.huge
      if x then
        for _, t in ipairs(tires) do
          local d = (t.x - x) ^ 2 + (t.y - y) ^ 2
          if d < bd then best, bd = t, d end
        end
      end
      if best and bd < 1.0 then
        local alt
        mesh, alt = sourceMesh(p)
        local m = M.propMatrix(vdata.nodes, p, best)
        local key = mesh .. table.concat(m, ',')
        if not seen[key] then seen[key] = true; parts[#parts + 1] = { mesh = mesh, alt = alt, matrix = m, prop = true } end
      end
    end
  end
  return parts
end

-- The model's own lamps, in its frame (the vehicle frame: -Y forward, +X its left, Z up, metres). Pure.
-- Station68 probe 2026-12-05 (Documents/Claude/brakelights-research): simple_traffic has no lamp props of its own;
-- every lamp is a bulb slot of the body holding one prop with mesh "SPOTLIGHT", func = the slot's electric
-- (lowhighBrake(_filament), brakelights, brakelight_signal_L, lowhighBrakeSignal_L_filament on the pickups;
-- lowhighbeam(_filament) for head lamps) and the lamp's position in vehicle space in baseTranslationGlobal
-- (meshs.lua also keeps baseTranslationGlobalWithNodeTransforms, the slot's nodeOffset applied: pickup beds,
-- roamer_ext). E.g. roamer tail bulbs (+-0.875, 2.642, 0.988). Rear lamps are the ones behind the middle; of those the
-- brake lamps are the ones whose func names a brake ("rake": ardente's rear running lamp is a lowhighbeam), all of
-- them if none does. Returns { brake = { {x, y, z}, ... }, head = { ... } } or nil. nearmodels checks them against the
-- measured box and falls back to the box's corners when they do not fit.
local function vecOf(v)
  if v == nil or type(v) == 'number' or type(v) == 'string' or type(v) == 'boolean' then return nil end
  local ok, x, y, z = pcall(daetrim.xyz, v, nil)
  if ok and x and y and z then return x, y, z end
  return nil
end

local function lampPos(nodes, p)
  local x, y, z = vecOf(p.baseTranslationGlobalWithNodeTransforms)
  if x then return x, y, z end
  x, y, z = vecOf(p.baseTranslationGlobal)
  if x then return x, y, z end
  if type(p.mesh) ~= 'string' or p.mesh:upper() ~= 'SPOTLIGHT' then return nil end
  local ox, oy, oz = nodePos(nodes, p.idRef)            -- an old file with no global position: near enough
  return ox, oy, oz
end

local function isLamp(p)
  if type(p) ~= 'table' then return false end
  local mesh = type(p.mesh) == 'string' and p.mesh:upper() or ''
  return mesh == 'SPOTLIGHT' or mesh == 'POINTLIGHT'
end

function M.lampsOf(vdata)
  local pts = {}
  for _, p in pairs(vdata and vdata.props or {}) do
    if isLamp(p) then
      local x, y, z = lampPos(vdata.nodes, p)
      if x then pts[#pts + 1] = { x, y, z, f = type(p.func) == 'string' and p.func:lower() or '' } end
    end
  end
  if #pts < 2 then return nil end
  local ymin, ymax = math.huge, -math.huge
  for _, q in ipairs(pts) do ymin, ymax = math.min(ymin, q[2]), math.max(ymax, q[2]) end
  local mid = (ymin + ymax) / 2
  local rear, braking, head, beams = {}, {}, {}, {}
  for _, q in ipairs(pts) do
    local f = q.f
    if not f:find('reverse', 1, true) then
      local pt = { q[1], q[2], q[3] }
      if q[2] > mid then
        rear[#rear + 1] = pt
        if f:find('rake', 1, true) then braking[#braking + 1] = pt end
      else
        head[#head + 1] = pt
        if f:find('beam', 1, true) or f:find('head', 1, true) then beams[#beams + 1] = pt end
      end
    end
  end
  return { brake = #braking > 0 and braking or rear, head = #beams > 0 and beams or head }
end

-- cache name: the config plus a hash of the parts (names and placements to the mm)
function M.key(cfg, parts)
  local t = {}
  for i, p in ipairs(parts) do
    local m = {}
    for j = 1, 16 do m[j] = string.format('%.3f', p.matrix[j]) end
    t[i] = p.mesh .. ':' .. table.concat(m, ',')
  end
  table.sort(t)
  return (tostring(cfg):gsub('[^%w_%-]', '_')) .. '_' .. daetrim.hash(table.concat(t, ';'))
end

-- Which body file holds a mesh: the traffic_<body>.dae whose name is the longest prefix of the mesh name, else
-- traffic_common.dae, else nil (then every file is searched).
function M.guessFile(mesh, files)
  local best, bl = nil, 0
  for _, f in ipairs(files) do
    local base = f:match('([^/]+)%.dae$')
    if base and mesh:sub(1, #base) == base and #base > bl then best, bl = f, #base end
  end
  return best
end

-- ------------------------------------------------------------------ engine side
local function vehicleData(vid)
  local vm = rawget(_G, 'core_vehicle_manager')
  if not vm or not vm.getVehicleData then return nil, 'core_vehicle_manager.getVehicleData missing' end
  local ok, d = pcall(vm.getVehicleData, vid)
  if not ok then return nil, tostring(d) end
  d = d and (d.vdata or d)
  if type(d) ~= 'table' or not d.flexbodies then return nil, 'no vehicle data (yet)' end
  return d
end

local function exists(path)
  local ok, r = pcall(function() return FS:fileExists(path) end)
  return ok and r
end

local function readIndex(path)
  if indexCache[path] ~= nil then return indexCache[path] end
  local rf = rawget(_G, 'readFile')
  local ok, text = pcall(rf, path)
  local ix = false
  if ok and type(text) == 'string' and #text > 0 then
    local ok2, r = pcall(daetrim.index, text)
    if ok2 then ix = r end
  end
  indexCache[path] = ix
  M.stats.files = M.stats.files + 1
  return ix
end

local function fail(cfg, why)
  M.done[cfg], M.why[cfg] = false, why
  M.stats.failed = M.stats.failed + 1
  diag.log('W', 'near', 'no LOD 0 model for %s: %s (those cars stay %s)', tostring(cfg), why, config.LOD.puppet)
end

local function buildJob(cfg, vid)
  local t0 = hptimer and hptimer()
  local vdata, err = vehicleData(vid)
  if not vdata then
    -- the vehicle may still be loading: try again in a moment, three times
    for _ = 1, 3 do
      local w0 = os.clock()
      while os.clock() - w0 < 0.5 do coroutine.yield() end
      vdata, err = vehicleData(vid)
      if vdata then break end
    end
    if not vdata then return fail(cfg, err) end
  end
  local parts = M.partsOf(vdata)
  M.lamps[cfg] = M.lampsOf(vdata)
  if #parts == 0 then return fail(cfg, 'the vehicle data lists no meshes') end
  local name = M.key(cfg, parts)
  local path = M.DIR .. name .. '.dae'
  if exists(path) then
    M.done[cfg] = path
    M.stats.cached = M.stats.cached + 1
    diag.log('I', 'near', 'LOD 0 model for %s: %s (built earlier)', cfg, path)
    return
  end
  local dir = '/vehicles/' .. config.SIMPLE_MODEL .. '/'
  local files = {}
  pcall(function() files = FS:findFiles(dir, '*.dae', 0, false, false) or {} end)
  if #files == 0 then return fail(cfg, 'no .dae files in ' .. dir) end
  -- each part's file: the guess first; the rest searched file by file (one read per frame)
  local need = {}
  for _, p in ipairs(parts) do
    local f = M.guessFile(p.mesh, files)
    if f then
      local ix = readIndex(f)
      coroutine.yield()
      if ix and ix.nodes[p.mesh] then p.ix = ix
      elseif ix and p.alt and ix.nodes[p.alt] then p.ix, p.mesh = ix, p.alt end
    end
    if not p.ix then need[#need + 1] = p end
  end
  if #need > 0 then
    for _, f in ipairs(files) do
      local ix = readIndex(f)
      coroutine.yield()
      if ix then
        for _, p in ipairs(need) do
          if not p.ix and ix.nodes[p.mesh] then p.ix = ix
          elseif not p.ix and p.alt and ix.nodes[p.alt] then p.ix, p.mesh = ix, p.alt end
        end
      end
    end
  end
  local found = {}
  local lost = {}
  for _, p in ipairs(parts) do
    if p.ix then found[#found + 1] = p else lost[#lost + 1] = p.mesh end
  end
  if #found == 0 then return fail(cfg, 'none of its meshes is in ' .. dir) end
  local text, st = daetrim.build(found)
  pcall(function() FS:directoryCreate(M.DIR, true) end)
  local wf = rawget(_G, 'writeFile')
  local ok, werr = pcall(wf, path, text)
  if not ok or werr == false then return fail(cfg, 'cannot write ' .. path .. ': ' .. tostring(werr)) end
  M.done[cfg] = path
  M.stats.built = M.stats.built + 1
  if t0 then M.stats.ms = M.stats.ms + t0:stop() end
  diag.log('I', 'near', 'LOD 0 model for %s: %d meshes -> %s (%d KB)%s', cfg, st.meshes, path, math.floor(#text / 1024),
    #lost > 0 and (', not found: ' .. table.concat(lost, ', ')) or '')
end

-- ------------------------------------------------------------------ LOD 1
function M.lod1Path(lod0Path)
  return (lod0Path:gsub('%.dae$', '')) .. '_l1v' .. meshlod.VERSION .. '.dae'
end

local function lod1Fail(cfg, why)
  M.lod1[cfg], M.lod1Why[cfg] = false, why
  M.lod1Stats.failed = M.lod1Stats.failed + 1
  diag.log('W', 'near', 'no LOD 1 model for %s: %s (those cars keep the lookalike)', tostring(cfg), why)
end

-- Simplifies config cfg's LOD 0 file (or finds it done on an earlier start). Runs in a coroutine: yields whenever its
-- slice of the frame (config.v.lod1BuildMs) is used up.
local function lod1Job(cfg, lod0)
  local path = M.lod1Path(lod0)
  local jpath = M.PROF_DIR .. path:match('([^/]+)%.dae$') .. '.json'
  if exists(path) and exists(jpath) then
    local prof = world.readJson(jpath)
    if type(prof) == 'table' and prof.len then
      M.lod1[cfg] = { shape = path, prof = prof }
      M.lod1Stats.cached = M.lod1Stats.cached + 1
      return
    end
  end
  local rf = rawget(_G, 'readFile')
  local ok, text = pcall(rf, lod0)
  if not ok or type(text) ~= 'string' or #text == 0 then return lod1Fail(cfg, 'cannot read ' .. lod0) end
  coroutine.yield()
  local t0 = os.clock()
  local sliceStart = t0
  -- the slice is read each time: behind the pool's loading screen (main.lua) it is M.boostMs
  local function tick()
    if os.clock() - sliceStart > (M.boostMs or config.v.lod1BuildMs or 3) / 1000 then
      M.lod1Stats.frames = M.lod1Stats.frames + 1
      coroutine.yield()
      sliceStart = os.clock()
    end
  end
  local ok2, out, prof, st = pcall(meshlod.build, text, config.v.lod1Tris, tick)
  if not ok2 then return lod1Fail(cfg, 'simplifying failed: ' .. tostring(out)) end
  if not st or (st.tris1 or 0) < 50 then return lod1Fail(cfg, 'nothing left after simplifying') end
  local wf = rawget(_G, 'writeFile')
  local okW, werr = pcall(wf, path, out)
  if not okW or werr == false then return lod1Fail(cfg, 'cannot write ' .. path .. ': ' .. tostring(werr)) end
  prof.tris0, prof.tris1 = st.tris0, st.tris1
  pcall(function() FS:directoryCreate(M.PROF_DIR, true) end)
  world.writeJson(jpath, prof)
  M.lod1[cfg] = { shape = path, prof = prof }
  local ls = M.lod1Stats
  ls.built, ls.tris0, ls.tris1 = ls.built + 1, ls.tris0 + st.tris0, ls.tris1 + st.tris1
  ls.ms = ls.ms + (os.clock() - t0) * 1000
  diag.log('I', 'near', 'LOD 1 model for %s: %d -> %d triangles -> %s (%d KB)', cfg, st.tris0, st.tris1, path,
    math.floor(#out / 1024))
end

-- Every frame: start a build for the first pool config of the simplified model that has none yet, and step the
-- running one. Sets e.nearShape on the pool entries whose config is done.
function M.update(pool)
  if job then
    -- the Collada index / assembly inside the job yields once this slice is spent (daetrim.tick)
    daetrim.sliceCo, daetrim.sliceMs = job.co, M.boostMs or config.v.lod1BuildMs or 3
    daetrim.sliceStart()
    local ok, err = coroutine.resume(job.co)
    daetrim.sliceCo = nil
    if not ok then
      if job.lod1 then lod1Fail(job.cfg, 'error: ' .. tostring(err)) else fail(job.cfg, 'error: ' .. tostring(err)) end
      job = nil
    elseif coroutine.status(job.co) == 'dead' then
      if job.lod1 then
        if M.lod1[job.cfg] == nil then M.lod1[job.cfg] = false end
      elseif M.done[job.cfg] == nil then M.done[job.cfg] = false end
      job = nil
    end
  end
  for _, e in ipairs(pool or {}) do
    if e.model == config.SIMPLE_MODEL and e.config and e.vid then
      local d = M.done[e.config]
      if d then e.nearShape = d
      elseif d == nil and not job then
        job = { cfg = e.config, co = coroutine.create(function() buildJob(e.config, e.vid) end) }
      end
    end
  end
  -- LOD 1 models after every LOD 0 model is done (LOD 0 first: it is what the swaps need)
  if not job and config.t.lod1FromNear then
    for cfg, d in pairs(M.done) do
      if d and M.lod1[cfg] == nil then
        job = { cfg = cfg, lod1 = true, co = coroutine.create(function() lod1Job(cfg, d) end) }
        break
      end
    end
  end
end

function M.busy() return job ~= nil end

-- Work left for the pool's configs: a LOD 0 model not yet built or found, or (lod1FromNear) a LOD 1 model.
function M.pending(pool)
  if job then return true end
  for _, e in ipairs(pool or {}) do
    if e.model == config.SIMPLE_MODEL and e.config and e.vid and M.done[e.config] == nil then return true end
  end
  if config.t.lod1FromNear then
    for cfg, d in pairs(M.done) do if d and M.lod1[cfg] == nil then return true end end
  end
  return false
end

-- a new level: the files stay (cache), the session state goes
function M.reset()
  job = nil
  M.done, M.why, indexCache = {}, {}, {}
  M.lamps = {}
  M.lod1, M.lod1Why = {}, {}
end

return M
