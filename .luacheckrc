-- luacheck config for the mod's Lua (BeamNG globals). Run: luacheck mod/lua tests/lua
std = 'luajit'
max_line_length = 150
ignore = { '212', '213', '611', '612', '613', '614' }   -- unused arguments / loop vars, whitespace
read_globals = {
  'be', 'map', 'scenetree', 'core_camera', 'core_environment', 'ui_imgui', 'debugDrawer', 'gameplay_traffic',
  'vec3', 'quat', 'quatFromDir', 'float3', 'ColorF', 'ColorI', 'String', 'Point2F', 'hptimer', 'log',
  'createObject', 'getObjectByID', 'getPlayerVehicle', 'jsonReadFile', 'jsonWriteFile', 'loadJsonMaterialsFile', 'FS',
  'setExtensionUnloadMode', 'RESET_PHYSICS', 'core_vehicles', 'ui_pause_actions',
  -- used by the dev test harness (mod_dev/, tools/harness)
  'extensions', 'shutdown', 'TorqueScriptLua',
  -- used by the feedback button (hwTraffic/feedback.lua)
  'core_levels', 'getMissionFilename', 'readFile', 'writeFile', 'core_vehicle_manager', 'openWebBrowser', 'beamng_version', 'beamng_versionb',
  -- vehicle Lua
  'obj', 'v', 'wheels', 'electrics', 'input', 'controller', 'powertrain', 'ai', 'physicsFPS', 'FILTER_DIRECT',
}
globals = { 'os' }
files['tests/lua'] = { globals = { 'T', 'HW_ROOT', 'vec3', 'quat', 'quatFromDir', 'float3', 'ColorF', 'ColorI', 'String',
  'Point2F', 'hptimer', 'log', 'jsonWriteFile', 'jsonReadFile', 'FS', 'loadJsonMaterialsFile', 'getObjectByID',
  'getPlayerVehicle', 'be', 'createObject', 'scenetree', 'debugDrawer', 'core_camera', 'core_environment', 'map',
  'gameplay_traffic', 'ui_imgui', 'RESET_PHYSICS', '__E', 'core_vehicles', 'ui_pause_actions', 'commands', 'createScreenshot',
  'readFile', 'writeFile', 'core_vehicle_manager', 'beamngEarth_settings' } }
