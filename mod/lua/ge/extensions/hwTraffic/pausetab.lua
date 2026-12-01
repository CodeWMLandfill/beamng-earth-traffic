-- hwTraffic pausetab: the "Traffic" tab in the game's ESC (pause) menu (0.6). BeamNG 0.40.6 has an official API for
-- this, ui_pause_actions.registerModTab / registerModButton (lua/ge/extensions/ui/pause/actions.lua and
-- ui/ui-vue/mods/README.md in the game folder): a tab holds buttons on its rail, and each button shows a Vue card from
-- our mod's /ui/ui-vue/mods/hwTraffic/ folder. The cards talk to hwTraffic_main.uiState / uiSet (main.lua).
-- The registry lives in GE Lua memory only, so we register when ui_pause_actions is there and check now and then
-- that our tab is still listed (a UI or Lua reload clears it).
local diag = require('hwTraffic/diag')

local M = {}

M.TAB = 'hwTraffic'
M.DIR = '/ui/ui-vue/mods/hwTraffic/'
M.BUTTONS = {
  { id = 'hwTraffic-main', label = 'Traffic', icon = 'car', card = 'TrafficCard.vue' },
  { id = 'hwTraffic-performance', label = 'Performance', icon = 'adjust', card = 'PerformanceCard.vue' },
  { id = 'hwTraffic-debug', label = 'Debug', icon = 'wrench', card = 'DebugCard.vue' },
}
M.registered = false
M.lastErr = nil

local function api() return rawget(_G, 'ui_pause_actions') end

local function listed(pa)
  local ok, tabs = pcall(pa.getVisibleModTabs)
  if not ok or type(tabs) ~= 'table' then return false end
  for _, t in ipairs(tabs) do if t.tabId == 'mod:' .. M.TAB then return true end end
  return false
end

function M.register()
  local pa = api()
  if not pa or not pa.registerModTab then M.lastErr = 'ui_pause_actions not loaded'; return false end
  local ok, err = pcall(function()
    local r = pa.registerModTab({ id = M.TAB, label = 'Traffic', icon = 'car' })
    if type(r) == 'table' and r.success == false then error('tab: ' .. tostring(r.reason)) end
    for _, b in ipairs(M.BUTTONS) do
      r = pa.registerModButton({ id = b.id, tabId = M.TAB, label = b.label, icon = b.icon, componentName = M.DIR .. b.card })
      if type(r) == 'table' and r.success == false then error(b.id .. ': ' .. tostring(r.reason)) end
    end
  end)
  M.registered, M.lastErr = ok, (not ok) and tostring(err) or nil
  diag.log(ok and 'I' or 'W', 'pausetab', ok and 'Traffic tab added to the pause menu' or ('pause menu tab: ' .. tostring(err)))
  return ok
end

function M.unregister()
  local pa = api()
  if pa and pa.unregisterModTab then pcall(pa.unregisterModTab, M.TAB) end
  M.registered = false
end

-- every frame (also while the mod is off: the tab is how it is turned back on); checks every 5 s
function M.update(now)
  if now - (M.checkT or -1e9) < 5 then return end
  M.checkT = now
  local pa = api()
  if not pa then return end
  if not M.registered or (pa.getVisibleModTabs and not listed(pa)) then M.register() end
end

return M
