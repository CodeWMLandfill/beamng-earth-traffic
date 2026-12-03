-- hwTraffic worldflow: daily volume for a road with no data anywhere in the world, from where it is.
-- /hwTraffic/worldflow.json holds a 0.25 degree world grid of building counts (Overture, log-quantised, one printable
-- character per cell) and a small tree model (LightGBM, trained on FHWA HPMS 2024 and counted stations in GB, NZ and
-- AU-NSW; tools/flowmodel/liteplus.py). Inputs: lanes per direction, divided road or not, and the buildings in boxes of
-- 1, 3, 5 and 11 cells around the point. Held-out error: docs/FLOW_MODEL.md. Without BeamNG.Earth's position or the
-- file, callers keep flowdefaults (lanes x class medians).
local M = {}

M.PATH = '/hwTraffic/worldflow.json'
local read            -- function(path) -> table or nil (injected: world.readJson in game, a file reader in tests)
local data            -- the decoded file, false once it failed to load
local rows            -- row index -> { firstCol, string }

function M.init(reader)
  read, data, rows = reader, nil, nil
end

local function load()
  if data ~= nil then return data end
  data = false
  if not read then return false end
  local t = read(M.PATH)
  if type(t) ~= 'table' or not t.trees or not t.rows then return false end
  rows = {}
  for k, r in pairs(t.rows) do rows[tonumber(k)] = r end
  data = t
  return data
end

function M.available() return load() and true or false end

-- buildings in cell (r, c) as the training saw them: expm1(q / qscale)
local function cell(r, c)
  local row = rows[r]
  if not row then return 0 end
  local i = c - row[1] + 1
  local s = row[2]
  if i < 1 or i > #s then return 0 end
  local q = s:byte(i) - 33
  if q <= 0 then return 0 end
  return math.exp(q / data.qscale) - 1
end

local function boxSum(r0, c0, k, H, W)
  local sum = 0
  for r = math.max(0, r0 - k), math.min(H - 1, r0 + k) do
    if rows[r] then
      for c = math.max(0, c0 - k), math.min(W - 1, c0 + k) do sum = sum + cell(r, c) end
    end
  end
  return sum
end

function M.features(lat, lon, lanes, divided)
  if not load() then return nil end
  local res = data.res
  local H, W = math.floor(180 / res + 0.5), math.floor(360 / res + 0.5)
  local r = math.min(H - 1, math.max(0, math.floor((90 - lat) / res)))
  local c = math.min(W - 1, math.max(0, math.floor((lon + 180) / res)))
  local n = math.floor((tonumber(lanes) or 2) + 0.5)
  local f = { lanes_dir = math.min(8, math.max(1, n)), motorway = divided and 1 or 0 }
  for _, k in ipairs(data.boxes) do f['b' .. k] = math.log(1 + boxSum(r, c, k, H, W)) end
  return f
end

local function evalTrees(f)
  local x = {}
  for i, name in ipairs(data.features) do x[i - 1] = f[name] end
  local s = 0
  for _, t in ipairs(data.trees) do
    local feat, thr, left, right, miss, val = t[1], t[2], t[3], t[4], t[5], t[6]
    local i = 0
    while feat[i + 1] >= 0 do
      local v = x[feat[i + 1]]
      local goLeft
      if v == nil or v ~= v then goLeft = miss[i + 1] == 1 else goLeft = v <= thr[i + 1] end
      i = goLeft and left[i + 1] or right[i + 1]
    end
    s = s + val[i + 1]
  end
  return s
end

-- Two-way AADT at (lat, lon) for a road with `lanes` lanes per direction; divided: a one-way carriageway (motorway or
-- dual carriageway). Returns nil when the file or position is missing.
function M.twoWay(lat, lon, lanes, divided)
  if not lat or not lon then return nil end
  local f = M.features(lat, lon, lanes, divided)
  if not f then return nil end
  return math.exp(evalTrees(f)), f
end

return M
