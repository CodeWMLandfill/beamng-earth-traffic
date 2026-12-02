-- luacheck: globals io
-- The mod's logs (settings/hwTraffic/logs/*.jsonl) under the game's Lua sandbox: io.open on a real path (C:\...) is
-- refused, the virtual path (/settings/...) works. Before 2026-12-02 the writer used only the real path, so in the
-- game the logs were never written.
local S = {}

function S.logs_go_through_the_virtual_path()
  require('engine_stub')
  local world = require('hwTraffic/world')
  local base = os.tmpname()
  os.remove(base)
  os.execute('mkdir "' .. base .. '"')
  os.execute('mkdir "' .. base .. '/settings"')
  os.execute('mkdir "' .. base .. '/settings/hwTraffic"')
  os.execute('mkdir "' .. base .. '/settings/hwTraffic/logs"')
  local realOpen = io.open
  local refused = 0
  -- the sandbox: real user-folder paths refused, virtual /settings/... mapped into the user folder
  io.open = function(p, m)
    if p:sub(1, 10) == '/settings/' then return realOpen(base .. p, m) end
    if p:find('hwtraffic_test_user', 1, true) then refused = refused + 1; return nil end
    return realOpen(p, m)
  end
  local ok, err = pcall(function()
    world.closeFiles()
    world.appendLine('log', '{"msg":"hello"}')
    world.flush()
    world.closeFiles()
  end)
  io.open = realOpen
  T.ok(ok, tostring(err))
  local f = realOpen(base .. '/settings/hwTraffic/logs/log.jsonl', 'r')
  T.ok(f, 'log written through the virtual path')
  T.eq(f:read('*l'), '{"msg":"hello"}', 'line written')
  f:close()
  T.eq(refused, 0, 'virtual path tried first')
  T.eq(world.api['logFile.log'], 'ok', 'reported in the Engine API checks')
end

-- Numbers in the logs keep cm: '%.4g' (before 0.7.3) wrote a height of 112.37 m as 112.4 and s 7123.45 m as 7123,
-- so a car climbing steadily looked like it jumped in steps.
function S.log_numbers_keep_centimetres()
  local diag = require('hwTraffic/diag')
  T.eq(diag.json(112.37), '112.37', 'height to the cm')
  T.eq(diag.json(-7123.45), '-7123.45', 's to the cm')
  T.eq(diag.json(38712.06), '38712.06', 's 38 km out to the cm')
  T.eq(diag.json(0.125), '0.125', 'small numbers unchanged')
  T.eq(diag.json(42), '42', 'integers unchanged')
end

return S
