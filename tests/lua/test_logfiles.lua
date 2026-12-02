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

return S
