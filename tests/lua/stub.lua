-- Minimal engine stand-ins for offline tests (the pure modules only need these).
os.clockhp = os.clockhp or os.clock
log = log or function() end

T = {}
function T.eq(a, b, msg) if a ~= b then error((msg or 'eq') .. ': ' .. tostring(a) .. ' ~= ' .. tostring(b), 2) end end
function T.near(a, b, tol, msg)
  if math.abs(a - b) > tol then error(string.format('%s: %.4f not within %.4f of %.4f', msg or 'near', a, tol, b), 2) end
end
function T.ok(c, msg) if not c then error(msg or 'assertion failed', 2) end end

-- straight test corridor along +x: length m, lanes, ramps
function T.straightCorridor(length, lanes, ramps, extra)
  local corridor = require('hwTraffic/corridor')
  local spec = { id = 'test', points = { { 0, 0, 0 }, { length, 0, 0 } }, lanes = lanes, speed_kmh = 100, ramps = ramps or {} }
  for k, v in pairs(extra or {}) do spec[k] = v end
  return corridor.buildCarriageway(spec)
end

function T.readFile(p)
  local f = assert(io.open(p, 'r'))
  local s = f:read('*a')
  f:close()
  return s
end
