-- hwTraffic diag: the levelled logger, the structured event stream, and per-module timing with spike capture.
-- The engine side injects the clock and the file writer (M.clock, M.writeLine), so this runs offline too.
local M = {}

M.clock = os.clock                 -- seconds; main.lua swaps in os.clockhp
M.writeLine = nil                  -- function(stream, line): appends a line to a file (set by main.lua)
M.onError = nil                    -- function(mod, msg) for each E line (main.lua: stats.error)
M.LEVELS = { E = 1, W = 2, I = 3, T = 4 }
M.level = { default = 3 }          -- per module: max level kept
M.RING = 2000
M.SPIKE_MS = 25
M.SPIKE_HISTORY = 30

local ring, ringN = {}, 0
local events, eventsN = {}, 0
M.ring, M.events = ring, events

local function enc(v)
  local t = type(v)
  if t == 'number' then
    if v ~= v or v == math.huge or v == -math.huge then return 'null' end
    if v == math.floor(v) and math.abs(v) < 1e15 then return string.format('%d', v) end
    -- '%.8g': cm at heights and s up to 100 km. '%.4g' (before 0.7.3) wrote z ~ 100 m in 0.1 m steps and s ~ 7 km in
    -- 1 m steps, so logged cars seemed to jump (harness gate run 2026-12-02)
    return string.format('%.8g', v)
  elseif t == 'string' then return string.format('%q', v):gsub('\\\n', '\\n')
  elseif t == 'boolean' then return tostring(v)
  elseif t == 'table' then
    local parts, isArr = {}, #v > 0
    if isArr then
      for i = 1, #v do parts[i] = enc(v[i]) end
      return '[' .. table.concat(parts, ',') .. ']'
    end
    local keys = {}
    for k in pairs(v) do keys[#keys + 1] = tostring(k) end
    table.sort(keys)
    for _, k in ipairs(keys) do parts[#parts + 1] = string.format('%q', k) .. ':' .. enc(v[k] == nil and v[tonumber(k)] or v[k]) end
    return '{' .. table.concat(parts, ',') .. '}'
  end
  return 'null'
end
M.json = enc

function M.log(lvl, mod, msg, ...)
  local keep = M.level[mod] or M.level.default
  if (M.LEVELS[lvl] or 3) > keep then return end
  if select('#', ...) > 0 then msg = string.format(msg, ...) end
  ringN = ringN + 1
  ring[(ringN - 1) % M.RING + 1] = { t = M.clock(), lvl = lvl, mod = mod, msg = msg }
  if M.writeLine then M.writeLine('log', string.format('{"t":%.3f,"lvl":"%s","mod":"%s","msg":%s}', M.clock(), lvl, mod, enc(msg))) end
  if M.echo then M.echo(lvl, 'hwTraffic.' .. mod, msg) end
  if lvl == 'E' and M.onError then pcall(M.onError, mod, msg) end   -- (stats.lua: anonymous error counts, opt-in)
end

-- Structured event: kind is 'tier', 'swap', 'route', 'fallback', 'cap', 'auto', 'overlap', 'scenario', ...
function M.event(kind, data)
  data = data or {}
  data.kind, data.t = kind, data.t or M.clock()
  eventsN = eventsN + 1
  events[(eventsN - 1) % M.RING + 1] = data
  if M.writeLine then M.writeLine('events', enc(data)) end
  if M.onEvent then M.onEvent(data) end
end

-- Recent ring entries, newest last.
function M.recent(buf, total, n)
  local out = {}
  for i = math.max(1, total - n + 1), total do out[#out + 1] = buf[(i - 1) % M.RING + 1] end
  return out
end
function M.recentLog(n) return M.recent(ring, ringN, n) end
function M.recentEvents(n) return M.recent(events, eventsN, n) end
function M.counts() return ringN, eventsN end

-- ---------------------------------------------------------------- timing
-- M.timers[name] = { budget, last, sum1, n1, max1, avg1, maxW1, sum10, n10, avg10, max10 }
M.timers = {}
M.frame = { ms = 0, n = 0, history = {}, spikes = {} }
local started = {}

function M.budget(name, ms) local t = M.timers[name] or {}; t.budget = ms; M.timers[name] = t end

function M.begin(name) started[name] = M.clock() end
function M.stop(name)
  local t0 = started[name]
  if not t0 then return 0 end
  local ms = (M.clock() - t0) * 1000
  local t = M.timers[name]
  if not t then t = {}; M.timers[name] = t end
  t.last = (t.thisFrame or 0) + ms
  t.thisFrame = t.last
  return ms
end

-- Wrap a function call in a timer; errors are logged, never thrown into the game.
function M.run(name, fn, ...)
  M.begin(name)
  local ok, err = pcall(fn, ...)
  M.stop(name)
  if not ok then
    local t = M.timers[name]
    t.errors = (t.errors or 0) + 1
    if (t.errors or 0) <= 20 or t.errors % 500 == 0 then M.log('E', name, 'error: %s', tostring(err)) end
  end
  return ok
end

local acc1, acc10 = 0, 0
-- Called once per frame by main.lua with the whole frame's wall time (ms).
function M.endFrame(frameMs, dt)
  local f = M.frame
  f.ms, f.n = frameMs, f.n + 1
  local snap = {}
  local ours = 0
  for name, t in pairs(M.timers) do
    local ms = t.thisFrame or 0
    t.thisFrame = 0
    t.s1, t.n1 = (t.s1 or 0) + ms, (t.n1 or 0) + 1
    t.mx1 = math.max(t.mx1 or 0, ms)
    t.s10, t.n10 = (t.s10 or 0) + ms, (t.n10 or 0) + 1
    t.mx10 = math.max(t.mx10 or 0, ms)
    snap[name] = ms
    if name ~= 'debug' then ours = ours + ms end
  end
  f.ours = ours
  local h = f.history
  h[#h + 1] = { frameMs = frameMs, mods = snap }
  if #h > M.SPIKE_HISTORY + 1 then table.remove(h, 1) end
  if frameMs > M.SPIKE_MS and #f.spikes < 50 then
    local copy = {}
    for i = 1, #h do copy[i] = h[i] end
    f.spikes[#f.spikes + 1] = { t = M.clock(), frameMs = frameMs, frames = copy }
    M.event('spike', { frameMs = frameMs, ours = ours })
  end
  acc1, acc10 = acc1 + (dt or 0), acc10 + (dt or 0)
  if acc1 >= 1 then
    for _, t in pairs(M.timers) do
      t.avg1, t.max1 = (t.s1 or 0) / math.max(1, t.n1 or 1), t.mx1 or 0
      t.s1, t.n1, t.mx1 = 0, 0, 0
    end
    acc1 = 0
  end
  if acc10 >= 10 then
    for _, t in pairs(M.timers) do
      t.avg10, t.max10 = (t.s10 or 0) / math.max(1, t.n10 or 1), t.mx10 or 0
      t.s10, t.n10, t.mx10 = 0, 0, 0
    end
    acc10 = 0
  end
end

function M.reset()
  for k in pairs(M.timers) do M.timers[k] = nil end
  M.frame = { ms = 0, n = 0, history = {}, spikes = {} }
end

return M
