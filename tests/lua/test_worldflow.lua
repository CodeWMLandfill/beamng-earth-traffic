-- World fallback volumes (worldflow): the 0.25 degree building grid decodes, box sums and the trees match the
-- trainer, and roads off the grid fall back to nil (callers then use flowdefaults).
local json = require('json')

local S = {}

local function reader(path)
  local f = io.open(path, 'r')
  if not f then return nil end
  local s = f:read('*a')
  f:close()
  return json.decode(s)
end

-- 1 degree grid, one occupied cell at lat 49-50, lon 0-1 holding q = 30 -> expm1(30 / 10) = 19.09 buildings;
-- one tree: b0 <= 1 -> 9, else 11
local SYN = {
  v = 1, res = 1, qscale = 10, boxes = { 0, 1 }, features = { 'lanes_dir', 'motorway', 'b0', 'b1' },
  rows = { ['40'] = { 180, string.char(33 + 30) } },
  trees = { { { 2, -1, -1 }, { 1.0, 0, 0 }, { 1, -1, -1 }, { 2, -1, -1 }, { 0, 0, 0 }, { 0, 9, 11 } } },
}

function S.synthetic_grid_and_tree()
  local wf = require('hwTraffic/worldflow')
  wf.init(function() return SYN end)
  T.ok(wf.available(), 'file loads')
  local a, f = wf.twoWay(49.5, 0.5, 3, true)
  T.near(f.b0, 3.0, 1e-9, 'own cell: log1p(expm1(3))')
  T.eq(f.lanes_dir, 3, 'lanes per direction')
  T.eq(f.motorway, 1, 'divided')
  T.near(a, math.exp(11), 1e-6, 'busy cell -> right leaf')
  local b, g = wf.twoWay(49.5, 1.5, 2, false)
  T.eq(g.b0, 0, 'neighbour cell is empty')
  T.near(g.b1, 3.0, 1e-9, '3x3 box reaches the occupied cell')
  T.near(b, math.exp(9), 1e-6, 'empty cell -> left leaf')
  T.eq(wf.twoWay(nil, 0.5, 2, true), nil, 'no position -> nil')
  T.eq(wf.features(-89.9, 179.9, 9, false).lanes_dir, 8, 'lanes capped at 8, grid edge is safe')
  wf.init(function() return nil end)
  T.ok(not wf.available(), 'no file')
  T.eq(wf.twoWay(49.5, 0.5, 3, true), nil, 'no file -> nil')
end

-- the shipped file gives what the trainer gave (tools/flowmodel/liteplus.py prints these REF rows)
local REF = {
  { -122.33, 47.61, 3, 1, 85264 },   -- Seattle, I-5
  { -117.0, 47.7, 2, 1, 32736 },     -- Spokane
  { -110.0, 44.0, 2, 1, 8406 },      -- Wyoming
  { -0.12, 51.5, 3, 1, 111943 },      -- London
  { 151.2, -33.87, 3, 0, 39253 },    -- Sydney, not divided
}

function S.shipped_file_matches_trainer()
  local wf = require('hwTraffic/worldflow')
  wf.init(function(path) return reader(HW_ROOT .. '/mod' .. path) end)
  T.ok(wf.available(), 'mod/hwTraffic/worldflow.json loads')
  for _, r in ipairs(REF) do
    local a = wf.twoWay(r[2], r[1], r[3], r[4] == 1)
    T.near(a / r[5], 1, 0.002, string.format('%.2f,%.2f: %d vs trainer %d', r[2], r[1], a, r[5]))
  end
  local city = wf.twoWay(47.61, -122.33, 3, true)
  local rural = wf.twoWay(44.0, -110.0, 3, true)
  T.ok(city > 2 * rural, 'a city motorway carries more than a rural one')
end

return S
