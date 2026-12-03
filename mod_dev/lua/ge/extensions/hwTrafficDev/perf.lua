-- hwTrafficDev/perf: every-frame frame-time recorder for performance runs (tools/harness suites 'perf-*').
-- One JSON line per frame in runs/<run>/perf.jsonl, buffered and written once a second (one write call):
--   { k = 'pf', t, ms (engine frame time, dtReal), ours (our GE Lua ms, diag), m = { module = ms } (modules over
--     0.05 ms), near, pup, real, imp (drawn counts), ev = { kind, ... } (diag events this frame), ph (phase) }
-- plus { k = 'ph', t, name } at each phase start. The recorder's own cost is in every line (selfMs) so it can be
-- told apart. tele.lua samples cars at 10 Hz and misses short hitches; this keeps every frame.
local M = {}
local function clock() return (os.clockhp or os.clock)() end
local function L(name) return package.loaded['hwTraffic/' .. name] end
local function r3(x) return x and math.floor(x * 1000 + 0.5) / 1000 or nil end

M.on = false
M.file = nil
M.phase = nil
local buf, bufN, flushT, lastSelf = {}, 0, 0, 0
local evs = {}
local hooked
local lastFrameN = -1

local function enc(v) return require('hwTraffic/diag').json(v) end

-- per-module GE Lua allocation (KB of heap growth inside diag.run; a collection inside a module reads as 0)
M.allocKB = {}
local allocFrame = {}
local function hook()
  local diag = L('diag')
  if not diag or hooked == diag or diag.perfHooked then return end
  diag.perfHooked = true
  local run = diag.run
  diag.run = function(name, fn, ...)
    local k0 = collectgarbage('count')
    local ok = run(name, fn, ...)
    local d = collectgarbage('count') - k0
    if d > 0 then allocFrame[name] = (allocFrame[name] or 0) + d end
    return ok
  end
  local prev = diag.onEvent
  diag.onEvent = function(ev)
    if M.on and #evs < 20 then evs[#evs + 1] = ev.kind end
    if prev then prev(ev) end
  end
  hooked = diag
end

function M.start(path, openAny)
  M.stop()
  M.file = (openAny or io.open)(path, 'a')
  if not M.file then return { ok = false, err = 'cannot open ' .. tostring(path) } end
  M.on, buf, bufN, flushT = true, {}, 0, 0
  hooked = nil
  hook()
  return { ok = true, path = path }
end

function M.flush()
  if M.file and bufN > 0 then
    M.file:write(table.concat(buf, '\n', 1, bufN), '\n')
    M.file:flush()
  end
  buf, bufN = {}, 0
end

function M.stop()
  M.flush()
  if M.file then M.file:close() end
  M.file, M.on = nil, false
  return { ok = true }
end

function M.mark(name)
  M.phase = name
  if not M.on then return end
  bufN = bufN + 1
  buf[bufN] = enc({ k = 'ph', t = clock(), name = name })
end

function M.update(dtReal, S)
  if not M.on then return end
  local t0 = clock()
  hook()
  local diag = L('diag')
  local line = { k = 'pf', t = r3(t0), ms = r3((dtReal or 0) * 1000), ph = M.phase, selfMs = r3(lastSelf),
    kb = math.floor(collectgarbage('count')) }   -- GE Lua heap: allocation rate and collections between frames
  -- the mod off (or not updating) leaves diag's last frame in place: no module numbers for this frame then
  if diag and diag.frame.n ~= lastFrameN then
    lastFrameN = diag.frame.n
    line.ours = r3(diag.frame.ours)
    local h = diag.frame.history
    local last = h and h[#h]
    if last and last.mods then
      local m = {}
      for name, ms in pairs(last.mods) do if ms >= 0.05 then m[name] = r3(ms) end end
      line.m = m
    end
  end
  local nm, pp, imp = L('nearmodels'), L('puppets'), L('impostors')
  line.near = nm and nm.stats.shown or nil
  line.pup = pp and pp.stats and pp.stats.shown or nil
  line.imp = imp and imp.stats and imp.stats.drawn or nil
  local main = rawget(_G, 'hwTraffic_main')
  local S2 = S or (main and main.S)
  line.onC = S2 and S2.onCorridor and 1 or 0
  local nb = L('nearbuild')
  if nb and nb.busy and nb.busy() then line.build = 1 end
  local real = L('real')
  if real and real.pool then
    local b, act = 0, 0
    for _, e in ipairs(real.pool) do
      if e.state == 'bound' then b = b + 1 end
      -- every pool car running physics: bound + standby + arming + binding (parked ones are setActive(0))
      if e.state ~= 'parked' then act = act + 1 end
    end
    line.real, line.active = b, act
  end
  if #evs > 0 then line.ev = evs; evs = {} end
  if next(allocFrame) then
    local a = {}
    for k, v in pairs(allocFrame) do a[k] = math.floor(v * 10 + 0.5) / 10 end
    line.a = a
    allocFrame = {}
  end
  bufN = bufN + 1
  buf[bufN] = enc(line)
  flushT = flushT + (dtReal or 0)
  if flushT >= 1 then flushT = 0; M.flush() end
  lastSelf = (clock() - t0) * 1000
end

return M
