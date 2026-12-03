-- hwTraffic meshlod: LOD 1 models made from the LOD 0 models (0.9). Aidan, 2026-12-03: "model a new suite of LOD 1+
-- cars based on the LOD 0 models. The overall shape is most important, so they can seamlessly change." So LOD 1 is
-- no longer a hand-built lookalike for the cars LOD 0 can draw: it is the very LOD 0 model of the car's config
-- (nearbuild.lua: the game's simplified traffic model, trimmed to the config's parts, in the player's user folder),
-- simplified here to a small fraction of its triangles. Same frame, same origin, same materials, same paint: the
-- outline, the proportions and the colours stay; only small detail goes.
--
-- Method (pessima, 2026-12-03: 45 k -> 2.5 k triangles, about 4 s of LuaJIT, once per config, cached on disk):
--   1 load      the LOD 0 file's meshes into flat arrays in the car's frame (no game engine calls)
--   2 shell     the car shrink-wrapped: a closed outer skin on the real paint (M.shell; simplifying the model as it is
--               tears it apart: it is dozens of separate panels and an engine bay)
--   3 simplify  edge collapse (Garland-Heckbert quadrics) down to TARGET_TRIS, keeping material borders
--   4 write     a Collada file with the game's own materials (by name, as LOD 0), so the paint is the same instance
--               colour as LOD 0 and the soft body
-- Also measures the car's side profile (roof height along its length) for LOD 2's day boxes (impostors.lua): the
-- bonnet height, the cabin's length and where it sits, so the far boxes have the outline of the same car.
--
-- Pure Lua string and number work (no engine calls), resumable: `tick` is called every few thousand corners so the
-- caller (nearbuild.lua, in a coroutine) can spread the work over frames. Nothing made here ever ships with the mod.
local daetrim = require('hwTraffic/daetrim')

local M = {}

M.VERSION = 2                 -- part of the cache file name: a change to the method builds new files
M.TARGET_TRIS = 2500          -- per car (LOD 0 models run 30-60 k); config.v.lod1Tris overrides
M.stats = { refused = 0 }

local floor, sqrt, abs, max, min = math.floor, math.sqrt, math.abs, math.max, math.min

-- Parts nobody sees from 50 m: the people inside, suspension, hubs, brakes. Left out before simplifying, so the
-- triangle budget goes to the outline.
M.HIDDEN = { 'passenger', 'driver', '_susp_', '_hub_', 'caliper', '_disc', 'interior', 'seat', 'steer', 'engine' }
function M.hidden(name)
  name = name:lower()
  for _, p in ipairs(M.HIDDEN) do if name:find(p, 1, true) then return true end end
  return false
end

-- ------------------------------------------------------------------ Collada geometry
local function numbers(s, out)
  out = out or {}
  local n = #out
  for x in s:gmatch('[^%s]+') do n = n + 1; out[n] = tonumber(x) or 0 end
  return out
end

-- sources of one <geometry>: id -> { stride, data }; vertices id -> { semantic -> source id }
local function sources(text, tick)
  local src, verts = {}, {}
  for open, body in text:gmatch('(<source[^>]*>)(.-)</source>') do
    local id = daetrim.attr(open, 'id')
    local arr = body:match('<float_array[^>]*>(.-)</float_array>')
    local stride = tonumber(daetrim.attr(body:match('<accessor[^>]*>') or '', 'stride') or '') or 1
    if id and arr then src[id] = { stride = stride, data = numbers(arr) } end
    if tick then tick() end
  end
  for open, body in text:gmatch('(<vertices[^>]*>)(.-)</vertices>') do
    local id = daetrim.attr(open, 'id')
    local v = {}
    for inp in body:gmatch('<input[^>]*>') do
      local sem, s = daetrim.attr(inp, 'semantic'), (daetrim.attr(inp, 'source') or ''):gsub('^#', '')
      if sem then v[sem] = s end
    end
    if id then verts[id] = v end
  end
  return src, verts
end

-- the primitive blocks of a geometry: { material = symbol, inputs = { {sem, set, src, off} }, stride, p, vcount }
local function primitives(text)
  local out = {}
  for _, tag in ipairs({ 'triangles', 'polylist' }) do
    for open, body in text:gmatch('(<' .. tag .. '[^>]*>)(.-)</' .. tag .. '>') do
      local pr = { material = daetrim.attr(open, 'material') or '', inputs = {}, stride = 1, tag = tag }
      for inp in body:gmatch('<input[^>]*>') do
        local off = tonumber(daetrim.attr(inp, 'offset') or '0') or 0
        pr.inputs[#pr.inputs + 1] = { sem = daetrim.attr(inp, 'semantic'), set = tonumber(daetrim.attr(inp, 'set') or '0') or 0,
          src = (daetrim.attr(inp, 'source') or ''):gsub('^#', ''), off = off }
        pr.stride = max(pr.stride, off + 1)
      end
      pr.p = body:match('<p>(.-)</p>') or ''
      pr.vcount = body:match('<vcount>(.-)</vcount>')
      out[#out + 1] = pr
    end
  end
  return out
end

-- instance_material symbol -> target (material id) of one instance's bind text
local function bindMap(bind)
  local m = {}
  for im in (bind or ''):gmatch('<instance_material[^>]*>') do
    local sym, tgt = daetrim.attr(im, 'symbol'), (daetrim.attr(im, 'target') or ''):gsub('^#', '')
    if sym then m[sym] = tgt end
  end
  return m
end

-- The whole model as flat arrays in the car's frame. Returns
--   { P = {x,y,z,...}, N = {x,y,z,...}, T0, T1 = {u,v,...}, C = {r,g,b,a,...},
--     groups = { [material id] = { corners = { pi, ni, t0i, t1i, ci, ... (5 per corner, 0 = none) }, hasT1, hasC } },
--     order = { material ids in file order }, tris = n }
function M.load(xml, tick)
  local ix = daetrim.index(xml)
  local fileM = daetrim.partMatrix(ix, { m = daetrim.ident() })
  local mdl = { P = {}, N = {}, T0 = {}, T1 = {}, C = {}, groups = {}, order = {}, tris = 0, ix = ix }
  local P, N, T0, T1, C = mdl.P, mdl.N, mdl.T0, mdl.T1, mdl.C
  local parsed = {}     -- geometry id -> { src, verts, prims }
  for _, name in ipairs(ix.nodeList) do
    local nd = ix.nodes[name]
    local m = daetrim.mul(fileM, nd.m)
    if M.hidden(name) then nd = { geom = {} } end
    -- normals: the linear part, renormalised (flexbody scales are uniform or near it)
    for _, g in ipairs(nd.geom or {}) do
      local text = ix.geometries[g.url]
      if text then
        local pg = parsed[g.url]
        if not pg then
          local src, verts = sources(text, tick)
          pg = { src = src, verts = verts, prims = primitives(text) }
          parsed[g.url] = pg
        end
        local binds = bindMap(g.bind)
        -- this instance's copies of the sources it uses: source id -> base index in the flat arrays
        local base = {}
        local function addSource(id, kind)
          local key = kind .. id
          if base[key] then return base[key] end
          local s = pg.src[id]
          if not s then return nil end
          local d, st = s.data, s.stride
          local n = floor(#d / st)
          local b
          if kind == 'P' then
            b = #P / 3
            for i = 0, n - 1 do
              local x, y, z = daetrim.apply(m, d[i * st + 1], d[i * st + 2], d[i * st + 3])
              local k = #P
              P[k + 1], P[k + 2], P[k + 3] = x, y, z
            end
          elseif kind == 'N' then
            b = #N / 3
            for i = 0, n - 1 do
              local x, y, z = d[i * st + 1], d[i * st + 2], d[i * st + 3]
              local nx, ny, nz = m[1] * x + m[2] * y + m[3] * z, m[5] * x + m[6] * y + m[7] * z, m[9] * x + m[10] * y + m[11] * z
              local l = sqrt(nx * nx + ny * ny + nz * nz)
              if l < 1e-12 then l = 1 end
              local k = #N
              N[k + 1], N[k + 2], N[k + 3] = nx / l, ny / l, nz / l
            end
          elseif kind == 'T0' or kind == 'T1' then
            local A = kind == 'T0' and T0 or T1
            b = #A / 2
            for i = 0, n - 1 do
              local k = #A
              A[k + 1], A[k + 2] = d[i * st + 1], d[i * st + 2] or 0
            end
          else
            b = #C / 4
            for i = 0, n - 1 do
              local k = #C
              C[k + 1], C[k + 2], C[k + 3], C[k + 4] = d[i * st + 1], d[i * st + 2] or 1, d[i * st + 3] or 1,
                st >= 4 and d[i * st + 4] or 1
            end
          end
          base[key] = b
          if tick then tick() end
          return b
        end
        for _, pr in ipairs(pg.prims) do
          local mat = binds[pr.material] or pr.material
          local grp = mdl.groups[mat]
          if not grp then grp = { corners = {} }; mdl.groups[mat] = grp; mdl.order[#mdl.order + 1] = mat end
          -- which offset feeds what: { offset, base } per kind
          local o = {}
          for _, inp in ipairs(pr.inputs) do
            if inp.sem == 'VERTEX' then
              local vv = pg.verts[inp.src] or {}
              for sem, sid in pairs(vv) do
                if sem == 'POSITION' then o.P = { inp.off, addSource(sid, 'P') }
                elseif sem == 'NORMAL' then o.N = { inp.off, addSource(sid, 'N') }
                elseif sem == 'TEXCOORD' and not o.T0 then o.T0 = { inp.off, addSource(sid, 'T0') }
                elseif sem == 'COLOR' then o.C = { inp.off, addSource(sid, 'C') } end
              end
            elseif inp.sem == 'NORMAL' then o.N = { inp.off, addSource(inp.src, 'N') }
            elseif inp.sem == 'TEXCOORD' and inp.set == 0 and not o.T0 then o.T0 = { inp.off, addSource(inp.src, 'T0') }
            elseif inp.sem == 'TEXCOORD' and inp.set ~= 0 and not o.T1 then o.T1 = { inp.off, addSource(inp.src, 'T1') }
            elseif inp.sem == 'COLOR' and not o.C then o.C = { inp.off, addSource(inp.src, 'C') } end
          end
          if o.P and o.P[2] then
            if o.T1 then grp.hasT1 = true end
            if o.C then grp.hasC = true end
            local idx = numbers(pr.p)
            local st = pr.stride
            local cn = grp.corners
            local function corner(k)       -- k = 0-based corner number in the block
              local b0 = k * st + 1
              local q = #cn
              cn[q + 1] = o.P[2] + idx[b0 + o.P[1]] + 1
              cn[q + 2] = o.N and o.N[2] and (o.N[2] + idx[b0 + o.N[1]] + 1) or 0
              cn[q + 3] = o.T0 and o.T0[2] and (o.T0[2] + idx[b0 + o.T0[1]] + 1) or 0
              cn[q + 4] = o.T1 and o.T1[2] and (o.T1[2] + idx[b0 + o.T1[1]] + 1) or 0
              cn[q + 5] = o.C and o.C[2] and (o.C[2] + idx[b0 + o.C[1]] + 1) or 0
            end
            if pr.tag == 'polylist' and pr.vcount then
              local k = 0
              for vc in pr.vcount:gmatch('%d+') do
                vc = tonumber(vc)
                for j = 1, vc - 2 do corner(k); corner(k + j); corner(k + j + 1); mdl.tris = mdl.tris + 1 end
                k = k + vc
              end
            else
              local nTri = floor(#idx / st / 3)
              for t = 0, nTri - 1 do
                corner(t * 3); corner(t * 3 + 1); corner(t * 3 + 2)
                mdl.tris = mdl.tris + 1
                if tick and t % 2000 == 1999 then tick() end
              end
            end
          end
          if tick then tick() end
        end
      end
    end
  end
  ix.geometries = nil        -- the copies of the file's geometry text: done with (the biggest part of the heap)
  return mdl
end

-- ------------------------------------------------------------------ the outer shell
-- Simplifying the LOD 0 model as it is tears it apart: it is dozens of separate panels with gaps, folded edges,
-- an engine bay and a cabin. So LOD 1 is made from its OUTER SHELL instead, the way a sheet would shrink-wrap the
-- car: the model is drawn into a grid of small cubes (VOXEL m), the air that reaches the grid's edge without passing
-- through a surface is "outside", and the faces between outside air and the rest form one closed skin. Each corner
-- of that skin is then pulled onto the nearest point of the real model (so the skin lies on the paint, not 2 cm off
-- it) and takes the material, normal, texture coordinates and colour of the model there. The skin is closed and
-- tidy, so the edge collapse below brings it down to a few thousand triangles without holes. The engine bay, the
-- insides of doors and panels and all the hidden detail are simply not part of it.
-- Glass does not stop the air (the shell runs in through the window openings and wraps the seats and dashboard, as
-- LOD 0 shows them through the glass); the glass panes themselves are added back from the model as they are.
M.VOXEL = 0.04

local function isGlass(mat)
  mat = mat:lower()
  return mat:find('glass', 1, true) ~= nil and not mat:find('light', 1, true)
end
M.isGlass = isGlass

-- closest point on triangle abc to p (Ericson, Real-Time Collision Detection 5.1.5): x, y, z, barycentrics u, v, w
local function closest(px, py, pz, ax, ay, az, bx, by, bz, cx, cy, cz)
  local abx, aby, abz = bx - ax, by - ay, bz - az
  local acx, acy, acz = cx - ax, cy - ay, cz - az
  local apx, apy, apz = px - ax, py - ay, pz - az
  local d1 = abx * apx + aby * apy + abz * apz
  local d2 = acx * apx + acy * apy + acz * apz
  if d1 <= 0 and d2 <= 0 then return ax, ay, az, 1, 0, 0 end
  local bpx, bpy, bpz = px - bx, py - by, pz - bz
  local d3 = abx * bpx + aby * bpy + abz * bpz
  local d4 = acx * bpx + acy * bpy + acz * bpz
  if d3 >= 0 and d4 <= d3 then return bx, by, bz, 0, 1, 0 end
  local vc = d1 * d4 - d3 * d2
  if vc <= 0 and d1 >= 0 and d3 <= 0 then
    local v = d1 / (d1 - d3)
    return ax + v * abx, ay + v * aby, az + v * abz, 1 - v, v, 0
  end
  local cpx, cpy, cpz = px - cx, py - cy, pz - cz
  local d5 = abx * cpx + aby * cpy + abz * cpz
  local d6 = acx * cpx + acy * cpy + acz * cpz
  if d6 >= 0 and d5 <= d6 then return cx, cy, cz, 0, 0, 1 end
  local vb = d5 * d2 - d1 * d6
  if vb <= 0 and d2 >= 0 and d6 <= 0 then
    local w = d2 / (d2 - d6)
    return ax + w * acx, ay + w * acy, az + w * acz, 1 - w, 0, w
  end
  local va = d3 * d6 - d5 * d4
  if va <= 0 and (d4 - d3) >= 0 and (d5 - d6) >= 0 then
    local w = (d4 - d3) / ((d4 - d3) + (d5 - d6))
    return bx + w * (cx - bx), by + w * (cy - by), bz + w * (cz - bz), 0, 1 - w, w
  end
  local denom = 1 / (va + vb + vc)
  local v, w = vb * denom, vc * denom
  return ax + abx * v + acx * w, ay + aby * v + acy * w, az + abz * v + acz * w, 1 - v - w, v, w
end
M.closest = closest

-- The shell of model `mdl` as a new model of the same shape (P, N, T0, T1, C, groups, order) for M.simplify.
-- nil when the grid would be too big (not a car).
function M.shell(mdl, tick)
  local P = mdl.P
  local s = M.VOXEL
  -- every triangle once: group index, corner offset
  local tG, tQ, nT = {}, {}, 0
  local x0, y0, z0, x1, y1, z1 = math.huge, math.huge, math.huge, -math.huge, -math.huge, -math.huge
  for gi, mat in ipairs(mdl.order) do
    local cn = mdl.groups[mat].corners
    if not isGlass(mat) then
      for q = 0, #cn - 1, 15 do
        nT = nT + 1
        tG[nT], tQ[nT] = gi, q
        for k = 0, 2 do
          local pi = cn[q + k * 5 + 1]
          local x, y, z = P[pi * 3 - 2], P[pi * 3 - 1], P[pi * 3]
          if x < x0 then x0 = x end
          if x > x1 then x1 = x end
          if y < y0 then y0 = y end
          if y > y1 then y1 = y end
          if z < z0 then z0 = z end
          if z > z1 then z1 = z end
        end
      end
    end
  end
  if nT == 0 then return nil end
  x0, y0, z0 = x0 - 1.5 * s, y0 - 1.5 * s, z0 - 1.5 * s
  local nx, ny, nz = floor((x1 - x0) / s) + 3, floor((y1 - y0) / s) + 3, floor((z1 - z0) / s) + 3
  if nx * ny * nz > 3e6 then return nil end
  local nxy = nx * ny
  -- 1) the surfaces into the grid; each cube keeps up to 6 of the triangles through it
  local reg = {}
  local function corners(t)
    local cn = mdl.groups[mdl.order[tG[t]]].corners
    local q = tQ[t]
    local a, b, c = cn[q + 1], cn[q + 6], cn[q + 11]
    return P[a * 3 - 2], P[a * 3 - 1], P[a * 3], P[b * 3 - 2], P[b * 3 - 1], P[b * 3], P[c * 3 - 2], P[c * 3 - 1], P[c * 3]
  end
  for t = 1, nT do
    local ax, ay, az, bx, by, bz, cx, cy, cz = corners(t)
    local l = max(sqrt((bx - ax) ^ 2 + (by - ay) ^ 2 + (bz - az) ^ 2), sqrt((cx - ax) ^ 2 + (cy - ay) ^ 2 + (cz - az) ^ 2),
      sqrt((cx - bx) ^ 2 + (cy - by) ^ 2 + (cz - bz) ^ 2))
    local n = floor(l / (0.5 * s)) + 1
    local last
    for i = 0, n do
      for j = 0, n - i do
        local u, v = i / n, j / n
        local w = 1 - u - v
        local cell = floor((w * ax + u * bx + v * cx - x0) / s) + floor((w * ay + u * by + v * cy - y0) / s) * nx
          + floor((w * az + u * bz + v * cz - z0) / s) * nxy
        if cell ~= last then
          last = cell
          local r = reg[cell]
          if not r then reg[cell] = { t } elseif #r < 6 and r[#r] ~= t then r[#r + 1] = t end
        end
      end
    end
    if tick and t % 400 == 0 then tick() end
  end
  -- 2) outside air
  local outside = { [0] = true }
  local queue, head = { 0 }, 1
  while head <= #queue do
    local c = queue[head]
    head = head + 1
    local x, y, z = c % nx, floor(c / nx) % ny, floor(c / nxy)
    if x > 0 and not outside[c - 1] and not reg[c - 1] then outside[c - 1] = true; queue[#queue + 1] = c - 1 end
    if x < nx - 1 and not outside[c + 1] and not reg[c + 1] then outside[c + 1] = true; queue[#queue + 1] = c + 1 end
    if y > 0 and not outside[c - nx] and not reg[c - nx] then outside[c - nx] = true; queue[#queue + 1] = c - nx end
    if y < ny - 1 and not outside[c + nx] and not reg[c + nx] then outside[c + nx] = true; queue[#queue + 1] = c + nx end
    if z > 0 and not outside[c - nxy] and not reg[c - nxy] then outside[c - nxy] = true; queue[#queue + 1] = c - nxy end
    if z < nz - 1 and not outside[c + nxy] and not reg[c + nxy] then outside[c + nxy] = true; queue[#queue + 1] = c + nxy end
    if tick and head % 20000 == 0 then tick() end
  end
  -- 3) the new model
  local out = { P = {}, N = {}, T0 = {}, T1 = {}, C = {}, groups = {}, order = {}, tris = 0, ix = mdl.ix }
  local OP, ON, OT0, OT1, OC = out.P, out.N, out.T0, out.T1, out.C
  local lx, lxy = nx + 1, (nx + 1) * (ny + 1)
  local lattice = {}           -- lattice point -> vertex index in out.P
  local function candidates(L, f)
    -- the cubes round lattice point L (i, j, k): cubes i-1..i, j-1..j, k-1..k
    local i, j, k = L % lx, floor(L / lx) % (ny + 1), floor(L / lxy)
    for dk = -1, 0 do
      for dj = -1, 0 do
        for di = -1, 0 do
          local r = reg[(i + di) + (j + dj) * nx + (k + dk) * nxy]
          if r then for _, t in ipairs(r) do f(t) end end
        end
      end
    end
  end
  local function vertexOf(L)
    local v = lattice[L]
    if v then return v end
    local i, j, k = L % lx, floor(L / lx) % (ny + 1), floor(L / lxy)
    local px, py, pz = x0 + i * s, y0 + j * s, z0 + k * s
    local bx, by, bz, bd = px, py, pz, (1.6 * s) ^ 2
    candidates(L, function(t)
      local ax, ay, az, b1, b2, b3, c1, c2, c3 = corners(t)
      local qx, qy, qz = closest(px, py, pz, ax, ay, az, b1, b2, b3, c1, c2, c3)
      local d = (qx - px) ^ 2 + (qy - py) ^ 2 + (qz - pz) ^ 2
      if d < bd then bx, by, bz, bd = qx, qy, qz, d end
    end)
    v = #OP / 3 + 1
    OP[#OP + 1], OP[#OP + 2], OP[#OP + 3] = bx, by, bz
    lattice[L] = v
    return v
  end
  -- attributes of material group g at lattice point L: from the nearest triangle of that group round it (else
  -- fallback triangle tf), interpolated at the nearest point. Cached per (L, g).
  local attr = {}
  local function attrOf(L, g, tf)
    local key = L * 256 + g
    local a = attr[key]
    if a then return a end
    local v = lattice[L]
    local px, py, pz = OP[v * 3 - 2], OP[v * 3 - 1], OP[v * 3]
    local bt, bd, bu, bv, bw = nil, math.huge, 0, 0, 0
    local function try(t)
      if tG[t] == g then
        local ax, ay, az, b1, b2, b3, c1, c2, c3 = corners(t)
        local qx, qy, qz, u, w1, w2 = closest(px, py, pz, ax, ay, az, b1, b2, b3, c1, c2, c3)
        local d = (qx - px) ^ 2 + (qy - py) ^ 2 + (qz - pz) ^ 2
        if d < bd then bt, bd, bu, bv, bw = t, d, u, w1, w2 end
      end
    end
    candidates(L, try)
    if not bt then try(tf) end
    local cn = mdl.groups[mdl.order[g]].corners
    local q = tQ[bt]
    local function mix(A, nComp, idx1, idx2, idx3)
      if idx1 == 0 or idx2 == 0 or idx3 == 0 then return nil end
      local r = {}
      for c = 1, nComp do
        r[c] = bu * A[(idx1 - 1) * nComp + c] + bv * A[(idx2 - 1) * nComp + c] + bw * A[(idx3 - 1) * nComp + c]
      end
      return r
    end
    a = { 0, 0, 0, 0, 0 }
    a[1] = v
    local n = mix(mdl.N, 3, cn[q + 2], cn[q + 7], cn[q + 12])
    if n then
      local l = sqrt(n[1] ^ 2 + n[2] ^ 2 + n[3] ^ 2)
      if l > 1e-9 then
        ON[#ON + 1], ON[#ON + 2], ON[#ON + 3] = n[1] / l, n[2] / l, n[3] / l
        a[2] = #ON / 3
      end
    end
    local t0 = mix(mdl.T0, 2, cn[q + 3], cn[q + 8], cn[q + 13])
    if t0 then OT0[#OT0 + 1], OT0[#OT0 + 2] = t0[1], t0[2]; a[3] = #OT0 / 2 end
    local t1 = mix(mdl.T1, 2, cn[q + 4], cn[q + 9], cn[q + 14])
    if t1 then OT1[#OT1 + 1], OT1[#OT1 + 2] = t1[1], t1[2]; a[4] = #OT1 / 2 end
    local c = mix(mdl.C, 4, cn[q + 5], cn[q + 10], cn[q + 15])
    if c then OC[#OC + 1], OC[#OC + 2], OC[#OC + 3], OC[#OC + 4] = c[1], c[2], c[3], c[4]; a[5] = #OC / 4 end
    attr[key] = a
    return a
  end
  local function group(g)
    local mat = mdl.order[g]
    local grp = out.groups[mat]
    if not grp then
      local src = mdl.groups[mat]
      grp = { corners = {}, hasT1 = src.hasT1, hasC = src.hasC }
      out.groups[mat] = grp
      out.order[#out.order + 1] = mat
    end
    return grp
  end
  local function emit(grp, a)
    local cn = grp.corners
    local q = #cn
    cn[q + 1], cn[q + 2], cn[q + 3], cn[q + 4], cn[q + 5] = a[1], a[2], a[3], a[4], a[5]
  end
  -- each face between an outside cube c and a solid cube n: a quad on their shared face, facing c
  -- (axis 1 = x, 2 = y, 3 = z; dir = +1 when n is on the + side of c)
  local AX = { { 1, lx, lxy }, { lx, lxy, 1 }, { lxy, 1, lx } }    -- per axis: normal step, then the two in-face steps
  local nQuads = 0
  local function quad(c, n, axis, dir)
    local i, j, k = c % nx, floor(c / nx) % ny, floor(c / nxy)
    local L = i + j * lx + k * lxy
    local st = AX[axis]
    if dir > 0 then L = L + st[1] end
    local a, b, d = L, L + st[2], L + st[2] + st[3]
    local e = L + st[3]
    -- the material: the triangle of cube n nearest to the face centre
    local fx = x0 + (i + 0.5) * s + (axis == 1 and dir * 0.5 * s or 0)
    local fy = y0 + (j + 0.5) * s + (axis == 2 and dir * 0.5 * s or 0)
    local fz = z0 + (k + 0.5) * s + (axis == 3 and dir * 0.5 * s or 0)
    -- (a triangle that faces the outside air wins over one that faces away by half a cube: the bonnet's paint, not
    -- the engine bay under it)
    local bt, bd = nil, math.huge
    for _, t in ipairs(reg[n]) do
      local ax, ay, az, b1, b2, b3, c1, c2, c3 = corners(t)
      local qx, qy, qz = closest(fx, fy, fz, ax, ay, az, b1, b2, b3, c1, c2, c3)
      local dd = sqrt((qx - fx) ^ 2 + (qy - fy) ^ 2 + (qz - fz) ^ 2)
      local ux, uy, uz, wx, wy, wz = b1 - ax, b2 - ay, b3 - az, c1 - ax, c2 - ay, c3 - az
      local gn = axis == 1 and (uy * wz - uz * wy) or axis == 2 and (uz * wx - ux * wz) or (ux * wy - uy * wx)
      if gn * dir > 0 then dd = dd + 0.5 * s end     -- dir > 0: the outside is on the - side
      if dd < bd then bt, bd = t, dd end
    end
    local g = tG[bt]
    vertexOf(a); vertexOf(b); vertexOf(d); vertexOf(e)
    local A, B, D, E = attrOf(a, g, bt), attrOf(b, g, bt), attrOf(d, g, bt), attrOf(e, g, bt)
    local grp = group(g)
    -- winding: the face looks into c (outside). a->b->d->e turns about +axis; flip when the outside is on the + side
    if dir > 0 then A, E = E, A; B, D = D, B end
    emit(grp, A); emit(grp, B); emit(grp, D)
    emit(grp, A); emit(grp, D); emit(grp, E)
    out.tris = out.tris + 2
    nQuads = nQuads + 1
    if tick and nQuads % 300 == 0 then tick() end
  end
  for c in pairs(outside) do
    local x, y, z = c % nx, floor(c / nx) % ny, floor(c / nxy)
    if x > 0 and reg[c - 1] then quad(c, c - 1, 1, -1) end
    if x < nx - 1 and reg[c + 1] then quad(c, c + 1, 1, 1) end
    if y > 0 and reg[c - nx] then quad(c, c - nx, 2, -1) end
    if y < ny - 1 and reg[c + nx] then quad(c, c + nx, 2, 1) end
    if z > 0 and reg[c - nxy] then quad(c, c - nxy, 3, -1) end
    if z < nz - 1 and reg[c + nxy] then quad(c, c + nxy, 3, 1) end
  end
  -- 4) the glass panes as they are
  for gi, mat in ipairs(mdl.order) do
    if isGlass(mat) then
      local src = mdl.groups[mat]
      local grp = group(gi)
      local cn = src.corners
      for q = 0, #cn - 1, 5 do
        local pi = cn[q + 1]
        OP[#OP + 1], OP[#OP + 2], OP[#OP + 3] = P[pi * 3 - 2], P[pi * 3 - 1], P[pi * 3]
        local a = { #OP / 3, 0, 0, 0, 0 }
        local ni = cn[q + 2]
        if ni > 0 then ON[#ON + 1], ON[#ON + 2], ON[#ON + 3] = mdl.N[ni * 3 - 2], mdl.N[ni * 3 - 1], mdl.N[ni * 3]; a[2] = #ON / 3 end
        local t0 = cn[q + 3]
        if t0 > 0 then OT0[#OT0 + 1], OT0[#OT0 + 2] = mdl.T0[t0 * 2 - 1], mdl.T0[t0 * 2]; a[3] = #OT0 / 2 end
        local t1 = cn[q + 4]
        if t1 > 0 then OT1[#OT1 + 1], OT1[#OT1 + 2] = mdl.T1[t1 * 2 - 1], mdl.T1[t1 * 2]; a[4] = #OT1 / 2 end
        local c = cn[q + 5]
        if c > 0 then
          OC[#OC + 1], OC[#OC + 2], OC[#OC + 3], OC[#OC + 4] = mdl.C[c * 4 - 3], mdl.C[c * 4 - 2], mdl.C[c * 4 - 1], mdl.C[c * 4]
          a[5] = #OC / 4
        end
        emit(grp, a)
      end
      out.tris = out.tris + #cn / 15
    end
  end
  return out
end

-- ------------------------------------------------------------------ simplification (quadric edge collapse)
-- Garland-Heckbert: every vertex carries the sum of the squared distances to the planes of its triangles (area
-- weighted), plus planes standing on the open edges (panel rims, window openings) so outlines do not shrink. The
-- cheapest edge goes first: its two ends become one, at whichever of the two ends or their midpoint costs least. An
-- edge whose collapse would turn a neighbouring triangle over waits (it is tried again later at a higher cost).
-- Corners keep their own normal, texture coordinates and colour; only positions move.
local BOUND_W = 4             -- weight of the open-edge planes against the surface planes
-- Extremes (in-game run 20261203_042623_lod1: every LOD 1 came out up to 23 cm narrower / 10 cm higher at the bottom
-- than its LOD 0, since collapses pick an end or the middle of an edge and so cut mirror tips and the round bottoms
-- of the tyres). Vertices within EXT_TOL of the box's faces get a heavy plane quadric for that face, so collapses keep
-- them on it; what is left is fitted back onto the shell's box at the end (M.stats.fit, a few mm).
local EXT_TOL, EXT_W = 0.015, 10

local function quadAdd(Q, v, a, b, c, d, w)
  local k = (v - 1) * 10
  Q[k + 1] = Q[k + 1] + w * a * a; Q[k + 2] = Q[k + 2] + w * a * b; Q[k + 3] = Q[k + 3] + w * a * c
  Q[k + 4] = Q[k + 4] + w * a * d; Q[k + 5] = Q[k + 5] + w * b * b; Q[k + 6] = Q[k + 6] + w * b * c
  Q[k + 7] = Q[k + 7] + w * b * d; Q[k + 8] = Q[k + 8] + w * c * c; Q[k + 9] = Q[k + 9] + w * c * d
  Q[k + 10] = Q[k + 10] + w * d * d
end

-- error of the summed quadric of a and b at x, y, z
local function quadErr(Q, a, b, x, y, z)
  local ka, kb = (a - 1) * 10, (b - 1) * 10
  local q1, q2, q3, q4 = Q[ka + 1] + Q[kb + 1], Q[ka + 2] + Q[kb + 2], Q[ka + 3] + Q[kb + 3], Q[ka + 4] + Q[kb + 4]
  local q5, q6, q7 = Q[ka + 5] + Q[kb + 5], Q[ka + 6] + Q[kb + 6], Q[ka + 7] + Q[kb + 7]
  local q8, q9, q10 = Q[ka + 8] + Q[kb + 8], Q[ka + 9] + Q[kb + 9], Q[ka + 10] + Q[kb + 10]
  return q1 * x * x + 2 * q2 * x * y + 2 * q3 * x * z + 2 * q4 * x + q5 * y * y + 2 * q6 * y * z + 2 * q7 * y
    + q8 * z * z + 2 * q9 * z + q10
end

-- binary heap of edges: cost, a, b, and the versions of a and b when pushed (stale entries are skipped)
local function heapPush(H, cost, a, b, va, vb)
  local n = H.n + 1
  H.n = n
  local i = n
  while i > 1 do
    local p = floor(i / 2)
    if H.c[p] <= cost then break end
    H.c[i], H.a[i], H.b[i], H.va[i], H.vb[i] = H.c[p], H.a[p], H.b[p], H.va[p], H.vb[p]
    i = p
  end
  H.c[i], H.a[i], H.b[i], H.va[i], H.vb[i] = cost, a, b, va, vb
end

local function heapPop(H)
  local n = H.n
  if n == 0 then return nil end
  local c, a, b, va, vb = H.c[1], H.a[1], H.b[1], H.va[1], H.vb[1]
  local lc, la, lb, lva, lvb = H.c[n], H.a[n], H.b[n], H.va[n], H.vb[n]
  n = n - 1
  H.n = n
  local i = 1
  while true do
    local l = i * 2
    if l > n then break end
    local r = l + 1
    if r <= n and H.c[r] < H.c[l] then l = r end
    if H.c[l] >= lc then break end
    H.c[i], H.a[i], H.b[i], H.va[i], H.vb[i] = H.c[l], H.a[l], H.b[l], H.va[l], H.vb[l]
    i = l
  end
  if n > 0 then H.c[i], H.a[i], H.b[i], H.va[i], H.vb[i] = lc, la, lb, lva, lvb end
  return c, a, b, va, vb
end

-- Simplify the model to at most `target` triangles. Returns { tris = n, mat = { [t] = material }, tv = { 3 vertex ids
-- per triangle }, tc = { 3 corner numbers per triangle (into the groups' corner lists) }, alive = { [t] = true },
-- X, Y, Z = vertex positions }.
function M.simplify(mdl, target, tick)
  target = target or M.TARGET_TRIS
  local P = mdl.P
  -- 1) weld corners by position (0.1 mm) into vertices; triangles over all materials
  local vmap, X, Y, Z, nv = {}, {}, {}, {}, 0
  local tv, tg, tq, nt = {}, {}, {}, 0      -- vertex ids, group (material) of each triangle, its first corner index
  local q = 1e4
  local function weld(pi)
    local k = (pi - 1) * 3
    local x, y, z = P[k + 1], P[k + 2], P[k + 3]
    local key = (floor(x * q + 0.5) * 1e6 + floor(y * q + 0.5)) * 1e6 + floor(z * q + 0.5)
    local id = vmap[key]
    if not id then nv = nv + 1; id = nv; vmap[key] = id; X[id], Y[id], Z[id] = x, y, z end
    return id
  end
  for gi, mat in ipairs(mdl.order) do
    local cn = mdl.groups[mat].corners
    for c0 = 0, #cn / 5 - 1, 3 do
      local a, b, c = weld(cn[c0 * 5 + 1]), weld(cn[c0 * 5 + 6]), weld(cn[c0 * 5 + 11])
      if a ~= b and b ~= c and a ~= c then
        nt = nt + 1
        tv[nt * 3 - 2], tv[nt * 3 - 1], tv[nt * 3] = a, b, c
        tg[nt], tq[nt] = gi, c0
      end
      if tick and c0 % 6000 == 5997 then tick() end
    end
  end
  vmap = nil
  -- 2) adjacency, quadrics
  local vt = {}                -- vertex -> { triangles }
  for v = 1, nv do vt[v] = {} end
  local Q = {}
  for i = 1, nv * 10 do Q[i] = 0 end
  local edges = {}             -- a * 2^22 + b (a < b) -> count of triangles
  local edgeGroup = {}         -- same key -> the material of its triangles, -1 when two meet there
  for t = 1, nt do
    local a, b, c = tv[t * 3 - 2], tv[t * 3 - 1], tv[t * 3]
    local A, B, C = vt[a], vt[b], vt[c]
    A[#A + 1], B[#B + 1], C[#C + 1] = t, t, t
    local ux, uy, uz = X[b] - X[a], Y[b] - Y[a], Z[b] - Z[a]
    local wx, wy, wz = X[c] - X[a], Y[c] - Y[a], Z[c] - Z[a]
    local nx, ny, nz = uy * wz - uz * wy, uz * wx - ux * wz, ux * wy - uy * wx
    local l = sqrt(nx * nx + ny * ny + nz * nz)
    if l > 1e-14 then
      nx, ny, nz = nx / l, ny / l, nz / l
      local d = -(nx * X[a] + ny * Y[a] + nz * Z[a])
      local w = l * 0.5
      quadAdd(Q, a, nx, ny, nz, d, w); quadAdd(Q, b, nx, ny, nz, d, w); quadAdd(Q, c, nx, ny, nz, d, w)
    end
    for k = 0, 2 do
      local p, r = tv[t * 3 - 2 + k], tv[t * 3 - 2 + (k + 1) % 3]
      local key = p < r and (p * 4194304 + r) or (r * 4194304 + p)
      edges[key] = (edges[key] or 0) + 1
      -- an edge between two materials (a trim strip on a door, a lamp in a bumper) is kept like an open edge
      local eg = edgeGroup[key]
      if eg == nil then edgeGroup[key] = tg[t] elseif eg ~= tg[t] then edgeGroup[key] = -1 end
    end
    if tick and t % 3000 == 0 then tick() end
  end
  -- open edges: a plane through the edge, upright on its triangle
  for t = 1, nt do
    local a, b, c = tv[t * 3 - 2], tv[t * 3 - 1], tv[t * 3]
    local ux, uy, uz = X[b] - X[a], Y[b] - Y[a], Z[b] - Z[a]
    local wx, wy, wz = X[c] - X[a], Y[c] - Y[a], Z[c] - Z[a]
    local nx, ny, nz = uy * wz - uz * wy, uz * wx - ux * wz, ux * wy - uy * wx
    local ln = sqrt(nx * nx + ny * ny + nz * nz)
    if ln > 1e-14 then
      nx, ny, nz = nx / ln, ny / ln, nz / ln
      for k = 0, 2 do
        local p, r = tv[t * 3 - 2 + k], tv[t * 3 - 2 + (k + 1) % 3]
        local key = p < r and (p * 4194304 + r) or (r * 4194304 + p)
        if edges[key] == 1 or edgeGroup[key] == -1 then
          local ex, ey, ez = X[r] - X[p], Y[r] - Y[p], Z[r] - Z[p]
          local el = sqrt(ex * ex + ey * ey + ez * ez)
          if el > 1e-9 then
            -- plane normal = edge x face normal
            local px, py, pz = ey * nz - ez * ny, ez * nx - ex * nz, ex * ny - ey * nx
            local pl = sqrt(px * px + py * py + pz * pz)
            if pl > 1e-12 then
              px, py, pz = px / pl, py / pl, pz / pl
              local d = -(px * X[p] + py * Y[p] + pz * Z[p])
              quadAdd(Q, p, px, py, pz, d, BOUND_W * el * el); quadAdd(Q, r, px, py, pz, d, BOUND_W * el * el)
            end
          end
        end
      end
    end
  end
  -- the box's faces: heavy planes on the vertices that touch them
  local lo, hi = { 1e9, 1e9, 1e9 }, { -1e9, -1e9, -1e9 }
  local axes = { X, Y, Z }
  for a = 1, 3 do
    local A = axes[a]
    for v = 1, nv do local x = A[v]; if x < lo[a] then lo[a] = x end; if x > hi[a] then hi[a] = x end end
  end
  for a = 1, 3 do
    local A = axes[a]
    local na, nb2, nc = a == 1 and 1 or 0, a == 2 and 1 or 0, a == 3 and 1 or 0
    for v = 1, nv do
      if A[v] - lo[a] < EXT_TOL then quadAdd(Q, v, na, nb2, nc, -lo[a], EXT_W) end
      if hi[a] - A[v] < EXT_TOL then quadAdd(Q, v, na, nb2, nc, -hi[a], EXT_W) end
    end
  end
  -- 3) the heap
  local ver = {}
  for v = 1, nv do ver[v] = 0 end
  local H = { n = 0, c = {}, a = {}, b = {}, va = {}, vb = {} }
  local function best(a, b)
    local mx, my, mz = (X[a] + X[b]) / 2, (Y[a] + Y[b]) / 2, (Z[a] + Z[b]) / 2
    local ea, eb, em = quadErr(Q, a, b, X[a], Y[a], Z[a]), quadErr(Q, a, b, X[b], Y[b], Z[b]), quadErr(Q, a, b, mx, my, mz)
    if em <= ea and em <= eb then return em, mx, my, mz end
    if ea <= eb then return ea, X[a], Y[a], Z[a] end
    return eb, X[b], Y[b], Z[b]
  end
  local function push(a, b, extra)
    local e = best(a, b)
    heapPush(H, e + (extra or 0), a, b, ver[a], ver[b])
  end
  for key in pairs(edges) do
    local a = floor(key / 4194304)
    push(a, key - a * 4194304)
  end
  if tick then tick() end
  -- 4) collapse
  local alive = {}
  for t = 1, nt do alive[t] = true end
  local live = nt
  local function normalOf(t, mv, mx, my, mz)
    local i = t * 3 - 2
    local a, b, c = tv[i], tv[i + 1], tv[i + 2]
    local ax, ay, az = X[a], Y[a], Z[a]
    local bx, by, bz = X[b], Y[b], Z[b]
    local cx, cy, cz = X[c], Y[c], Z[c]
    if mv then
      if a == mv[1] or a == mv[2] then ax, ay, az = mx, my, mz end
      if b == mv[1] or b == mv[2] then bx, by, bz = mx, my, mz end
      if c == mv[1] or c == mv[2] then cx, cy, cz = mx, my, mz end
    end
    local ux, uy, uz = bx - ax, by - ay, bz - az
    local wx, wy, wz = cx - ax, cy - ay, cz - az
    return uy * wz - uz * wy, uz * wx - ux * wz, ux * wy - uy * wx
  end
  local mvPair = { 0, 0 }
  local steps = 0
  while live > target do
    local cost, a, b, va, vb = heapPop(H)
    if not cost then break end
    if ver[a] == va and ver[b] == vb and vt[a] and vt[b] then
      local _, mx, my, mz = best(a, b)
      mvPair[1], mvPair[2] = a, b
      -- would a triangle that keeps its area turn over?
      local flips = false
      for _, list in ipairs({ vt[a], vt[b] }) do
        for _, t in ipairs(list) do
          local i = t * 3 - 2
          local hasA = tv[i] == a or tv[i + 1] == a or tv[i + 2] == a
          local hasB = tv[i] == b or tv[i + 1] == b or tv[i + 2] == b
          if alive[t] and not (hasA and hasB) then
            local n1x, n1y, n1z = normalOf(t)
            local n2x, n2y, n2z = normalOf(t, mvPair, mx, my, mz)
            local d = n1x * n2x + n1y * n2y + n1z * n2z
            local l1 = n1x * n1x + n1y * n1y + n1z * n1z
            local l2 = n2x * n2x + n2y * n2y + n2z * n2z
            if l1 > 1e-20 and l2 > 1e-24 and d < 0.05 * sqrt(l1 * l2) then flips = true; break end
          end
        end
        if flips then break end
      end
      -- link condition: a and b may share only the neighbours of the triangles on their edge (else the collapse
      -- pinches the surface into a fin or a spike)
      if not flips then
        local na, shared, onEdge = {}, 0, 0
        for _, t in ipairs(vt[a]) do
          if alive[t] then
            local i = t * 3 - 2
            for k = 0, 2 do na[tv[i + k]] = true end
            if tv[i] == b or tv[i + 1] == b or tv[i + 2] == b then onEdge = onEdge + 1 end
          end
        end
        local seenB = {}
        for _, t in ipairs(vt[b]) do
          if alive[t] then
            local i = t * 3 - 2
            for k = 0, 2 do
              local u = tv[i + k]
              if u ~= a and u ~= b and na[u] and not seenB[u] then seenB[u] = true; shared = shared + 1 end
            end
          end
        end
        if shared > onEdge then flips = true end
      end
      if flips then
        -- not now: it comes back when a collapse next to it changes its neighbourhood
        M.stats.refused = M.stats.refused + 1
      else
        -- b takes a's place
        X[b], Y[b], Z[b] = mx, my, mz
        local ka, kb = (a - 1) * 10, (b - 1) * 10
        for j = 1, 10 do Q[kb + j] = Q[kb + j] + Q[ka + j] end
        local keep = {}
        for _, t in ipairs(vt[b]) do if alive[t] then keep[#keep + 1] = t end end
        for _, t in ipairs(vt[a]) do
          if alive[t] then
            local i = t * 3 - 2
            if tv[i] == b or tv[i + 1] == b or tv[i + 2] == b then
              alive[t] = false
              live = live - 1
            else
              if tv[i] == a then tv[i] = b elseif tv[i + 1] == a then tv[i + 1] = b else tv[i + 2] = b end
              keep[#keep + 1] = t
            end
          end
        end
        local list = {}
        for _, t in ipairs(keep) do if alive[t] then list[#list + 1] = t end end
        vt[b], vt[a] = list, nil
        ver[b] = ver[b] + 1
        -- b's edges again at their new costs, and its neighbours' edges too (their neighbourhood changed, so an edge
        -- refused before may go now); older entries are stale (versions moved)
        local nb = {}
        for _, t in ipairs(list) do
          local i = t * 3 - 2
          for k = 0, 2 do local u = tv[i + k]; if u ~= b then nb[u] = true end end
        end
        for u in pairs(nb) do
          ver[u] = ver[u] + 1
          local ws = {}
          for _, t in ipairs(vt[u]) do
            if alive[t] then
              local i = t * 3 - 2
              for k = 0, 2 do local w = tv[i + k]; if w ~= u then ws[w] = true end end
            end
          end
          for w in pairs(ws) do if w ~= b then push(u < w and u or w, u < w and w or u) end end
        end
        for u in pairs(nb) do push(u < b and u or b, u < b and b or u) end
      end
    end
    steps = steps + 1
    if tick and steps % 500 == 0 then tick() end
  end
  -- 5) fit the result's box onto the shell's (so LOD 1 is exactly LOD 0's size and sits on the same spot)
  local lo1, hi1 = { 1e9, 1e9, 1e9 }, { -1e9, -1e9, -1e9 }
  for t = 1, nt do
    if alive[t] then
      for k = 0, 2 do
        local v = tv[t * 3 - 2 + k]
        for a = 1, 3 do
          local x = axes[a][v]
          if x < lo1[a] then lo1[a] = x end
          if x > hi1[a] then hi1[a] = x end
        end
      end
    end
  end
  local fit = {}
  for a = 1, 3 do
    local e1, e0 = hi1[a] - lo1[a], hi[a] - lo[a]
    if e1 > 1e-6 and e0 > 1e-6 then
      local k, A, l0, l1 = e0 / e1, axes[a], lo[a], lo1[a]
      for v = 1, nv do A[v] = l0 + (A[v] - l1) * k end
      fit[a] = math.max(math.abs(lo1[a] - lo[a]), math.abs(hi1[a] - hi[a]))
    else
      fit[a] = 0
    end
  end
  M.stats.fit = fit
  return { tris = live, alive = alive, tv = tv, tg = tg, tq = tq, nt = nt, X = X, Y = Y, Z = Z, fit = fit }
end

-- ------------------------------------------------------------------ profile (for LOD 2)
-- Box of the whole model and its roof line: 24 bins along the length (front = -Y first), the highest point in each.
-- belt = the bonnet / boot height (the lower of the two ends' roof line), cabin = the run of bins above
-- belt + 60 % of (roof - belt): its length and its centre's offset forward of the box centre (m).
function M.profile(mdl)
  local P = mdl.P
  local n = #P / 3
  if n == 0 then return nil end
  local x0, y0, z0, x1, y1, z1 = math.huge, math.huge, math.huge, -math.huge, -math.huge, -math.huge
  for i = 0, n - 1 do
    local x, y, z = P[i * 3 + 1], P[i * 3 + 2], P[i * 3 + 3]
    if x < x0 then x0 = x end; if x > x1 then x1 = x end
    if y < y0 then y0 = y end; if y > y1 then y1 = y end
    if z < z0 then z0 = z end; if z > z1 then z1 = z end
  end
  local B = 24
  local top = {}
  for i = 1, B do top[i] = z0 end
  local len = max(y1 - y0, 1e-3)
  for i = 0, n - 1 do
    local bi = min(B, floor((P[i * 3 + 2] - y0) / len * B) + 1)
    if P[i * 3 + 3] > top[bi] then top[bi] = P[i * 3 + 3] end
  end
  local h = z1 - z0
  -- ends: mean of the two outer bins at each end (bumper corners can dip)
  local front = (top[2] + top[3]) / 2 - z0
  local back = (top[B - 1] + top[B - 2]) / 2 - z0
  local belt = min(front, back)
  local cut = z0 + belt + 0.6 * (h - belt)
  local a, b
  for i = 1, B do
    if top[i] >= cut then a = a or i; b = i end
  end
  local prof = { len = len, width = x1 - x0, height = h, cx = (x0 + x1) / 2, cy = (y0 + y1) / 2, minZ = z0,
    belt = belt, top = {} }
  for i = 1, B do prof.top[i] = math.floor((top[i] - z0) * 100 + 0.5) / 100 end
  if a then
    prof.cabLen = (b - a + 1) / B * len
    -- forward = -Y: bins from the front, so a centre at bin (a+b)/2 lies (B/2 - (a+b-1)/2) / B * len ahead of centre
    prof.cabShift = (B / 2 - (a + b - 1) / 2) / B * len
  end
  return prof
end

-- ------------------------------------------------------------------ writing
local function fmt(x)
  if x == floor(x) and abs(x) < 1e9 then return string.format('%d', x) end
  return string.format('%.5g', x)
end

-- The Collada text of a simplified model: one geometry per material (only those still used), vertices shared per
-- (position, corner attributes). Materials, effects and images are copied from the LOD 0 file (`ix`), names kept.
function M.write(mdl, res, ix)
  local geoms, nodes = {}, {}
  local mats, effs, imgs = {}, {}, {}
  for _, id in ipairs(ix.materialsList or {}) do mats[#mats + 1] = ix.materials[id] end
  for _, id in ipairs(ix.effectsList or {}) do effs[#effs + 1] = ix.effects[id] end
  for _, id in ipairs(ix.imagesList or {}) do imgs[#imgs + 1] = ix.images[id] end
  local X, Y, Z, tv = res.X, res.Y, res.Z, res.tv
  local byGroup = {}
  for t = 1, res.nt do
    if res.alive[t] then
      local g = byGroup[res.tg[t]]
      if not g then g = {}; byGroup[res.tg[t]] = g end
      g[#g + 1] = t
    end
  end
  local n = 0
  for gi, mat in ipairs(mdl.order) do
    local list = byGroup[gi]
    if list then
      local grp = mdl.groups[mat]
      local cn = grp.corners
      n = n + 1
      local id = 'l1_' .. n
      local vmap, nv = {}, 0
      local pos, nrm, uv0, uv1, col, idx = {}, {}, {}, {}, {}, {}
      for _, t in ipairs(list) do
        for k = 0, 2 do
          local v = tv[t * 3 - 2 + k]
          local q = (res.tq[t] + k) * 5
          local ni, t0, t1, c = cn[q + 2], cn[q + 3], cn[q + 4], cn[q + 5]
          local key = v .. ':' .. ni .. ':' .. t0 .. ':' .. t1 .. ':' .. c
          local o = vmap[key]
          if not o then
            o = nv
            nv = nv + 1
            vmap[key] = o
            pos[#pos + 1] = fmt(X[v]) .. ' ' .. fmt(Y[v]) .. ' ' .. fmt(Z[v])
            if ni > 0 then
              local b = (ni - 1) * 3
              nrm[#nrm + 1] = fmt(mdl.N[b + 1]) .. ' ' .. fmt(mdl.N[b + 2]) .. ' ' .. fmt(mdl.N[b + 3])
            else
              nrm[#nrm + 1] = '0 0 1'
            end
            local u, w = 0, 0
            if t0 > 0 then u, w = mdl.T0[(t0 - 1) * 2 + 1], mdl.T0[(t0 - 1) * 2 + 2] end
            uv0[#uv0 + 1] = fmt(u) .. ' ' .. fmt(w)
            if grp.hasT1 then
              if t1 > 0 then u, w = mdl.T1[(t1 - 1) * 2 + 1], mdl.T1[(t1 - 1) * 2 + 2] end
              uv1[#uv1 + 1] = fmt(u) .. ' ' .. fmt(w)
            end
            if grp.hasC then
              if c > 0 then
                local b = (c - 1) * 4
                col[#col + 1] = fmt(mdl.C[b + 1]) .. ' ' .. fmt(mdl.C[b + 2]) .. ' ' .. fmt(mdl.C[b + 3]) .. ' ' .. fmt(mdl.C[b + 4])
              else
                col[#col + 1] = '1 1 1 1'
              end
            end
          end
          idx[#idx + 1] = o
        end
      end
      local function source(sid, data, params)
        local p = {}
        for _, name in ipairs(params) do p[#p + 1] = '<param name="' .. name .. '" type="float"/>' end
        return string.format('<source id="%s"><float_array id="%s-a" count="%d">%s</float_array><technique_common>'
          .. '<accessor source="#%s-a" count="%d" stride="%d">%s</accessor></technique_common></source>',
          sid, sid, nv * #params, table.concat(data, ' '), sid, nv, #params, table.concat(p))
      end
      local parts = {
        string.format('<geometry id="%s" name="%s"><mesh>', id, id),
        source(id .. '-p', pos, { 'X', 'Y', 'Z' }),
        source(id .. '-n', nrm, { 'X', 'Y', 'Z' }),
        source(id .. '-t0', uv0, { 'S', 'T' }),
      }
      if grp.hasT1 then parts[#parts + 1] = source(id .. '-t1', uv1, { 'S', 'T' }) end
      if grp.hasC then parts[#parts + 1] = source(id .. '-c', col, { 'R', 'G', 'B', 'A' }) end
      parts[#parts + 1] = string.format('<vertices id="%s-v"><input semantic="POSITION" source="#%s-p"/></vertices>', id, id)
      local inputs = string.format('<input semantic="VERTEX" source="#%s-v" offset="0"/>'
        .. '<input semantic="NORMAL" source="#%s-n" offset="0"/><input semantic="TEXCOORD" source="#%s-t0" offset="0" set="0"/>',
        id, id, id)
      if grp.hasT1 then inputs = inputs .. string.format('<input semantic="TEXCOORD" source="#%s-t1" offset="0" set="1"/>', id) end
      if grp.hasC then inputs = inputs .. string.format('<input semantic="COLOR" source="#%s-c" offset="0" set="0"/>', id) end
      parts[#parts + 1] = string.format('<triangles material="m%d" count="%d">%s<p>%s</p></triangles></mesh></geometry>',
        n, #idx / 3, inputs, table.concat(idx, ' '))
      geoms[#geoms + 1] = table.concat(parts)
      nodes[#nodes + 1] = string.format('<node id="n%d" name="lod1_%d"><matrix sid="transform">1 0 0 0 0 1 0 0 0 0 1 0 0 0 0 1'
        .. '</matrix><instance_geometry url="#%s"><bind_material><technique_common><instance_material symbol="m%d" '
        .. 'target="#%s"/></technique_common></bind_material></instance_geometry></node>', n, n, id, n, mat)
    end
  end
  return table.concat({
    '<?xml version="1.0" encoding="utf-8"?>',
    '<COLLADA xmlns="http://www.collada.org/2005/11/COLLADASchema" version="1.4.1">',
    '<asset><contributor><authoring_tool>hwTraffic LOD 1: simplified on this PC from its LOD 0 model (installed game '
      .. 'files), not for redistribution</authoring_tool></contributor>',
    '<unit name="meter" meter="1"/><up_axis>Z_UP</up_axis></asset>',
    '<library_images>', table.concat(imgs, '\n'), '</library_images>',
    '<library_effects>', table.concat(effs, '\n'), '</library_effects>',
    '<library_materials>', table.concat(mats, '\n'), '</library_materials>',
    '<library_geometries>', table.concat(geoms, '\n'), '</library_geometries>',
    '<library_visual_scenes><visual_scene id="Scene" name="Scene">', table.concat(nodes, '\n'),
    '</visual_scene></library_visual_scenes>',
    '<scene><instance_visual_scene url="#Scene"/></scene>',
    '</COLLADA>',
  }, '\n')
end

-- All of it: LOD 0 Collada text -> LOD 1 Collada text, profile, stats { tris0, tris1, cell }.
function M.build(xml, target, tick)
  local mdl = M.load(xml, tick)
  local prof = M.profile(mdl)
  local sh = M.shell(mdl, tick) or mdl
  local res = M.simplify(sh, target, tick)
  local text = M.write(sh, res, mdl.ix)
  return text, prof, { tris0 = mdl.tris, shell = sh.tris, tris1 = res.tris, materials = #sh.order }
end

return M
