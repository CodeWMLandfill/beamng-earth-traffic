-- hwTraffic stats: anonymous, opt-in usage stats for Earth Traffic (2026-12-04, docs/PRIVACY.md). They say how many
-- people play, and where they drive on roads whose traffic data is weak, so the next data pack goes where it is needed.
-- Nothing is sent until the player says Yes (asked once, a few seconds into the first drive by welcome.lua; the ESC
-- menu's Traffic tab can change it); No or closing the question sends nothing ever. Sent through the helper
-- (helper.lua) to the stats server, which Earth Traffic shares with Earth Rally. Every message is also written
-- word for word to settings/hwTraffic/logs/stats_sent.jsonl.
--
-- What is sent, with Yes:
--   install_seen  once a session: a random install number (kept on this PC, deleted by No), the versions, the day.
--                 Sent alone, never with the session number, so players are counted but not followed.
--   session_start a random session number (new each game start), the versions, the day
--   drive         minutes driven on highways in a region (ISO 3166-2 such as US-UT, from BeamNG.Earth's place name;
--                 never a position) and how good the traffic data was there: real | nearby | model | none
--   error         a short code, the mod's module and up to 200 letters of the error, cleaned (scrub.lua)
local scrub = require('hwTraffic/scrub')

local M = {}

M.FILE = 'privacy.json'
M.QUEUE_FILE = 'stats_queue.json'
M.FLUSH_S = 600                -- drive minutes sent every 10 minutes (and at the end of a session)
M.SEND_S = 30                  -- the queue offered to the helper this often
M.MAX_QUEUE = 500
M.MIN_SPEED_MS = 3             -- driving, not parked
M.NO_DATA_SPEED_MS = 19.4      -- 70 km/h off our corridors on a BeamNG.Earth map: most likely a highway with no data
M.PLACE_S = 15                 -- the region asked of BeamNG.Earth this often
M.ERRORS_PER_SESSION = 20

-- usdata's resolution of the data under the player -> the grade the dashboard shows
M.GRADE = { detector = 'real', aadt = 'real', transfer = 'nearby', model = 'model', default = 'model' }

local world, helper                  -- injected (init)
local P = nil                        -- privacy.json: { stats = true | false | nil, install, helperPrompt }
local queue = {}
local buckets = {}                   -- 'region|grade' -> seconds not sent yet
local session = nil
local clock, flushAt, sendAt, placeAt = 0, 0, 0, -1e9
local region = nil
local sending = false
local errorsSent, errorSeen = 0, {}
local why = {}                       -- seconds this session by what counted them or not (logged at the end, never sent)
M.versions = { mod = '?', game = '?', earth = nil }

local function today() return os.date('!%Y-%m-%d') end

local function save()
  if world then world.writeJson(world.userPath(M.FILE), P) end
end

local function saveQueue()
  if world then world.writeJson(world.userPath(M.QUEUE_FILE), { events = queue }) end
end

local function push(e)
  if P.stats ~= true then return end
  e.mod, e.game, e.earth, e.day = M.versions.mod, M.versions.game, M.versions.earth, today()
  queue[#queue + 1] = e
  while #queue > M.MAX_QUEUE do table.remove(queue, 1) end
  saveQueue()
end

function M.init(w, h)
  world, helper = w, h
  P = (world and world.readJson(world.userPath(M.FILE))) or {}
  if type(P) ~= 'table' then P = {} end
  local q = world and world.readJson(world.userPath(M.QUEUE_FILE))
  queue = (type(q) == 'table' and type(q.events) == 'table' and P.stats == true) and q.events or {}
  buckets, region, errorsSent, errorSeen, why = {}, nil, 0, {}, {}
  session = nil
  if P.stats == true then M.startSession() end
end

function M.startSession()
  session = scrub.hex32()
  if type(P.install) ~= 'string' or not P.install:match('^%x+$') or #P.install ~= 32 then
    P.install = scrub.hex32(); save()
  end
  push({ event = 'install_seen', install = P.install })
  push({ event = 'session_start', session = session })
end

-- nil (not asked yet) | true | false
function M.consent() return P and P.stats end

function M.setConsent(on)
  P = P or {}
  if on then
    local was = P.stats
    P.stats = true
    save()
    if was ~= true then M.startSession() end
  else
    P.stats, P.install = false, nil
    queue, buckets, session = {}, {}, nil
    save(); saveQueue()
  end
end

-- the Earth helper prompt's "Never" (helperinstall.lua)
function M.helperPrompt() return P and P.helperPrompt end
function M.setHelperPrompt(v) P = P or {}; P.helperPrompt = v; save() end

-- ------------------------------------------------------------------ driving
-- Called each frame with the real frame time and what the player is doing:
--   info = { onCorridor, speed (m/s), res (usdata resolution under the player, or nil), earth (a BeamNG.Earth map) }
function M.update(dt, info)
  clock = clock + (dt or 0)
  if not P or P.stats ~= true then return end
  info = info or {}
  if world and clock - placeAt >= M.PLACE_S then
    placeAt = clock
    local api = world.earth()
    if api and api.place then
      local ok, pl = pcall(api.place)
      region = ok and scrub.region(pl) or region
    end
  end
  local grade = nil
  if (info.speed or 0) >= M.MIN_SPEED_MS and region then
    if info.onCorridor then grade = M.GRADE[info.res or 'default'] or 'model'
    elseif info.earth and (info.speed or 0) >= M.NO_DATA_SPEED_MS then grade = 'none' end
  end
  if grade then
    local k = region .. '|' .. grade
    buckets[k] = (buckets[k] or 0) + (dt or 0)
  end
  local w = grade and 'counted' or ((info.speed or 0) < M.MIN_SPEED_MS and 'stopped') or (not region and 'noRegion')
    or 'offCorridor'
  why[w] = (why[w] or 0) + (dt or 0)
  if clock - flushAt >= M.FLUSH_S then M.flush() end
  if clock - sendAt >= M.SEND_S then sendAt = clock; M.send() end
end

-- The driving so far as drive events (whole minutes; the rest stays for next time). final: the session is ending,
-- so a last half minute or more counts as a minute.
function M.flush(final)
  flushAt = clock
  if not P or P.stats ~= true or not session then return end
  for k, sec in pairs(buckets) do
    local m = math.floor(sec / 60 + (final and 0.5 or 0))
    if m >= 1 then
      local r, g = k:match('^(.-)|(.+)$')
      push({ event = 'drive', session = session, region = r, grade = g, minutes = math.min(m, 1440) })
      buckets[k] = final and 0 or (sec - m * 60)
    end
  end
end

-- ------------------------------------------------------------------ errors
-- From diag.log at level E (main.lua sets diag.onError): one event per code a session, at most ERRORS_PER_SESSION.
function M.error(module, msg)
  if not P or P.stats ~= true or not session or errorsSent >= M.ERRORS_PER_SESSION then return end
  local text = scrub.clean(tostring(msg or ''), os.getenv and (os.getenv('USERNAME') or os.getenv('USER')) or nil)
  local code = tostring(module or '?') .. ':' .. text:gsub('%d+', '#'):gsub('[^%w#_:%.]+', '_'):sub(1, 40)
  if errorSeen[code] then return end
  errorSeen[code] = true
  errorsSent = errorsSent + 1
  push({ event = 'error', session = session, code = code:sub(1, 80), module = tostring(module or '?'):sub(1, 40),
    message = text:sub(1, 200) })
end

-- ------------------------------------------------------------------ sending
function M.send()
  if sending or #queue == 0 or not helper or not helper.connected() then return end
  local batch = {}
  for i = 1, math.min(50, #queue) do batch[i] = queue[i] end
  sending = true
  helper.request('stats', { events = batch }, function(r)
    sending = false
    if r.ok then
      -- (the helper took them: it sends them, or keeps them until the server answers)
      for _ = 1, #batch do table.remove(queue, 1) end
      saveQueue()
      if world then
        local enc = rawget(_G, 'jsonEncode')
        for _, e in ipairs(batch) do pcall(world.appendLine, 'stats_sent', enc and enc(e) or tostring(e.event)) end
      end
    elseif r.status and r.status >= 400 and r.status < 500 then
      for _ = 1, #batch do table.remove(queue, 1) end    -- (refused as bad: never sent again)
      saveQueue()
    end
  end)
end

-- The session is ending (the mod unloading, the level closing): the driving so far queued and offered once more.
function M.finish()
  M.flush(true)
  M.send()
end

function M.state()
  local secs = {}
  for k, v in pairs(why) do secs[k] = math.floor(v + 0.5) end
  return { consent = P and P.stats, queued = #queue, region = region, session = session ~= nil, seconds = secs,
    sending = sending }
end

return M
