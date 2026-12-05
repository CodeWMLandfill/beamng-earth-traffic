-- hwTraffic welcome: the stats question, asked once on the first drive (owner 2026-12-05: "ask on first boot, that
-- way we can collect stats even if the player never helps with debug"). Before this the question was only in the ESC
-- menu's Traffic tab, which most players never open.
--
-- A small window, a few seconds after the first level is ready (never over the loading screen), the game not paused:
--   1. Send anonymous stats? Yes / No. Closing the window counts as No (stats stay opt-in: nothing is sent unless the
--      player presses Yes). Either answer is kept in privacy.json, so it is asked only once; the Traffic tab can change
--      it later.
--   2. After Yes, only if the helper is not running and the player has not said "never": the helper offer, with
--      BeamNG.Earth's own notice text (helperinstall.NOTICE). Install is the player's click (BeamNG.Earth's rule).
local M = {}

M.DELAY_S = 6                 -- after the level is ready
M.INSTALL_WAIT_S = 240        -- the install card closes itself after this long without an answer

local stats, helper, helperinstall    -- injected (init)
local im = nil
local win = nil                       -- { step = 'ask' | 'helper' , t }
local armed, waitT = false, 0

function M.init(deps)
  stats, helper, helperinstall = deps.stats, deps.helper, deps.helperinstall
  win, armed, waitT = nil, false, 0
end

-- Should the question be asked at all? (never answered yet)
function M.pending() return stats ~= nil and stats.consent() == nil end

-- main.lua onClientPostStartMission: the first level of this game is up
function M.levelReady()
  if M.pending() and not win then armed, waitT = true, 0 end
end

function M.levelEnd() armed = false; win = nil end

function M.isOpen() return win ~= nil end
function M.step() return win and win.step end

local function canOfferHelper()
  if not helper or not helperinstall then return false end
  if helper.connected() then return false end
  if stats.helperPrompt and stats.helperPrompt() == 'never' then return false end
  return true
end

-- The answers (also what the buttons call, and the tests).
function M.answer(yes)
  stats.setConsent(yes and true or false)
  if yes and canOfferHelper() then win = { step = 'helper', t = 0 } else win = nil end
end

function M.install()
  if helperinstall and helperinstall.available() then helperinstall.start(helper) end
  if win then win.step = 'installing' end
end

function M.notNow() win = nil end
function M.never()
  if stats.setHelperPrompt then stats.setHelperPrompt('never') end
  win = nil
end

-- Each frame (main.lua services), real time.
function M.update(dt)
  if armed then
    waitT = waitT + (dt or 0)
    if waitT >= M.DELAY_S then
      armed = false
      if M.pending() then win = { step = 'ask', t = 0 } end
    end
  end
  if win then
    win.t = win.t + (dt or 0)
    if win.step == 'installing' then
      local st = helperinstall and helperinstall.state()
      if helper and helper.connected() and win.t > 2 then win = nil
      elseif st and st.step == 'failed' then win.failed = st.text end
    end
    if win and win.step ~= 'ask' and win.t > M.INSTALL_WAIT_S then win = nil end
  end
end

local function wrapped(t) im.PushTextWrapPos(0); im.TextUnformatted(t); im.PopTextWrapPos() end

local function body(w)
  if w.step == 'ask' then
    wrapped('Send anonymous stats to help pick where Earth Traffic adds real traffic data next?')
    wrapped('Only the regions you drive in, the versions and errors. No names, positions or routes.')
    if im.Button('Yes##hwTrafficWelcome') then M.answer(true) end
    im.SameLine()
    if im.Button('No##hwTrafficWelcome') then M.answer(false) end
    wrapped('You can change this in the ESC menu, Traffic tab.')
  else
    wrapped('Stats are sent by the Traffic helper, which is not running.')
    wrapped(helperinstall.NOTICE)
    if w.failed then wrapped(w.failed)
    elseif w.step == 'installing' then
      local st = helperinstall.state()
      wrapped(st and st.text or 'Installing...')
    elseif helperinstall.available() then
      if im.Button('Install##hwTrafficWelcome') then M.install() end
      im.SameLine()
      if im.Button('Not now##hwTrafficWelcome') then M.notNow() end
      im.SameLine()
      if im.Button("Don't ask again##hwTrafficWelcome") then M.never() end
    else
      wrapped(helperinstall.MANUAL)
      if im.Button('OK##hwTrafficWelcome') then M.notNow() end
    end
    if w.step == 'installing' or w.failed then
      if im.Button('Close##hwTrafficWelcome') then M.notNow() end
    end
  end
end

function M.draw()
  local w = win
  if not w then return end
  im = rawget(_G, 'ui_imgui') or im
  if not im then return end
  local vp = im.GetMainViewport and im.GetMainViewport()
  if vp then im.SetNextWindowPos(im.ImVec2(vp.Pos.x + vp.Size.x / 2, vp.Pos.y + vp.Size.y / 3), im.Cond_Appearing, im.ImVec2(0.5, 0.5)) end
  im.SetNextWindowSize(im.ImVec2(460, 0), im.Cond_Appearing)
  local keep = im.BoolPtr(true)
  if im.Begin('Earth Traffic##hwTrafficWelcome', keep, im.WindowFlags_NoCollapse) then
    pcall(body, w)               -- (never skip End)
  end
  im.End()
  if not keep[0] and win == w then
    if w.step == 'ask' then M.answer(false) else win = nil end   -- (closing the question is No)
  end
end

return M
