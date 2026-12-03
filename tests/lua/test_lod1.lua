-- 0.9 LOD 1 from LOD 0 (Aidan, 2026-12-03: "model a new suite of LOD 1+ cars based on the LOD 0 models. The overall
-- shape is most important, so they can seamlessly change. Also please introduce fades between changes"):
-- meshlod.lua (shell + edge collapse) on a synthetic car, fade.lua's alpha window, the daetrim fix it needed.
local S = {}

-- ------------------------------------------------------------------ a synthetic LOD 0 file
-- An outer body box (paint), split into n x n quads per face, with an engine block inside it that nobody can see,
-- a glass pane on the roof and a material strip (trim) round its middle.
local function boxTris(x0, y0, z0, x1, y1, z1, n, out, matOf)
  -- six faces, outward winding; out[mat] = { positions ... } 9 numbers per triangle
  local function quad(mat, a, b, c, d)
    local t = out[mat] or {}
    out[mat] = t
    for _, p in ipairs({ a, b, c, a, c, d }) do t[#t + 1] = p[1]; t[#t + 1] = p[2]; t[#t + 1] = p[3] end
  end
  local function face(o, u, v, mat)
    for i = 0, n - 1 do
      for j = 0, n - 1 do
        local function P(a, b) return { o[1] + u[1] * a + v[1] * b, o[2] + u[2] * a + v[2] * b, o[3] + u[3] * a + v[3] * b } end
        local a, b = i / n, j / n
        local a2, b2 = (i + 1) / n, (j + 1) / n
        local p1, p2, p3, p4 = P(a, b), P(a2, b), P(a2, b2), P(a, b2)
        local cz = (p1[3] + p3[3]) / 2
        quad(matOf and matOf(cz) or mat, p1, p2, p3, p4)
      end
    end
  end
  local dx, dy, dz = x1 - x0, y1 - y0, z1 - z0
  face({ x0, y0, z0 }, { 0, dy, 0 }, { dx, 0, 0 }, 'paint')          -- bottom (-z)
  face({ x0, y0, z1 }, { dx, 0, 0 }, { 0, dy, 0 }, 'paint')          -- top (+z)
  face({ x0, y0, z0 }, { dx, 0, 0 }, { 0, 0, dz }, 'paint')          -- -y
  face({ x0, y1, z0 }, { 0, 0, dz }, { dx, 0, 0 }, 'paint')          -- +y
  face({ x0, y0, z0 }, { 0, 0, dz }, { 0, dy, 0 }, 'paint')          -- -x
  face({ x1, y0, z0 }, { 0, dy, 0 }, { 0, 0, dz }, 'paint')          -- +x
end

local function geometry(id, mat, P)
  local n = #P / 3
  local pos, nrm, uv, idx = {}, {}, {}, {}
  for i = 1, #P do pos[i] = string.format('%.4f', P[i]) end
  for t = 0, n / 3 - 1 do
    local b = t * 9
    local ux, uy, uz = P[b + 4] - P[b + 1], P[b + 5] - P[b + 2], P[b + 6] - P[b + 3]
    local wx, wy, wz = P[b + 7] - P[b + 1], P[b + 8] - P[b + 2], P[b + 9] - P[b + 3]
    local nx, ny, nz = uy * wz - uz * wy, uz * wx - ux * wz, ux * wy - uy * wx
    local l = math.sqrt(nx * nx + ny * ny + nz * nz)
    for _ = 1, 3 do nrm[#nrm + 1] = string.format('%.4f %.4f %.4f', nx / l, ny / l, nz / l) end
  end
  for i = 0, n - 1 do uv[#uv + 1] = string.format('%.3f %.3f', (i % 7) / 7, (i % 5) / 5); idx[#idx + 1] = i .. ' ' .. i .. ' ' .. i end
  return string.format('<geometry id="%s" name="%s"><mesh>'
    .. '<source id="%s-p"><float_array id="%s-pa" count="%d">%s</float_array>'
    .. '<technique_common><accessor source="#%s-pa" count="%d" stride="3"/></technique_common></source>'
    .. '<source id="%s-n"><float_array id="%s-na" count="%d">%s</float_array>'
    .. '<technique_common><accessor source="#%s-na" count="%d" stride="3"/></technique_common></source>'
    .. '<source id="%s-t"><float_array id="%s-ta" count="%d">%s</float_array>'
    .. '<technique_common><accessor source="#%s-ta" count="%d" stride="2"/></technique_common></source>'
    .. '<vertices id="%s-v"><input semantic="POSITION" source="#%s-p"/></vertices>'
    .. '<triangles material="%s" count="%d"><input semantic="VERTEX" source="#%s-v" offset="0"/>'
    .. '<input semantic="NORMAL" source="#%s-n" offset="1"/><input semantic="TEXCOORD" source="#%s-t" offset="2" set="0"/>'
    .. '<p>%s</p></triangles></mesh></geometry>',
    id, id, id, id, #P, table.concat(pos, ' '), id, n, id, id, n * 3, table.concat(nrm, ' '), id, n, id, id, n * 2,
    table.concat(uv, ' '), id, n, id, id, mat .. '-sym', n / 3, id, id, id, table.concat(idx, ' '))
end

-- the car: 4.4 x 1.8 x 1.3 m, forward -Y, ground at z 0.2
local CAR = { x0 = -0.9, x1 = 0.9, y0 = -2.2, y1 = 2.2, z0 = 0.2, z1 = 1.5 }
local function carDae()
  local mats = {}
  -- body: the strip between 0.8 and 0.9 m is trim
  boxTris(CAR.x0, CAR.y0, CAR.z0, CAR.x1, CAR.y1, CAR.z1, 14, mats, function(z)
    if z > 0.8 and z < 0.9 then return 'trim' end
    return nil
  end)
  -- the engine: inside the body, nobody sees it
  local engine = {}
  boxTris(-0.4, -1.9, 0.4, 0.4, -1.2, 1.0, 6, engine)
  mats.engine = engine.paint
  -- glass: a pane just above the roof
  mats.glass = { -0.6, -0.5, 1.505, 0.6, -0.5, 1.505, 0.6, 0.8, 1.505, -0.6, -0.5, 1.505, 0.6, 0.8, 1.505, -0.6, 0.8, 1.505 }
  local names = { paint = 'traffic_paint', trim = 'traffic_main', engine = 'traffic_engine', glass = 'traffic_glass' }
  local geoms, nodes, matl, effs = {}, {}, {}, {}
  local n = 0
  for key, P in pairs(mats) do
    n = n + 1
    local name = names[key]
    geoms[#geoms + 1] = geometry('g' .. n, name, P)
    nodes[#nodes + 1] = string.format('<node id="n%d" name="part_%d"><matrix sid="transform">1 0 0 0 0 1 0 0 0 0 1 0 0 0 0 1</matrix>'
      .. '<instance_geometry url="#g%d"><bind_material><technique_common><instance_material symbol="%s-sym" target="#%s-material"/>'
      .. '</technique_common></bind_material></instance_geometry></node>', n, n, n, name, name)
    matl[#matl + 1] = string.format('<material id="%s-material" name="%s"><instance_effect url="#%s-effect"/></material>', name, name, name)
    effs[#effs + 1] = string.format('<effect id="%s-effect"><profile_COMMON/></effect>', name)
  end
  return table.concat({ '<?xml version="1.0" encoding="utf-8"?><COLLADA xmlns="http://www.collada.org/2005/11/COLLADASchema" version="1.4.1">',
    '<asset><unit name="meter" meter="1"/><up_axis>Z_UP</up_axis></asset>',
    '<library_effects>', table.concat(effs), '</library_effects>',
    '<library_materials>', table.concat(matl), '</library_materials>',
    '<library_geometries>', table.concat(geoms, '\n'), '</library_geometries>',
    '<library_visual_scenes><visual_scene id="Scene" name="Scene">', table.concat(nodes), '</visual_scene></library_visual_scenes>',
    '<scene><instance_visual_scene url="#Scene"/></scene></COLLADA>' }, '\n')
end

-- ------------------------------------------------------------------ tests
function S.daetrim_reads_nodes_closed_right_after_their_geometry()
  -- our own LOD 0 files write "</instance_geometry></node>" with nothing between: 0.8 skipped the "<" of "</node>",
  -- so every following node nested in the one before and the matrices multiplied up
  local daetrim = require('hwTraffic/daetrim')
  local xml = '<COLLADA><library_visual_scenes><visual_scene>'
    .. '<node name="a"><matrix>0.01 0 0 0 0 0.01 0 0 0 0 0.01 0 0 0 0 1</matrix><instance_geometry url="#ga"></instance_geometry></node>'
    .. '<node name="b"><matrix>0.01 0 0 0 0 0.01 0 0 0 0 0.01 0 0 0 0 1</matrix><instance_geometry url="#gb"></instance_geometry></node>'
    .. '</visual_scene></library_visual_scenes></COLLADA>'
  local ix = daetrim.index(xml)
  T.near(ix.nodes.a.m[1], 0.01, 1e-12, 'a keeps its own scale')
  T.near(ix.nodes.b.m[1], 0.01, 1e-12, 'b is not nested in a')
end

function S.lod1_keeps_the_outline_and_drops_the_hidden_parts()
  local meshlod = require('hwTraffic/meshlod')
  local daetrim = require('hwTraffic/daetrim')
  local xml = carDae()
  local ticks = 0
  local text, prof, st = meshlod.build(xml, 300, function() ticks = ticks + 1 end)
  T.ok(ticks > 0, 'the work is resumable (tick called)')
  T.ok(st.tris0 > 2000, 'the synthetic car is detailed: ' .. st.tris0)
  T.ok(st.tris1 <= 300 and st.tris1 >= 12, 'simplified to the budget: ' .. st.tris1)
  -- the result reads back as a Collada file with the game's material names
  local ix = daetrim.index(text)
  T.ok(#ix.nodeList >= 2, 'nodes: ' .. #ix.nodeList)
  T.ok(text:find('traffic_paint', 1, true) and text:find('traffic_glass', 1, true) and text:find('traffic_main', 1, true),
    'paint, glass and trim keep their materials')
  T.ok(not text:find('#traffic_engine-material', 1, true), 'the engine inside the body is gone')
  -- the outline: the box of the result matches the car's within a few cm
  local mdl = meshlod.load(text)
  local x0, y0, z0, x1, y1, z1 = math.huge, math.huge, math.huge, -math.huge, -math.huge, -math.huge
  for i = 0, #mdl.P / 3 - 1 do
    local x, y, z = mdl.P[i * 3 + 1], mdl.P[i * 3 + 2], mdl.P[i * 3 + 3]
    x0, x1, y0, y1, z0, z1 = math.min(x0, x), math.max(x1, x), math.min(y0, y), math.max(y1, y), math.min(z0, z), math.max(z1, z)
  end
  for _, c in ipairs({ { x0, CAR.x0 }, { x1, CAR.x1 }, { y0, CAR.y0 }, { y1, CAR.y1 }, { z0, CAR.z0 } }) do
    T.near(c[1], c[2], 0.01, 'outline kept')
  end
  T.near(z1, 1.505, 0.03, 'roof (glass on top) kept')
  -- the profile LOD 2 uses
  T.near(prof.len, 4.4, 0.02, 'profile length')
  T.near(prof.width, 1.8, 0.02, 'profile width')
  T.near(prof.height, 1.305, 0.02, 'profile height')
  T.near(prof.cx, 0, 0.02, 'profile centre x')
  T.near(prof.minZ, 0.2, 0.02, 'profile bottom')
end

-- run 20261203_042623_lod1: edge collapse cut mirror tips and the round tyre bottoms, so every LOD 1 came out up to
-- 23 cm narrower than its LOD 0. A sphere (all curve, the worst case) cut to 120 triangles keeps its box.
function S.simplify_keeps_the_box_on_a_round_shape()
  local meshlod = require('hwTraffic/meshlod')
  local P, cn = {}, {}
  local NU, NV, R = 32, 24, 0.9
  local function vid(i, j) return j * (NU + 1) + i + 1 end
  for j = 0, NV do
    local th = math.pi * j / NV
    for i = 0, NU do
      local ph = 2 * math.pi * (i % NU) / NU
      P[#P + 1], P[#P + 2], P[#P + 3] = R * math.sin(th) * math.cos(ph), R * math.sin(th) * math.sin(ph), R * math.cos(th)
    end
  end
  local function tri(a, b, c) for _, v in ipairs({ a, b, c }) do for _ = 1, 1 do cn[#cn + 1] = v; for _ = 1, 4 do cn[#cn + 1] = 1 end end end end
  for j = 0, NV - 1 do
    for i = 0, NU - 1 do
      tri(vid(i, j), vid(i, j + 1), vid(i + 1, j + 1)); tri(vid(i, j), vid(i + 1, j + 1), vid(i + 1, j))
    end
  end
  local mdl = { P = P, groups = { paint = { corners = cn } }, order = { 'paint' } }
  local res = meshlod.simplify(mdl, 120)
  T.ok(res.tris <= 130, 'simplified: ' .. res.tris)
  for a = 1, 3 do T.ok(res.fit[a] < 0.01, 'box kept by the collapses themselves (axis ' .. a .. '): ' .. res.fit[a]) end
  local lo, hi = { 1e9, 1e9, 1e9 }, { -1e9, -1e9, -1e9 }
  local axes = { res.X, res.Y, res.Z }
  for t = 1, res.nt do
    if res.alive[t] then
      for k = 0, 2 do
        local v = res.tv[t * 3 - 2 + k]
        for a = 1, 3 do lo[a] = math.min(lo[a], axes[a][v]); hi[a] = math.max(hi[a], axes[a][v]) end
      end
    end
  end
  for a = 1, 3 do
    T.near(lo[a], -R, 0.001, 'min ' .. a); T.near(hi[a], R, 0.001, 'max ' .. a)
  end
end

function S.shell_corners_lie_on_the_model()
  local meshlod = require('hwTraffic/meshlod')
  local mdl = meshlod.load(carDae())
  local sh = meshlod.shell(mdl)
  T.ok(sh and sh.tris > 0, 'a shell')
  -- every shell vertex sits on the outer box surface (or the glass), never inside on the engine
  local off = 0
  for i = 0, #sh.P / 3 - 1 do
    local x, y, z = sh.P[i * 3 + 1], sh.P[i * 3 + 2], sh.P[i * 3 + 3]
    local d = math.min(math.abs(x - CAR.x0), math.abs(x - CAR.x1), math.abs(y - CAR.y0), math.abs(y - CAR.y1),
      math.abs(z - CAR.z0), math.abs(z - CAR.z1), math.abs(z - 1.505))
    if d > 0.005 then off = off + 1 end
  end
  T.ok(off <= #sh.P / 3 * 0.02, 'shell vertices on the surface: ' .. off .. ' of ' .. #sh.P / 3 .. ' off')
end

function S.closest_point_on_triangle()
  local meshlod = require('hwTraffic/meshlod')
  local x, y, z, u, v, w = meshlod.closest(0.2, 0.2, 1, 0, 0, 0, 1, 0, 0, 0, 1, 0)
  T.near(x, 0.2, 1e-9); T.near(y, 0.2, 1e-9); T.near(z, 0, 1e-9)
  T.near(u + v + w, 1, 1e-9, 'barycentrics add up')
  x, y = meshlod.closest(2, 2, 0, 0, 0, 0, 1, 0, 0, 0, 1, 0)
  T.near(x, 0.5, 1e-9, 'beyond the long edge: onto it'); T.near(y, 0.5, 1e-9)
end

function S.fade_window_gives_the_alpha()
  local fade = require('hwTraffic/fade')
  for _, d in ipairs({ 0.5, 3, 40, 300 }) do
    for _, a in ipairs({ 0, 0.25, 0.5, 0.9 }) do
      local s, e = fade.window(a, d)
      T.ok(s and e and s > 0.1 and e > s, 'a window at d ' .. d .. ' a ' .. a)
      -- Torque: alpha = 1 - (d - start) / (end - start), not drawn at all from end on
      local got = d >= e and 0 or 1 - (d - s) / (e - s)
      T.near(got, a, 1e-6, 'alpha at d ' .. d)
    end
  end
  T.eq(fade.window(1, 50), nil, 'full alpha: no window')
end

function S.fade_steps_in_and_out()
  local fade = require('hwTraffic/fade')
  local config = require('hwTraffic/config')
  config.t.fadeMode, config.v.fade_s = 'auto', 0.5
  local it = fade.start({}, 1)
  T.eq(it.a, 0, 'starts invisible')
  local a = fade.step(it, 0.25)
  T.near(a, 0.5, 1e-9, 'half way')
  local _, done = fade.step(it, 0.3)
  T.ok(done and it.a == 1, 'in')
  fade.start(it, -1)
  fade.step(it, 0.1)
  T.near(it.a, 0.8, 1e-9, 'fading out from where it was')
  config.t.fadeMode = 'off'
  local it2 = fade.start({}, 1)
  T.eq(it2.a, 1, 'fades off: shown at once')
  config.t.fadeMode = 'auto'
end

return S
