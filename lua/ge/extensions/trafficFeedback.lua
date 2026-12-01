-- trafficFeedback: "Report a bug" support for the traffic mod.
-- Builds a prefilled GitHub issue-form URL and opens it in the player's browser.
-- No token or network call is involved: the player submits the issue themselves.

local M = {}

M.MOD_VERSION = "0.0.1"                       -- bump on every release
M.REPO = "DeRamp/beamng-earth-traffic"
M.LOG_LINES = 40                              -- tail of beamng.log to include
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
  for _, path in ipairs({ "/beamng.log", "beamng.log", "/../beamng.log" }) do
    local ok, text = pcall(readFile, path)
    if ok and type(text) == "string" and #text > 0 then
      return lastLines(text, M.LOG_LINES)
    end
  end
  return "(could not read beamng.log)"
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

-- Called by the UI app's button.
function M.reportBug()
  local url = M.buildIssueUrl(M.collectInfo())
  log("I", "trafficFeedback", "Opening bug report: " .. url:sub(1, 120) .. "...")
  if openWebBrowser then
    openWebBrowser(url)
  else
    log("E", "trafficFeedback", "openWebBrowser is not available; URL: " .. url)
  end
end

return M
