-- hwTraffic match: which real vehicle stands in for which model car (0.6). A swap used to take the first free real
-- vehicle, so a semi could become a sedan and a sedan a pickup (Aidan, 2026-12-01). Now:
--   classify(info)        a real vehicle -> one of our mesh variants (shapes.VARIANTS), from the game's body style
--                         when known, else from its size
--   cost(car, e)          how wrong real vehicle e looks in place of model car c: body, then size, then paint
--   best(car, pool, f)    the cheapest free vehicle, or nil when nothing is close enough (the swap waits)
-- A semi never swaps with anything that is not a semi unless forced: a car about to touch the player takes any free
-- vehicle rather than none, so the player never drives through a car (Aidan). Pure Lua: no engine calls.
local config = require('hwTraffic/config')
local shapes = require('hwTraffic/shapes')

local M = {}

local abs, huge, sqrt = math.abs, math.huge, math.sqrt
local TRUCK = 5

M.BODY_NAME = { 'sedan', 'suv', 'pickup', 'van', 'semi' }

local function variant(name)
  for _, v in ipairs(shapes.VARIANTS) do if v.name == name then return v end end
end

-- Body-to-body cost (symmetric). X = a semi and anything else: config.v.matchSemiMismatch (far above matchMaxCost).
local X = -1
local B = {
  { 0, 4, 8, 8, X },
  { 4, 0, 5, 4, X },
  { 8, 5, 0, 5, X },
  { 8, 4, 5, 0, X },
  { X, X, X, X, 0 },
}
-- Variant pairs that look closer than their bodies say.
local NEAR = {
  sedan_wagon = { suv_cross = 3 }, sedan_hatch = { suv_cross = 3 }, suv_cross = { sedan_wagon = 3, sedan_hatch = 3 },
  suv = { van_mini = 3 }, van_mini = { suv = 3 },
}

-- The look cost of one variant in place of another: 0 same variant, 1 same body, 3 near, 4-8 other bodies, 20 a
-- semi and a car.
function M.bodyCost(a, b)
  if not a or not b then return 2 end
  if a == b or a.name == b.name then return 0 end
  local n = NEAR[a.name] and NEAR[a.name][b.name]
  if n then return n end
  if a.body == b.body then return 1 end
  local k = B[a.body][b.body]
  if k == X then return config.v.matchSemiMismatch end
  return k
end

-- ------------------------------------------------------------------ classify
-- Size fallback when the game gives no body style (modded cars): length, width, height in metres.
local function bodyBySize(len, height)
  len, height = len or 4.6, height or 1.5
  if len > 8 then return TRUCK end
  if height > 1.95 then return 4 end
  if height > 1.75 and len > 5.3 then return 3 end
  if height > 1.6 then return 2 end
  return 1
end

-- Body (and maybe the exact variant) from the game's model info strings ("Body Style", "Type", model name).
local STYLE = {
  { 'semi', TRUCK }, { 'tractor', TRUCK }, { 'pickup', 3, 'pickup' }, { 'minivan', 4, 'van_mini' },
  { 'van', 4, 'van' }, { 'crossover', 2, 'suv_cross' }, { 'suv', 2, 'suv' }, { 'wagon', 1, 'sedan_wagon' },
  { 'estate', 1, 'sedan_wagon' }, { 'hatch', 1, 'sedan_hatch' }, { 'sedan', 1 }, { 'coupe', 1 }, { 'convertible', 1 },
}
local function bodyByStyle(style, typ, len)
  local s = string.lower(tostring(style or ''))
  for _, r in ipairs(STYLE) do
    if s:find(r[1], 1, true) then return r[2], r[3] and variant(r[3]) end
  end
  local t = string.lower(tostring(typ or ''))
  if t:find('truck', 1, true) and (len or 0) > 8 then return TRUCK end
  return nil
end

-- info = { style, type, len, width, height, body?, variant? } -> { body, variant, len, width, height, by }
-- by = 'given' | 'style' | 'size' (how sure we are; for the debug window)
function M.classify(info)
  info = info or {}
  local body, vr, by
  if info.variant then vr = type(info.variant) == 'table' and info.variant or variant(info.variant) end
  if vr then body, by = vr.body, 'given'
  elseif info.body then body, by = info.body, 'given'
  else
    body, vr = bodyByStyle(info.style, info.type, info.len)
    by = body and 'style' or 'size'
    body = body or bodyBySize(info.len, info.height)
  end
  if not vr then
    -- nearest variant of that body by size (height counts double: it is what reads first)
    local best, bc = nil, huge
    for _, v in ipairs(shapes.byBody[body] or shapes.VARIANTS) do
      local c = abs((info.len or v.len) - v.len) + 2 * abs((info.height or v.height) - v.height)
      if c < bc then best, bc = v, c end
    end
    vr = best
  end
  return { body = body, variant = vr, len = info.len or vr.len, width = info.width or vr.width,
    height = info.height or vr.height, by = by }
end

-- ------------------------------------------------------------------ cost
local function colourDist(a, b)
  if not a or not b then return 0 end
  return sqrt((a[1] - b[1]) ^ 2 + (a[2] - b[2]) ^ 2 + (a[3] - b[3]) ^ 2)
end

-- How wrong real vehicle e (a pool entry with e.variant, e.len, e.height, e.color) looks in place of model car c.
-- Lower is better.
function M.cost(c, e)
  local v = config.v
  local cv = c.variant or (c.body and shapes.pick(c.body, 0.0))
  local ev = e.variant
  local k = M.bodyCost(cv, ev)
  if cv and ev then
    k = k + v.matchLenWeight * abs((c.len or cv.len) - (e.len or ev.len))
      + v.matchHeightWeight * abs(cv.height - (e.height or ev.height))
  end
  -- paint only counts when the soft body cannot be recoloured to the puppet's paint
  if not config.t.recolourSoftBody then k = k + v.matchColourWeight * colourDist(c.color, e.color) end
  if e.lastCar == c.id then k = k - v.matchRepeatBonus end    -- the same stand-in as last time
  -- LOD 0 (0.8): the soft body of exactly the simplified model and config the car is drawn with
  local near = c.near
  if near and near.config and e.config == near.config and (not near.model or e.model == near.model) then
    k = k - (v.matchNearBonus or 0)
  end
  return k
end

-- free = which pool states can be used now: standby (instant) and parked (2-3 frames). Returns the best entry and
-- its cost, or nil, best cost, reason. forced: take the best free vehicle whatever it is (the player is about to
-- touch it: a soft body of the wrong kind beats a ghost the player drives through).
function M.best(c, pool, forced)
  local v = config.v
  local best, bc = nil, huge
  for _, e in ipairs(pool) do
    if e.state == 'standby' or e.state == 'parked' then
      local k = M.cost(c, e)
      if e.state == 'parked' then k = k + v.matchParkedPenalty end
      if k < bc then best, bc = e, k end
    end
  end
  if not best then return nil, huge, 'no free vehicle' end
  if not forced and bc > v.matchMaxCost then return nil, bc, 'no close match' end
  return best, bc
end

-- A short label for the debug window: "sedan_wagon (style)".
function M.label(e)
  if not e or not e.variant then return '?' end
  return e.variant.name .. (e.by and (' (' .. e.by .. ')') or '')
end

return M
