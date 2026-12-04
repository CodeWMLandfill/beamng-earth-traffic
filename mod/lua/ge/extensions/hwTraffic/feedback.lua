-- hwTraffic_feedback: "Report a bug" support for the traffic mod.
-- Builds a prefilled GitHub issue-form URL and opens it in the player's browser.
-- No token or network call is involved: the player submits the issue themselves.

-- luacheck: globals be core_levels getMissionFilename readFile openWebBrowser log beamng_version beamng_versionb hwTraffic_main

local M = {}

-- The mod version comes from hwTraffic/config.lua (config.VERSION).
local okConfig, config = pcall(require, 'hwTraffic/config')
M.MOD_VERSION = (okConfig and type(config) == 'table' and config.VERSION) or "unknown"
M.REPO = "DeRamp/beamng-earth-traffic"
M.LOG_LINES = 40                              -- tail of the mod log / beamng.log to include
-- The mod's own log (written by hwTraffic/diag), then the game log as a fallback.
M.LOG_PATHS = { "/settings/hwTraffic/logs/log.jsonl", "/beamng.log", "beamng.log" }
M.MAX_URL = 7500                              -- GitHub rejects very long URLs

local function urlencode(s)
  s = tostring(s or "")
  s = s:gsub("\r\n", "\n")
  return (s:gsub("[^%w%-%._~]", function(c)
    return string.format("%%%02X", string.byte(c))
  end))
end

local function lastLines(text, n)
  local lines = {}
  for line in (text or ""):gmatch("[^\n]+") do
    lines[#lines + 1] = line
    if #lines > n then table.remove(lines, 1) end
  end
  return table.concat(lines, "\n")
end

-- Pure: builds the URL from a table of fields. Field keys match the `id`s in
-- .github/ISSUE_TEMPLATE/bug.yml, which is how GitHub prefills issue forms.
function M.buildIssueUrl(info)
  local base = "https://github.com/" .. M.REPO .. "/issues/new?template=bug.yml"
  local function build(logText)
    local parts = {
      base,
      "title=" .. urlencode("[Bug] " .. (info.map or "?") .. ": "),
      "mod-version=" .. urlencode(info.modVersion),
      "game-version=" .. urlencode(info.gameVersion),
      "map=" .. urlencode(info.map),
      "vehicle=" .. urlencode(info.vehicle),
      "log=" .. urlencode(logText),
    }
    if info.whatHappened and info.whatHappened ~= "" then
      parts[#parts + 1] = "what-happened=" .. urlencode(info.whatHappened)
    end
    return table.concat(parts, "&")
  end
  -- Drop the oldest log lines until the URL fits.
  local logText = info.log or ""
  local url = build(logText)
  while #url > M.MAX_URL and #logText > 0 do
    local cut = logText:find("\n", 1, true)
    logText = cut and logText:sub(cut + 1) or ""
    url = build(logText)
  end
  return url
end

local function readLogTail()
  if not readFile then return "" end
  for _, path in ipairs(M.LOG_PATHS) do
    local ok, text = pcall(readFile, path)
    if ok and type(text) == "string" and #text > 0 then
      return path .. ":\n" .. lastLines(text, M.LOG_LINES)
    end
  end
  return "(could not read a log file)"
end

local function currentMap()
  local ok, name = pcall(function()
    local f = getMissionFilename()
    return (f and f ~= "") and (core_levels.getLevelName(f) or f) or "main menu"
  end)
  return ok and name or "unknown"
end

local function currentVehicle()
  local ok, name = pcall(function()
    local veh = be:getPlayerVehicle(0)
    return veh and veh:getJBeamFilename() or "none"
  end)
  return ok and name or "unknown"
end

local function gameVersion()
  return beamng_versionb or beamng_version or "unknown"
end

function M.collectInfo()
  return {
    modVersion = M.MOD_VERSION,
    gameVersion = gameVersion(),
    map = currentMap(),
    vehicle = currentVehicle(),
    log = readLogTail(),
  }
end

-- Called by the in-game report window when the helper is not running (report.lua): the same form, with what the
-- player wrote filled in.
function M.openIssue(whatHappened)
  local info = M.collectInfo()
  info.whatHappened = tostring(whatHappened or ""):sub(1, 1500)
  local url = M.buildIssueUrl(info)
  if openWebBrowser then openWebBrowser(url) end
  return url
end

-- Called by the UI app's button: the in-game report window when the traffic mod is loaded, else the browser form.
function M.reportBug()
  local main = rawget(_G, "hwTraffic_main")
  if main and type(main.openReport) == "function" then main.openReport(); return end
  local url = M.buildIssueUrl(M.collectInfo())
  log("I", "hwTraffic_feedback", "Opening bug report: " .. url:sub(1, 120) .. "...")
  if openWebBrowser then
    openWebBrowser(url)
  else
    log("E", "hwTraffic_feedback", "openWebBrowser is not available; URL: " .. url)
  end
end

return M
