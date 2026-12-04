-- hwTraffic daetrim: builds one car's static model from the game's own Collada files (0.8, LOD 0). Even the game's
-- simplified traffic files (simple_traffic's traffic_<body>.dae) hold every optional part side by side (bumper
-- alternatives, pre-facelift and facelift bodies, sedan and wagon, five wheel designs, damaged glass), so a TSStatic
-- of one draws them all on top of each other. This keeps only the meshes a vehicle's configuration uses (its
-- flexbodies, plus the wheels, hubcaps and brake discs that the driving configs carry as props) and places each with
-- the flexbody's final position / rotation / scale from the game's vehicle data. Pure Lua string work, no engine
-- calls: nearbuild.lua reads the files through the game's file system and writes the result into the player's own
-- user folder. Nothing built here ever ships with the mod.
--
-- Collada pieces used:
--   <asset><unit meter="..."/><up_axis>Z_UP</up_axis>      unit scale per file (Y_UP is rotated to Z_UP)
--   <library_geometries><geometry id=...>...</geometry>    copied verbatim, ids prefixed per file
--   <library_materials>/<library_effects>/<library_images>  copied once per id (names untouched: the game maps
--                                                          materials by name to the vehicle's materials.json)
--   <library_visual_scenes> <node name=...> transforms + <instance_geometry url=...> (nested nodes compose; the
--                                                          simple_traffic files are flat, with 0.01 / 0.001 scales
--                                                          and rotated steer nodes)
local M = {}

local floor, sin, cos, rad = math.floor, math.sin, math.cos, math.rad

-- ------------------------------------------------------------------ 4x4 matrices (row-major, column vectors)
local function ident() return { 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1 } end
M.ident = ident

local function mul(a, b)
  local r = {}
  for i = 0, 3 do
    for j = 1, 4 do
      r[i * 4 + j] = a[i * 4 + 1] * b[j] + a[i * 4 + 2] * b[4 + j] + a[i * 4 + 3] * b[8 + j] + a[i * 4 + 4] * b[12 + j]
    end
  end
  return r
end
M.mul = mul

local function translate(x, y, z) return { 1, 0, 0, x, 0, 1, 0, y, 0, 0, 1, z, 0, 0, 0, 1 } end
local function scale(x, y, z) return { x, 0, 0, 0, 0, y, 0, 0, 0, 0, z, 0, 0, 0, 0, 1 } end
local function rotAxis(ax, ay, az, deg)
  local l = math.sqrt(ax * ax + ay * ay + az * az)
  if l < 1e-12 then return ident() end
  ax, ay, az = ax / l, ay / l, az / l
  local a = rad(deg)
  local c, s = cos(a), sin(a)
  local t = 1 - c
  return {
    t * ax * ax + c, t * ax * ay - s * az, t * ax * az + s * ay, 0,
    t * ax * ay + s * az, t * ay * ay + c, t * ay * az - s * ax, 0,
    t * ax * az - s * ay, t * ay * az + s * ax, t * az * az + c, 0,
    0, 0, 0, 1 }
end
M.translate, M.scale, M.rotAxis = translate, scale, rotAxis

function M.apply(m, x, y, z)
  return m[1] * x + m[2] * y + m[3] * z + m[4], m[5] * x + m[6] * y + m[7] * z + m[8],
    m[9] * x + m[10] * y + m[11] * z + m[12]
end

-- x, y, z of a vec3, a {x=,y=,z=} table or an array; d when missing
local function xyz(t, d)
  if t == nil or type(t) == 'number' or type(t) == 'string' or type(t) == 'boolean' then return d, d, d end
  return tonumber(t.x or t[1]) or d, tonumber(t.y or t[2]) or d, tonumber(t.z or t[3]) or d
end
M.xyz = xyz

-- Flexbody placement from the vehicle data: pos, rot in degrees with the game's euler order "+Z +X +Y intrinsic"
-- (jbeam/sections/meshs.lua), scale per axis. Mesh point p -> pos + Rz Rx Ry (scale * p).
function M.flexMatrix(pos, rot, scl)
  local px, py, pz = xyz(pos, 0)
  local rx, ry, rz = xyz(rot, 0)
  local sx, sy, sz = xyz(scl, 1)
  local r = mul(rotAxis(0, 0, 1, rz), mul(rotAxis(1, 0, 0, rx), rotAxis(0, 1, 0, ry)))
  return mul(translate(px, py, pz), mul(r, scale(sx, sy, sz)))
end

-- ------------------------------------------------------------------ parsing helpers
-- Time slicing (2026-12-03 chaos-i405: game traffic taken over mid-drive needed LOD 0 models of 14-16 MB; each file
-- was indexed or assembled in one go, frames of 100-220 ms for 10 s). Inside the coroutine nearbuild names
-- (M.sliceCo) the long loops yield once M.sliceMs is spent; anywhere else (tests, tools) they run straight through.
M.sliceMs, M.sliceCo = nil, nil
local sliceT0 = os.clock()
function M.sliceStart() sliceT0 = os.clock() end
local function tick()
  if M.sliceMs and M.sliceCo and coroutine.running() == M.sliceCo and os.clock() - sliceT0 > M.sliceMs / 1000 then
    coroutine.yield()
    sliceT0 = os.clock()
  end
end
M.tick = tick

local function attr(tag, name)
  return tag:match('%s' .. name .. '%s*=%s*"([^"]*)"') or tag:match('%s' .. name .. "%s*=%s*'([^']*)'")
end
M.attr = attr

local function numbers(s)
  local t = {}
  for x in s:gmatch('[^%s]+') do t[#t + 1] = tonumber(x) or 0 end
  return t
end

-- start and end of <tag ...> ... </tag> (no nesting of the same tag) from position i
-- 2026-12-03 (profiled on a 31 MB game model): a pattern find for '<tag[%s>/]' took 85 ms over the file; a plain find
-- of '<tag' and a look at the next character takes well under 1 ms
local function block(xml, tag, i)
  local open = '<' .. tag
  local s = i
  while true do
    s = xml:find(open, s, true)
    if not s then return nil end
    local c = xml:sub(s + #open, s + #open)
    if c == '>' or c == '/' or c == ' ' or c == '\t' or c == '\n' or c == '\r' then break end
    s = s + 1
  end
  local e = s + #open
  local close = xml:find('</' .. tag .. '>', e, true)
  if not close then return nil end
  return s, close + #tag + 2
end

local function transformOf(name, text)
  local n = numbers(text)
  if name == 'matrix' and #n >= 16 then return n end
  if name == 'translate' then return translate(n[1] or 0, n[2] or 0, n[3] or 0) end
  if name == 'scale' then return scale(n[1] or 1, n[2] or 1, n[3] or 1) end
  if name == 'rotate' then return rotAxis(n[1] or 0, n[2] or 0, n[3] or 1, n[4] or 0) end
  return nil
end

-- Index of one Collada file: { unit, upY, geometries = { id -> text }, nodes = { name -> node }, nodeList,
-- materials / effects / images = { id -> text } with *List in file order }. node = { name, m (matrix with its
-- parents'), geom = { { url, bind } } }.
function M.index(xml)
  local ix = { geometries = {}, nodes = {}, nodeList = {}, materials = {}, effects = {}, images = {} }
  local asset = xml:match('<asset>(.-)</asset>') or ''
  ix.unit = tonumber(attr(asset:match('<unit[^>]*>') or '', 'meter') or '') or 1
  ix.upY = (asset:match('<up_axis>%s*([%w_]+)%s*</up_axis>') or 'Z_UP') == 'Y_UP'
  local gs, ge = block(xml, 'library_geometries', 1)
  if gs then
    local lib = xml:sub(gs, ge)
    local i = 1
    while true do
      local s, e = block(lib, 'geometry', i)
      if not s then break end
      local text = lib:sub(s, e)
      local id = attr(text:match('<geometry[^>]*>') or '', 'id')
      if id then ix.geometries[id] = text end
      i = e + 1
      tick()
    end
  end
  for _, L in ipairs({ { 'library_materials', 'material', 'materials' }, { 'library_effects', 'effect', 'effects' },
    { 'library_images', 'image', 'images' } }) do
    local lib, tag, out = L[1], L[2], L[3]
    local ls, le = block(xml, lib, 1)
    local list = {}
    ix[out .. 'List'] = list
    if ls then
      local text = xml:sub(ls, le)
      local i = 1
      while true do
        local s, e = block(text, tag, i)
        if not s then break end
        local t = text:sub(s, e)
        local id = attr(t:match('<' .. tag .. '[^>]*>') or '', 'id')
        if id and not ix[out][id] then ix[out][id] = t; list[#list + 1] = id end
        i = e + 1
        tick()
      end
    end
  end
  -- visual scene: a token walk over <node>, </node>, transform elements and <instance_geometry>
  local vs, ve = block(xml, 'library_visual_scenes', 1)
  if vs then
    local text = xml:sub(vs, ve)
    local stack = { { m = ident() } }
    local i = 1
    while true do
      local s, e, slash, tag = text:find('<(/?)([%w_]+)[^>]*>', i)
      if not s then break end
      local top = stack[#stack]
      if tag == 'node' and slash == '' then
        local open = text:sub(s, e)
        if open:sub(-2) ~= '/>' then
          stack[#stack + 1] = { name = attr(open, 'name') or attr(open, 'id'), m = top.m }
        end
      elseif tag == 'node' and slash == '/' then
        if #stack > 1 then stack[#stack] = nil end
      elseif slash == '' and #stack > 1 and (tag == 'matrix' or tag == 'translate' or tag == 'rotate' or tag == 'scale') then
        local close = text:find('</' .. tag .. '>', e, true)
        if close then
          local tm = transformOf(tag, text:sub(e + 1, close - 1))
          if tm then top.m = mul(top.m, tm) end
          e = close + #tag + 2
        end
      elseif tag == 'instance_geometry' and slash == '' and #stack > 1 then
        local open = text:sub(s, e)
        local url = (attr(open, 'url') or ''):gsub('^#', '')
        local bind = ''
        if open:sub(-2) ~= '/>' then
          local close = text:find('</instance_geometry>', e, true)
          if close then bind = text:sub(e + 1, close - 1); e = close + 19 end   -- at the closing ">"
        end
        top.geom = top.geom or {}
        top.geom[#top.geom + 1] = { url = url, bind = bind }
        if top.name and not ix.nodes[top.name] then
          ix.nodes[top.name] = top
          ix.nodeList[#ix.nodeList + 1] = top.name
        end
      end
      i = e + 1
      tick()
    end
  end
  return ix
end

-- ------------------------------------------------------------------ assembling
local function fmt(x)
  if x == floor(x) and math.abs(x) < 1e15 then return string.format('%d', x) end
  return string.format('%.7g', x)
end

local function matrixText(m)
  local t = {}
  for i = 1, 16 do t[i] = fmt(m[i]) end
  return table.concat(t, ' ')
end

-- file-wide placement: unit scale and Y_UP -> Z_UP
local function fileMatrix(ix)
  local m = scale(ix.unit, ix.unit, ix.unit)
  if ix.upY then m = mul(rotAxis(1, 0, 0, 90), m) end
  return m
end

-- Prefix every id and every local reference (#id) inside a copied geometry, so two files' ids cannot clash.
-- 2026-12-03 (profiled): the two gsubs with a pattern led by %s took 650 ms on one 31 MB model (54 ms on its biggest
-- geometry). The game's files write ' id="' and ' source="#' with one space; those are prefixed with plain finds. A
-- geometry spelt any other way (tab, newline, spaces round '=') takes the old patterns.
local function insertAfter(text, needle, add)
  local out, i = {}, 1
  while true do
    local _, e = text:find(needle, i, true)
    if not e then break end
    out[#out + 1] = text:sub(i, e)
    out[#out + 1] = add
    i = e + 1
  end
  if i == 1 then return text end
  out[#out + 1] = text:sub(i)
  return table.concat(out)
end

local ODD = { '\tid', '\nid', '\rid', 'id =', 'id= ', '\tsource', '\nsource', '\rsource', 'source =', 'source= ' }
local function prefixIds(text, p)
  for _, o in ipairs(ODD) do
    if text:find(o, 1, true) then
      text = text:gsub('(%sid%s*=%s*")', '%1' .. p)
      text = text:gsub('(%ssource%s*=%s*"#)', '%1' .. p)
      return text
    end
  end
  return insertAfter(insertAfter(text, ' id="', p), ' source="#', p)
end
M.prefixIds = prefixIds

-- The final matrix of a part: flexbody placement x file units x the node's own transform.
function M.partMatrix(ix, nd, flex)
  local m = mul(fileMatrix(ix), nd.m)
  if flex then m = mul(flex, m) end
  return m
end

-- parts = array of { ix = index, mesh = node name, matrix = flexbody matrix or nil }
-- Returns the Collada text and { meshes = n, missing = { names } }.
function M.build(parts)
  local geoms, nodes, used = {}, {}, {}
  local mats, matList, effs, effList, imgs, imgList = {}, {}, {}, {}, {}, {}
  local missing = {}
  local fileTag, nFiles = {}, 0
  local n = 0
  for _, p in ipairs(parts) do
    local ix = p.ix
    local nd = ix and ix.nodes[p.mesh]
    if not nd then
      missing[#missing + 1] = p.mesh
    else
      if not fileTag[ix] then
        nFiles = nFiles + 1
        fileTag[ix] = 'f' .. nFiles .. '_'
        for _, id in ipairs(ix.materialsList or {}) do if not mats[id] then mats[id] = true; matList[#matList + 1] = ix.materials[id] end end
        for _, id in ipairs(ix.effectsList or {}) do if not effs[id] then effs[id] = true; effList[#effList + 1] = ix.effects[id] end end
        for _, id in ipairs(ix.imagesList or {}) do if not imgs[id] then imgs[id] = true; imgList[#imgList + 1] = ix.images[id] end end
      end
      local pre = fileTag[ix]
      local m = M.partMatrix(ix, nd, p.matrix)
      for _, g in ipairs(nd.geom or {}) do
        local src = ix.geometries[g.url]
        if src then
          local gid = pre .. g.url
          if not used[gid] then used[gid] = true; geoms[#geoms + 1] = prefixIds(src, pre); tick() end
          n = n + 1
          nodes[#nodes + 1] = string.format(
            '<node id="n%d" name="%s_%d"><matrix sid="transform">%s</matrix><instance_geometry url="#%s">%s</instance_geometry></node>',
            n, (p.mesh:gsub('[<>&"]', '_')), n, matrixText(m), gid, g.bind)
        else
          missing[#missing + 1] = p.mesh .. ' (geometry ' .. g.url .. ')'
        end
      end
    end
  end
  local out = {
    '<?xml version="1.0" encoding="utf-8"?>',
    '<COLLADA xmlns="http://www.collada.org/2005/11/COLLADASchema" version="1.4.1">',
    '<asset><contributor><authoring_tool>hwTraffic LOD 0: built on this PC from the installed game files, '
      .. 'not for redistribution</authoring_tool></contributor>',
    '<unit name="meter" meter="1"/><up_axis>Z_UP</up_axis></asset>',
    '<library_images>', table.concat(imgList, '\n'), '</library_images>',
    '<library_effects>', table.concat(effList, '\n'), '</library_effects>',
    '<library_materials>', table.concat(matList, '\n'), '</library_materials>',
    '<library_geometries>', table.concat(geoms, '\n'), '</library_geometries>',
    '<library_visual_scenes><visual_scene id="Scene" name="Scene">',
    table.concat(nodes, '\n'),
    '</visual_scene></library_visual_scenes>',
    '<scene><instance_visual_scene url="#Scene"/></scene>',
    '</COLLADA>',
  }
  return table.concat(out, '\n'), { meshes = n, missing = missing }
end

-- A short stable hash (djb2, 32 bit) for cache names.
function M.hash(s)
  local h = 5381
  for i = 1, #s do h = (h * 33 + s:byte(i)) % 4294967296 end
  return string.format('%08x', h)
end

return M
