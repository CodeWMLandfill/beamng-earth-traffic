-- Paint dump: one factory paint and one config's paints in full (depth 3), for simple_traffic and fullsize, so the
-- mod's paint reader (paints.lua) can be matched to the real field layout. Read-only. Returns a table.
local cv = rawget(_G, 'core_vehicles')
local function dump(x, depth)
  if type(x) ~= 'table' then return type(x) == 'userdata' and ('userdata ' .. tostring(x)) or x end
  if depth <= 0 then return '<table>' end
  local o, n = {}, 0
  for k, v in pairs(x) do
    n = n + 1
    if n > 40 then o['...'] = 'truncated'; break end
    o[tostring(k)] = dump(v, depth - 1)
  end
  return o
end
local function firstN(t, n)
  local o, i = {}, 0
  for k, v in pairs(t or {}) do i = i + 1; if i > n then break end; o[tostring(k)] = dump(v, 3) end
  return o
end
local out = {}
for _, name in ipairs({ 'simple_traffic', 'fullsize' }) do
  local r = {}
  pcall(function()
    local md = cv.getModel(name)
    local m = md.model
    r.paintsKeyType = (function() local k = next(m.paints or {}); return type(k) end)()
    r.paints = firstN(m.paints, 2)
    r.defaultPaint = dump(m.defaultPaint, 3)
    r.defaultPaintName1 = dump(m.defaultPaintName1, 2)
    r.multiPaintSetups = firstN(m.multiPaintSetups, 1)
    local cname, c = next(md.configs or {})
    r.configName = tostring(cname)
    if type(c) == 'table' then
      r.configPaintsKeyType = (function() local k = next(c.paints or {}); return type(k) end)()
      r.configPaints = firstN(c.paints, 2)
      r.configDefaultPaint = dump(c.defaultPaint, 3)
      r.configDefaultPaintName1 = dump(c.defaultPaintName1, 2)
    end
  end)
  out[name] = r
end
return out
