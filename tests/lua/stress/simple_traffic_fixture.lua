-- The game's simplified traffic vehicle (simple_traffic) on the fake engine, so LOD 0 (nearmodels) is drawn. Copied from
-- tests/lua/test_near.lua (z_lod0_runs_on_fake_engine).
-- ------------------------------------------------------------------ a tiny Collada file like the game's
local function geom(id)
  return string.format('<geometry id="%s-mesh" name="%s"><mesh><source id="%s-pos">'
    .. '<float_array id="%s-arr" count="9">0 0 0 1 0 0 0 1 0</float_array></source>\n'
    .. '<vertices id="%s-v"><input semantic="POSITION" source="#%s-pos"/></vertices>'
    .. '<triangles material="paint" count="1"><input semantic="VERTEX" source="#%s-v" offset="0"/><p>0 1 2</p></triangles>'
    .. '</mesh></geometry>', id, id, id, id, id, id, id)
end
local function node(name, transform)
  return string.format('<node id="%s" name="%s" type="NODE">%s<instance_geometry url="#%s-mesh" name="%s"><bind_material><technique_common>'
    .. '<instance_material symbol="paint" target="#traffic_paint-material"/></technique_common></bind_material></instance_geometry></node>',
    name, name, transform or '<matrix sid="transform">1 0 0 0 0 1 0 0 0 0 1 0 0 0 0 1</matrix>', name, name)
end
local CM = '<matrix sid="transform">0.01 0 0 0 0 0.01 0 0 0 0 0.01 0 0 0 0 1</matrix>'
local function dae(nodes)
  local g, n = {}, {}
  for _, x in ipairs(nodes) do g[#g + 1] = geom(x[1]); n[#n + 1] = node(x[1], x[2]) end
  return table.concat({
    '<?xml version="1.0" encoding="utf-8"?><COLLADA xmlns="http://www.collada.org/2005/11/COLLADASchema" version="1.4.1">',
    '<asset><unit name="meter" meter="1"/><up_axis>Z_UP</up_axis></asset>',
    '<library_effects><effect id="traffic_paint-effect"><profile_COMMON/></effect></library_effects>',
    '<library_materials><material id="traffic_paint-material" name="traffic_paint">'
      .. '<instance_effect url="#traffic_paint-effect"/></material></library_materials>',
    '<library_geometries>', table.concat(g, '\n'), '</library_geometries>',
    '<library_visual_scenes><visual_scene id="Scene" name="Scene">', table.concat(n, '\n'), '</visual_scene></library_visual_scenes>',
    '<scene><instance_visual_scene url="#Scene"/></scene></COLLADA>' }, '\n')
end
-- every body file holds all optional parts side by side, as the game's do
local function bodyDae(b)
  local p = 'traffic_' .. b .. '_'
  return dae({ { p .. 'body' }, { p .. 'bumper_F' }, { p .. 'bumper_F_alt' }, { p .. 'glass' }, { p .. 'glass_dmg' },
    { p .. 'tires_01a', CM }, { p .. 'wheels_01a' }, { p .. 'wheels_02a' }, { p .. 'hubcaps_01a' } })
end

-- a config's vehicle data, shaped like core_vehicle_manager's vdata (flexbodies, props, nodes)
local function vdataOf(b)
  local p = 'traffic_' .. b .. '_'
  local nodes, fl, props = {}, {}, {}
  local corners = { { 'FL', 0.8, -1.4 }, { 'FR', -0.8, -1.4 }, { 'RL', 0.8, 1.4 }, { 'RR', -0.8, 1.4 } }
  for i, c in ipairs(corners) do
    nodes[i - 1] = { name = 'hub_' .. c[1], pos = { x = c[2], y = c[3], z = 0.3 } }
    fl[#fl + 1] = { mesh = p .. 'tires_01a', pos = { x = c[2], y = c[3], z = 0.3 }, rot = { x = 0, y = 0, z = c[2] < 0 and 180 or 0 },
      scale = { x = 1, y = 1, z = 1 } }
    props[#props + 1] = { mesh = p .. 'wheels_01a', idRef = i - 1 }
    props[#props + 1] = { mesh = 'traffic_common_disc', idRef = i - 1 }
  end
  fl[#fl + 1] = { mesh = p .. 'body' }
  fl[#fl + 1] = { mesh = p .. 'bumper_F' }
  fl[#fl + 1] = { mesh = p .. 'glass' }
  fl[#fl + 1] = { mesh = p .. 'glass_dmg' }
  props[#props + 1] = { mesh = p .. 'headlight_glow', idRef = 0 }
  return { flexbodies = fl, props = props, nodes = nodes }
end

return function(E, config)
  config.t.loadShapesAnytime = true
  local dir = '/vehicles/simple_traffic/'
  local bodies = { pessima = 'Sedan', bastion = 'Sedan', fullsize_body = 'Sedan', covet_body = 'Hatchback', roamer = 'SUV',
    pickup_single = 'Pickup', pickup_crew = 'Pickup', van = 'Van', lansdale = 'Minivan', etk800_wagon = 'Wagon' }
  local half = { Sedan = { 0.92, 2.35, 0.72 }, Hatchback = { 0.84, 2.0, 0.73 }, SUV = { 0.95, 2.4, 0.92 },
    Pickup = { 1.0, 2.8, 0.94 }, Van = { 1.0, 2.68, 1.04 }, Minivan = { 0.96, 2.52, 0.87 }, Wagon = { 0.91, 2.42, 0.73 } }
  local configs, cfgBody = {}, {}
  for b, style in pairs(bodies) do
    for _, sfx in ipairs({ '_a', '_b', '_a_parked' }) do
      local name = b .. sfx
      E.files[dir .. name .. '.pc'] = { parts = { simple_traffic_model = 'simple_traffic_' .. b } }
      configs[name] = { style = style, half = half[style] }
      cfgBody[name] = b
    end
    E.files[dir .. 'traffic_' .. b .. '.dae'] = bodyDae(b)
  end
  E.files[dir .. 'traffic_common.dae'] = dae({ { 'traffic_common_disc' }, { 'traffic_common_caliper' } })
  E.models.simple_traffic = { style = 'Sedan', half = { 0.92, 2.35, 0.72 }, configs = configs }
  E.vdataFor = function(v)
    local cfg = v.partConfig and v.partConfig:match('([^/]+)%.pc$')
    return cfg and vdataOf(cfgBody[cfg]) or nil
  end
end
