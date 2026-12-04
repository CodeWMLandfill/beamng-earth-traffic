-- hwTraffic helper: the game's side of the Earth Traffic helper (helper/earth_traffic_helper.py, run beside the game
-- by BeamNG.Earth's Add-ons page). The game's Lua cannot reach the internet (its sockets reach only this computer, with
-- no HTTPS), so reports and stats go to the helper on 127.0.0.1:47821, one JSON object per line each way, and the
-- helper sends them on over HTTPS. Non-blocking (luasocket, timeout 0): nothing here holds up a frame. Ported from
-- Earth Rally's online.lua (earthRally/online.lua), which talks to its own helper the same way.
local M = {}

M.HOST, M.PORT = '127.0.0.1', 47821
M.RECONNECT_S = 10
M.CONNECT_TIMEOUT_S = 2
M.REQUEST_TIMEOUT_S = 60      -- (a report with a screenshot can take a while on a slow line)
M.HELLO_EVERY_S = 30

local socket = nil
local sock, state, timer = nil, 'disconnected', 1e9   -- 'disconnected' | 'connecting' | 'connected'
local inbuf, outbuf = '', ''
local nextId = 0
local pending = {}
local hello = nil
local clock, helloAt = 0, -1e9
M.lastError = nil

local function enc(v) return (rawget(_G, 'jsonEncode') or M._jsonEncode)(v) end
local function dec(s)
  local f = rawget(_G, 'jsonDecode') or M._jsonDecode
  local ok, v = pcall(f, s)
  return ok and v or nil
end

local function closeSock(why)
  if sock then pcall(sock.close, sock) end
  sock, state, timer = nil, 'disconnected', 0
  inbuf, outbuf, hello = '', '', nil
  M.lastError = why
  for id, p in pairs(pending) do
    pending[id] = nil
    pcall(p.cb, { ok = false, error = why or 'the helper stopped', offline = true })
  end
end

local function askHello()
  helloAt = clock
  M.request('hello', {}, function(r) if r.ok then hello = r end end)
end

local function onConnected()
  state = 'connected'
  M.lastError = nil
  pcall(sock.setoption, sock, 'tcp-nodelay', true)
  askHello()
end

local function startConnect()
  local okS, s = pcall(function() return M._socket or socket or require('socket') end)
  if not okS or not s then M.lastError = 'no socket library'; return end
  socket = s
  sock = socket.tcp()
  sock:settimeout(0)
  local ok, err = sock:connect(M.HOST, M.PORT)
  if ok then onConnected()
  elseif err == 'timeout' or err == 'Operation already in progress' then state, timer = 'connecting', 0
  else closeSock('the helper is not running') end
end

local function flush()
  if outbuf == '' or not sock then return end
  local last, err, partial = sock:send(outbuf)
  local sent = last or partial or 0
  if sent > 0 then outbuf = outbuf:sub(sent + 1) end
  if not last and err ~= 'timeout' then closeSock('send: ' .. tostring(err)) end
end

local function receive()
  for _ = 1, 64 do
    local data, err, part = sock:receive(65536)
    local got = data or part
    if got and #got > 0 then inbuf = inbuf .. got end
    if err and err ~= 'timeout' then closeSock('the helper stopped'); return end
    if not data then break end
  end
  while true do
    local nl = inbuf:find('\n', 1, true)
    if not nl then break end
    local line = inbuf:sub(1, nl - 1)
    inbuf = inbuf:sub(nl + 1)
    local msg = dec(line)
    if type(msg) == 'table' and msg.id ~= nil then
      local p = pending[msg.id]
      pending[msg.id] = nil
      if p then pcall(p.cb, msg) end
    end
  end
end

-- Ask the helper: op and its fields; cb(answer) once, always (an answer, or { ok = false, error, offline }).
function M.request(op, fields, cb)
  cb = cb or function() end
  if state ~= 'connected' then
    cb({ ok = false, error = M.lastError or 'the helper is not running', offline = true })
    return false
  end
  nextId = nextId + 1
  local msg = {}
  for k, v in pairs(fields or {}) do msg[k] = v end
  msg.id, msg.op = nextId, op
  pending[nextId] = { cb = cb, op = op, age = 0 }
  outbuf = outbuf .. enc(msg) .. '\n'
  flush()
  return true
end

-- Each frame (main.lua onUpdate), with the real frame time.
function M.update(dt)
  dt = dt or 0
  clock = clock + dt
  if state == 'disconnected' then
    timer = timer + dt
    if timer >= M.RECONNECT_S then timer = 0; startConnect() end
    return
  end
  if state == 'connecting' then
    if sock:getpeername() then onConnected()
    else
      timer = timer + dt
      if timer >= M.CONNECT_TIMEOUT_S then closeSock('the helper is not running') end
      return
    end
  end
  flush()
  if state == 'connected' then receive() end
  if state == 'connected' and clock - helloAt >= M.HELLO_EVERY_S then askHello() end
  for id, p in pairs(pending) do
    p.age = p.age + dt
    if p.age > M.REQUEST_TIMEOUT_S then
      pending[id] = nil
      pcall(p.cb, { ok = false, error = 'no answer from the helper', timedOut = true })
    end
  end
end

-- Try now rather than at the next reconnect (the report window opening, the install finishing).
function M.poke() if state == 'disconnected' then timer = M.RECONNECT_S end end

-- { connected, version, queued, error }
function M.status()
  return { connected = state == 'connected' and hello ~= nil, state = state, version = hello and hello.version or nil,
    queued = hello and hello.queued or 0, error = state ~= 'connected' and M.lastError or nil }
end
function M.connected() return state == 'connected' and hello ~= nil end

function M.close() closeSock(nil) end

return M
