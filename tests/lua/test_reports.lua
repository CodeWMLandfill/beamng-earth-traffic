-- In-game bug reports and opt-in stats (2026-12-04): what leaves the PC is cleaned (scrub), the report keeps GPS and
-- logs in its private bundle only, stats send nothing before Yes and forget the install number on No, the helper
-- client speaks its line protocol, and the one-click helper install drives BeamNG.Earth's add-on calls in order.
local scrub = require('hwTraffic/scrub')
local report = require('hwTraffic/report')
local stats = require('hwTraffic/stats')
local helper = require('hwTraffic/helper')
local helperinstall = require('hwTraffic/helperinstall')
local json = require('json')

local S = {}

-- a tiny JSON encoder for the fakes (the game has jsonEncode)
local function enc(v)
  local t = type(v)
  if t == 'table' then
    if #v > 0 or next(v) == nil then
      local p = {}
      for i = 1, #v do p[i] = enc(v[i]) end
      return '[' .. table.concat(p, ',') .. ']'
    end
    local p = {}
    for k, x in pairs(v) do p[#p + 1] = string.format('%q', tostring(k)) .. ':' .. enc(x) end
    return '{' .. table.concat(p, ',') .. '}'
  elseif t == 'string' then return (string.format('%q', v):gsub('\\\n', '\\n'))
  elseif t == 'number' or t == 'boolean' then return tostring(v) end
  return 'null'
end

function S.scrub_removes_personal_details()
  local t = scrub.clean('C:\\Users\\Aidan\\AppData\\Local\\BeamNG x\nmail bob@example.com from 192.168.1.20 v0.38.3.0\n'
    .. 'steam user name: aidan\nOneDrive - Contoso\\docs\n/home/aidan/beamng 76561198012345678\nhello Aidan', 'aidan')
  T.ok(not t:lower():find('aidan'), 'user name gone: ' .. t)
  T.ok(not t:find('bob@example.com'), 'email gone')
  T.ok(not t:find('192.168.1.20'), 'ip gone')
  T.ok(t:find('0.38.3.0', 1, true), 'a version number is kept')
  T.ok(not t:find('Contoso'), 'OneDrive organisation gone')
  T.ok(not t:find('7656119'), 'steam id gone')
  T.ok(t:find('<line removed>', 1, true), 'steam name line removed')
end

function S.scrub_tail_and_game_errors()
  T.eq(scrub.tail('aaaa\nbbbb\ncccc', 7), 'cccc')
  T.eq(scrub.tail('short', 100), 'short')
  local log = '1|I|x|fine\n2|E|lua|bad one\n3|W|x|warn\n4|I|x|ok\n5|E|lua|bad two'
  local e = scrub.gameErrors(log, 2)
  T.eq(#e, 2); T.eq(e[1], '3|W|x|warn'); T.eq(e[2], '5|E|lua|bad two')
end

function S.scrub_regions()
  T.eq(scrub.region({ region = 'Utah', country = 'United States' }), 'US-UT')
  T.eq(scrub.region({ region = 'Bayern', country = 'Deutschland' }), 'DE-BY')
  T.eq(scrub.region({ region = 'New South Wales', country = 'Australia' }), 'AU-NSW')
  T.eq(scrub.region({ region = 'England', country = 'United Kingdom' }), 'GB-ENG')
  T.eq(scrub.region({ region = 'Uusimaa', country = 'Finland' }), 'FI')
  T.eq(scrub.region({ country = 'Atlantis' }), nil)
  T.eq(scrub.region(nil), nil)
end

function S.scrub_ids_are_hex32_and_leave_math_random_alone()
  math.randomseed(42)
  local want = math.random()
  math.randomseed(42)
  local a, b = scrub.hex32(), scrub.hex32()
  T.ok(a:match('^%x+$') and #a == 32, a)
  T.ok(a ~= b, 'two ids differ')
  T.eq(math.random(), want, "the game's random numbers are untouched")
end

function S.report_keeps_gps_and_logs_private()
  local w = { id = string.rep('a', 32), text = 'cars in the wrong lane, C:\\Users\\aidan\\x', category = 'lanes',
    logs = true, gps = true, shot = false, pose = { lat = 40.7608, lon = -111.891, heading = 90 },
    place = { street = 'I-15', region = 'Utah', country = 'United States' } }
  local info = { modVersion = '1.0.0', gameVersion = '0.38', map = 'beamng_earth', vehicle = 'etk800' }
  local sit = { speed_kmh = 110, fps = 60, physics = 6, models = 120, region = 'US-UT', corridor = 'on a traffic highway' }
  local rep = report.build(w, info, sit, { log = string.rep('x', 300 * 1024) .. '\nlast by bob@example.com' },
    { '[micro] error: boom' }, 'aidan')
  T.ok(not rep.text:find('aidan'), 'text cleaned')
  T.eq(rep.gps, true); T.eq(rep.screenshot, false)
  T.eq(rep.region, 'US-UT')
  T.eq(rep.bundle.gps.lat, 40.7608, 'exact GPS in the bundle')
  T.eq(rep.lat, nil); T.eq(rep.situation.lat, nil)
  T.ok(#rep.bundle.logs.log <= report.LOG_BYTES, 'log tail capped')
  T.ok(rep.bundle.logs.log:find('<removed>', 1, true), 'log cleaned')
  -- GPS unticked: no position at all
  w.gps = false
  rep = report.build(w, info, sit, {}, {}, 'aidan')
  T.eq(rep.gps, false); T.eq(rep.bundle.gps, nil)
  -- logs unticked: no logs
  w.logs = false
  rep = report.build(w, info, sit, { log = 'x' }, {}, 'aidan')
  T.eq(rep.bundle.logs, nil)
end

function S.report_error_lines_only_errors()
  local e = report.errorLines({ { lvl = 'I', mod = 'a', msg = 'fine' }, { lvl = 'E', mod = 'micro', msg = 'nil at C:\\Users\\Aidan\\x' } }, 'aidan')
  T.eq(#e, 1)
  T.ok(e[1]:find('[micro]', 1, true) and not e[1]:lower():find('aidan'), e[1])
end

-- a fake world: files in a table
local function fakeWorld(place)
  local files = {}
  return {
    files = files, lines = {},
    userPath = function(rel) return '/settings/hwTraffic/' .. rel end,
    readJson = function(p) return files[p] end,
    writeJson = function(p, t) files[p] = json.decode(enc(t)) end,
    appendLine = function(stream, line) files['line:' .. stream] = (files['line:' .. stream] or 0) + 1 end,
    earth = function() return { place = function() return place end } end,
  }
end

-- a fake helper: connected, takes stats
local function fakeHelper()
  local h = { sent = {}, up = true }
  h.connected = function() return h.up end
  h.request = function(op, f, cb) h.sent[#h.sent + 1] = { op = op, f = f }; cb({ ok = true }) end
  return h
end

function S.stats_send_nothing_before_yes()
  local w, h = fakeWorld({ region = 'Utah', country = 'United States' }), fakeHelper()
  stats.init(w, h)
  T.eq(stats.consent(), nil)
  for _ = 1, 4000 do stats.update(1, { onCorridor = true, speed = 30, res = 'detector', earth = true }) end
  stats.finish()
  T.eq(#h.sent, 0, 'nothing sent without Yes')
  stats.setConsent(false)
  for _ = 1, 700 do stats.update(1, { onCorridor = true, speed = 30, res = 'detector' }) end
  T.eq(#h.sent, 0, 'nothing sent after No')
end

function S.stats_after_yes_regions_minutes_and_grades()
  local w, h = fakeWorld({ region = 'Utah', country = 'United States' }), fakeHelper()
  stats.init(w, h)
  stats.versions = { mod = '1.0.0', game = '0.38', earth = '1.10.1' }
  stats.setConsent(true)
  local install = w.files['/settings/hwTraffic/privacy.json'].install
  T.ok(install and #install == 32, 'install number made')
  for _ = 1, 300 do stats.update(1, { onCorridor = true, speed = 30, res = 'aadt', earth = true }) end      -- 5 min real
  for _ = 1, 120 do stats.update(1, { onCorridor = true, speed = 30, res = 'model', earth = true }) end     -- 2 min model
  for _ = 1, 60 do stats.update(1, { onCorridor = false, speed = 25, earth = true }) end                   -- 1 min no data
  for _ = 1, 600 do stats.update(1, { onCorridor = false, speed = 10, earth = true }) end                  -- town: not counted
  for _ = 1, 600 do stats.update(1, { onCorridor = true, speed = 0, res = 'aadt', earth = true }) end      -- parked
  stats.finish()
  local ev = {}
  for _, s in ipairs(h.sent) do
    T.eq(s.op, 'stats')
    for _, e in ipairs(s.f.events) do ev[#ev + 1] = e end
  end
  local by, sessions = {}, {}
  for _, e in ipairs(ev) do
    if e.event == 'drive' then by[e.grade] = (by[e.grade] or 0) + e.minutes; T.eq(e.region, 'US-UT') end
    if e.session then sessions[e.session] = true end
    T.eq(e.mod, '1.0.0')
    T.eq(e.lat, nil)
    if e.event == 'install_seen' then T.eq(e.session, nil, 'install number never with a session'); T.eq(e.install, install) end
    if e.install then T.eq(e.event, 'install_seen', 'the install number only on install_seen') end
  end
  T.eq(by.real, 5); T.eq(by.model, 2); T.eq(by.none, 1)
  local n = 0
  for _ in pairs(sessions) do n = n + 1 end
  T.eq(n, 1, 'one session')
  T.ok((w.files['line:stats_sent'] or 0) >= 1, 'a copy of what was sent kept')
  -- No: install number deleted, queue dropped
  stats.setConsent(false)
  T.eq(w.files['/settings/hwTraffic/privacy.json'].install, nil)
  T.eq(stats.state().queued, 0)
end

function S.stats_errors_once_per_code_and_cleaned()
  local w, h = fakeWorld(nil), fakeHelper()
  stats.init(w, h)
  stats.setConsent(true)
  h.sent = {}
  stats.error('micro', 'attempt to index nil at C:\\Users\\Bob\\x line 12')
  stats.error('micro', 'attempt to index nil at C:\\Users\\Bob\\x line 13')
  stats.send()
  local errs = {}
  for _, s in ipairs(h.sent) do for _, e in ipairs(s.f.events) do if e.event == 'error' then errs[#errs + 1] = e end end end
  T.eq(#errs, 1, 'same error, other line number: once')
  T.ok(not errs[1].message:find('Bob'), errs[1].message)
end

function S.stats_wait_for_the_helper()
  local w, h = fakeWorld({ region = 'Utah', country = 'United States' }), fakeHelper()
  h.up = false
  stats.init(w, h)
  stats.setConsent(true)
  stats.send()
  T.eq(#h.sent, 0)
  T.ok(stats.state().queued >= 2, 'kept')
  T.ok(w.files['/settings/hwTraffic/stats_queue.json'], 'kept on disk')
  h.up = true
  stats.send()
  T.eq(stats.state().queued, 0)
end

-- a fake luasocket for the helper client
local function fakeSocket(serve)
  local s = { conns = 0 }
  s.tcp = function()
    local c = { inq = '', out = '' }
    function c:settimeout() end
    function c:setoption() end
    function c:connect()
      s.conns = s.conns + 1
      if s.refuse then return nil, 'connection refused' end
      return 1
    end
    function c:getpeername() return '127.0.0.1' end
    function c:close() end
    function c:send(data)
      for line in data:gmatch('([^\n]*)\n') do
        local req = json.decode(line)
        local a = serve(req)
        a.id = req.id
        self.inq = self.inq .. enc(a) .. '\n'
      end
      return #data
    end
    function c:receive()
      if self.inq == '' then return nil, 'timeout', '' end
      local d = self.inq
      self.inq = ''
      return nil, 'timeout', d
    end
    return c
  end
  return s
end

function S.helper_client_round_trip()
  helper._jsonEncode, helper._jsonDecode = enc, json.decode
  local got = {}
  helper._socket = fakeSocket(function(req)
    got[#got + 1] = req.op
    if req.op == 'hello' then return { ok = true, version = '1.0.0', queued = 0 } end
    return { ok = true, status = 'issue', issue = 12 }
  end)
  helper.close()
  helper.poke()
  helper.update(0.1)
  helper.update(0.1)
  T.ok(helper.connected(), 'connected after hello')
  T.eq(helper.status().version, '1.0.0')
  local answer
  helper.request('report', { report = { id = 'x' } }, function(r) answer = r end)
  helper.update(0.1)
  T.eq(answer and answer.issue, 12)
  T.eq(got[#got], 'report')
  helper.close()
  -- not running: the request answers at once, offline
  helper._socket.refuse = true
  helper.poke(); helper.update(0.1)
  T.ok(not helper.connected())
  helper.request('stats', {}, function(r) answer = r end)
  T.eq(answer.offline, true)
  helper._socket = nil
end

function S.helper_install_drives_earth_add_on_calls()
  local calls, cards, running = {}, {}, false
  local h = { poke = function() end, connected = function() return running end }
  beamngEarth_settings = {
    uiAddons = function() return { addons = cards } end,
    uiAddonAdd = function(repo)
      calls[#calls + 1] = 'add ' .. repo
      cards[1] = { id = 'earth-traffic-helper', repo = repo, kind = 'companion' }
      return { ok = true }
    end,
    uiAddonInstall = function(id, agreed)
      calls[#calls + 1] = 'install ' .. id .. ' ' .. tostring(agreed)
      cards[1].installed = true
      return { ok = true }
    end,
    uiAddonManage = function(id, op)
      calls[#calls + 1] = op
      if op == 'start' then cards[1].running = true; running = true end
      return { ok = true }
    end,
  }
  helperinstall.reset()
  T.ok(helperinstall.available())
  helperinstall.start(h)
  for _ = 1, 20 do helperinstall.update(1) end
  T.eq(helperinstall.state().step, 'done', helperinstall.state().text)
  T.eq(table.concat(calls, ','), 'add DeRamp/earth-traffic-helper,install earth-traffic-helper true,autostart_on,start')
  -- BeamNG.Earth refuses: the manual steps
  beamngEarth_settings.uiAddonAdd = function() return { ok = false, error = 'not connected' } end
  cards = {}
  helperinstall.reset()
  helperinstall.start(h)
  for _ = 1, 5 do helperinstall.update(1) end
  T.eq(helperinstall.state().step, 'failed')
  T.ok(helperinstall.state().text:find('Add from GitHub', 1, true))
  beamngEarth_settings = nil
  T.ok(not helperinstall.available())
end

-- In-game test 2026-12-04: im.RadioButton2 (int-pointer form) threw every frame, so Send and Cancel never drew and
-- im.End() was skipped. The window must draw its buttons with BeamNG's binding and always reach End.
local function fakeImgui(opts)
  local ffi = require('ffi')
  local im = { calls = {}, ends = 0, begins = 0 }
  local function rec(name) return function(...) im.calls[#im.calls + 1] = { name, ... }; return false end end
  for _, n in ipairs({ 'TextUnformatted', 'SameLine', 'Separator', 'PushTextWrapPos', 'PopTextWrapPos',
    'SetNextWindowSize', 'SetNextWindowPos', 'SetKeyboardFocusHere', 'InputTextMultiline', 'TextColored' }) do im[n] = rec(n) end
  im.ImVec2 = function(x, y) return { x = x, y = y } end
  im.ImVec4 = function() return {} end
  im.Cond_Appearing, im.WindowFlags_NoCollapse = 1, 2
  im.BoolPtr = function(v) return { [0] = v } end
  im.ArrayChar = function(n) return ffi.new('char[?]', n) end
  im.Checkbox = rec('Checkbox')
  im.Begin = function() im.begins = im.begins + 1; return true end
  im.End = function() im.ends = im.ends + 1 end
  im.Button = function(label)
    im.calls[#im.calls + 1] = { 'Button', label }
    if opts.buttonThrows and label:find('hwTrafficCat') then error('binding mismatch') end
    return opts.press ~= nil and label:find(opts.press, 1, true) ~= nil
  end
  im.RadioButton2 = function() error('SpanMapping: not a table or array part missing') end
  if opts.radio1 then
    im.RadioButton1 = function(label, active)
      assert(type(label) == 'string' and type(active) == 'boolean', 'RadioButton1(label, active)')
      im.calls[#im.calls + 1] = { 'RadioButton1', label }
      return opts.press ~= nil and label:find(opts.press, 1, true) ~= nil
    end
  end
  return im
end

local function drawFrames(im, n)
  _G.ui_imgui = im
  report.close()
  report.open()
  for _ = 1, n do report.draw() end
end

local function drew(im, name, part)
  for _, c in ipairs(im.calls) do
    if c[1] == name and (not part or tostring(c[2]):find(part, 1, true)) then return true end
  end
  return false
end

function S.report_window_draws_send_and_categories()
  local im = fakeImgui({ radio1 = true, press = 'hwTrafficCatlanes' })
  drawFrames(im, 3)
  T.ok(drew(im, 'RadioButton1', 'Cars in the wrong lanes'), 'categories drawn with RadioButton1')
  T.ok(drew(im, 'Button', 'Cancel##hwTrafficReport'), 'Cancel drawn')
  T.ok(drew(im, 'Button', '##hwTrafficReport'), 'Send / Open in browser drawn')
  T.eq(im.ends, im.begins, 'every Begin has its End')
  report.close(); _G.ui_imgui = nil
end

function S.report_window_falls_back_to_buttons()
  local im = fakeImgui({ radio1 = false })
  drawFrames(im, 3)
  T.ok(drew(im, 'Button', 'hwTrafficCatlanes'), 'categories as plain buttons without RadioButton1')
  T.ok(drew(im, 'Button', 'Cancel##hwTrafficReport'), 'Cancel drawn')
  report.close(); _G.ui_imgui = nil
end

function S.report_window_error_still_ends()
  local im = fakeImgui({ radio1 = false, buttonThrows = true })
  drawFrames(im, 4)
  T.eq(im.ends, im.begins, 'End reached even when the body throws')
  T.ok(im.begins >= 2, 'the window kept drawing')
  report.close(); _G.ui_imgui = nil
end

-- The stats question on the first drive (welcome.lua, owner 2026-12-05): once, a few seconds after the level is
-- ready, opt-in (closing is No), then the helper offer only after Yes and only when the helper is not running.
local welcome = require('hwTraffic/welcome')

local function welcomeSetup(connected)
  stats.init(nil, nil)
  local calls = { start = 0 }
  local h = { connected = function() return connected end }
  local hi = { NOTICE = 'notice', MANUAL = 'manual', available = function() return true end,
    start = function() calls.start = calls.start + 1 end, state = function() return nil end }
  welcome.init({ stats = stats, helper = h, helperinstall = hi })
  return calls
end

function S.welcome_asks_once_after_the_level_is_ready()
  welcomeSetup(false)
  T.ok(welcome.pending(), 'not answered yet')
  welcome.update(10)
  T.ok(not welcome.isOpen(), 'nothing before a level is ready')
  welcome.levelReady()
  welcome.update(1)
  T.ok(not welcome.isOpen(), 'not over the first seconds of the level')
  welcome.update(welcome.DELAY_S)
  T.eq(welcome.step(), 'ask', 'asked after the delay')
  welcome.answer(false)
  T.eq(stats.consent(), false, 'No kept')
  T.ok(not welcome.isOpen(), 'closed after No')
  welcome.levelReady(); welcome.update(welcome.DELAY_S + 1)
  T.ok(not welcome.isOpen(), 'never asked again once answered')
end

function S.welcome_yes_offers_the_helper_only_when_needed()
  local calls = welcomeSetup(false)
  welcome.levelReady(); welcome.update(welcome.DELAY_S + 1)
  welcome.answer(true)
  T.eq(stats.consent(), true, 'Yes kept')
  T.eq(welcome.step(), 'helper', 'helper offered when it is not running')
  T.eq(calls.start, 0, 'nothing installed without the click')
  welcome.install()
  T.eq(calls.start, 1, 'Install starts the one-click install')
  welcomeSetup(true)
  welcome.levelReady(); welcome.update(welcome.DELAY_S + 1)
  welcome.answer(true)
  T.ok(not welcome.isOpen(), 'no helper offer when it already runs')
  stats.setConsent(false)
end

function S.welcome_closing_the_question_is_no()
  welcomeSetup(false)
  welcome.levelReady(); welcome.update(welcome.DELAY_S + 1)
  local im = { ends = 0 }
  for _, n in ipairs({ 'TextUnformatted', 'SameLine', 'PushTextWrapPos', 'PopTextWrapPos', 'SetNextWindowSize' }) do
    im[n] = function() end
  end
  im.ImVec2 = function(x, y) return { x = x, y = y } end
  im.Cond_Appearing, im.WindowFlags_NoCollapse = 1, 2
  im.BoolPtr = function(v) return { [0] = v } end
  im.Button = function() return false end
  im.Begin = function(_, keep) keep[0] = false; return true end    -- the player pressed the window's X
  im.End = function() im.ends = im.ends + 1 end
  _G.ui_imgui = im
  welcome.draw()
  _G.ui_imgui = nil
  T.eq(im.ends, 1, 'End reached')
  T.eq(stats.consent(), false, 'closing counts as No: nothing is sent')
  T.ok(not welcome.isOpen(), 'closed')
end

return S
