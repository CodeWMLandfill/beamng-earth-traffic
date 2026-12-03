-- hwTraffic paints: which paint each model car wears. The colour family is drawn at real-world rarity (US cars on
-- the road), the paint inside the family comes from the game's own factory paints of our pool vehicles, so the
-- soft body that stands in for a puppet can be recoloured to exactly the same paint (real.bind) and the puppet,
-- the impostor and the soft body all show one colour.
--
-- Shares (percent of US vehicles):
--   white, black, gray, blue, silver, red: iSeeCars, colours of 22M+ used cars sold Jan 2025 - May 2026 (cars on
--     the road, not new-car production): https://www.iseecars.com/most-popular-car-colors-study (via
--     https://www.motor1.com/news/800113/car-colors-usa-popularity/)
--   the remaining 3.5 %: split green : brown/beige : yellow/gold = 2 : 1 : 1 as in Axalta's 2025 North America
--     figures (green 2 %, brown/beige 1 %, yellow/gold 1 %):
--     https://www.autobodynews.com/news/what-axaltas-2025-color-data-reveals-about-refinish-complexity
-- Orange counts as yellow/gold; purple and pink have no share in either source and are never drawn.
--
-- Game paints (read on 0.40.6, West Coast USA, 2026-12-02 paint_dump probe): core_vehicles.getModel(name) gives
-- model.paints keyed by paint name, each { id, name, class = 'factory' | 'custom', baseColor = {r, g, b, 1.2},
-- metallic, roughness, clearcoat, clearcoatRoughness }, model.defaultPaint (one paint), and per config
-- configs[c].paints (often empty) and configs[c].defaultPaint. simple_traffic (the traffic models) has 149.
-- The live recolour (core_vehicle_manager.liveUpdateVehicleColors) measured ~0.004 ms per call, no frame cost.
-- A family with no game paint uses the FALLBACK paints below (our own values, not the game's).
-- Pure Lua apart from loadFromGame.
local M = {}

M.FAMILIES = {
  { name = 'white', share = 25.7 },
  { name = 'black', share = 23.4 },
  { name = 'gray', share = 22.9 },
  { name = 'blue', share = 9.1 },
  { name = 'silver', share = 8.4 },
  { name = 'red', share = 7.0 },
  { name = 'green', share = 1.75 },
  { name = 'brown', share = 0.875 },    -- brown / beige
  { name = 'yellow', share = 0.875 },   -- yellow / gold / orange
}

local function P(name, r, g, b, metallic, roughness)
  return { name = name, baseColor = { r, g, b, 1.2 }, metallic = metallic, roughness = roughness, clearcoat = 1,
    clearcoatRoughness = 0.05 }
end
-- used only for a family the game gave us no paint in (or outside the game)
M.FALLBACK = {
  white = { P('White', 0.92, 0.92, 0.91, 0, 0.5), P('Pearl White', 0.88, 0.88, 0.86, 0.4, 0.4) },
  black = { P('Black', 0.03, 0.03, 0.03, 0, 0.5), P('Black Metallic', 0.05, 0.05, 0.06, 0.8, 0.35) },
  gray = { P('Gray Metallic', 0.30, 0.31, 0.32, 0.8, 0.35), P('Dark Gray', 0.18, 0.19, 0.20, 0.7, 0.4) },
  blue = { P('Dark Blue', 0.08, 0.14, 0.32, 0.7, 0.4), P('Blue', 0.10, 0.28, 0.60, 0.6, 0.4) },
  silver = { P('Silver', 0.66, 0.67, 0.69, 0.9, 0.3) },
  red = { P('Red', 0.55, 0.04, 0.04, 0, 0.5), P('Dark Red Metallic', 0.38, 0.03, 0.05, 0.8, 0.35) },
  green = { P('Dark Green', 0.06, 0.22, 0.12, 0.7, 0.4) },
  brown = { P('Beige', 0.66, 0.58, 0.45, 0.5, 0.4), P('Brown', 0.30, 0.20, 0.13, 0.7, 0.4) },
  yellow = { P('Gold', 0.70, 0.56, 0.25, 0.8, 0.35), P('Orange', 0.85, 0.40, 0.06, 0.3, 0.45) },
}

M.byFamily = {}        -- family -> list of paints in use
M.source = 'fallback'  -- 'fallback' | 'game'
M.stats = { gamePaints = 0, models = 0, familiesFromGame = 0 }

-- The colour family of an RGB (0..1): achromatic by brightness, the rest by hue. Nil for purple/pink.
function M.family(rgb, metallic)
  local r, g, b = rgb[1] or 0, rgb[2] or 0, rgb[3] or 0
  local mx, mn = math.max(r, g, b), math.min(r, g, b)
  local s = mx > 0 and (mx - mn) / mx or 0
  if s < 0.18 or mx < 0.08 then
    if mx >= 0.80 then return 'white' end
    if mx < 0.12 then return 'black' end
    -- light grey reads as silver, a light metallic grey too
    if mx >= 0.55 or (mx >= 0.42 and (metallic or 0) >= 0.5) then return 'silver' end
    return 'gray'
  end
  local h
  local d = mx - mn
  if mx == r then h = 60 * (((g - b) / d) % 6)
  elseif mx == g then h = 60 * ((b - r) / d + 2)
  else h = 60 * ((r - g) / d + 4) end
  if h < 15 or h >= 345 then return 'red' end
  if h < 50 then
    -- dull or dark orange-yellow hues are browns and beiges
    if s < 0.55 or mx < 0.45 then return 'brown' end
    return 'yellow'
  end
  if h < 70 then return (s < 0.45) and 'brown' or 'yellow' end
  if h < 170 then return 'green' end
  if h < 260 then return 'blue' end
  return nil
end

local function copy(p)
  local bc = p.baseColor or {}
  return { name = p.name, model = p.model, family = p.family,
    baseColor = { bc[1] or 1, bc[2] or 1, bc[3] or 1, bc[4] or 1 },
    metallic = p.metallic, roughness = p.roughness, clearcoat = p.clearcoat, clearcoatRoughness = p.clearcoatRoughness }
end

-- Rebuild the per-family lists from game paints (a list of paint tables with name/model/baseColor/...): every family
-- the game has paints in uses only those; the rest keep the fallback. Duplicates (same name and colour) count once.
function M.setGamePaints(list)
  M.byFamily = {}
  local seen, n = {}, 0
  for _, p in ipairs(list or {}) do
    local bc = type(p.baseColor) == 'table' and p.baseColor
    if bc and tonumber(bc[1]) and tonumber(bc[2]) and tonumber(bc[3]) then
      local fam = M.family(bc, p.metallic)
      local key = string.format('%s|%.3f|%.3f|%.3f', tostring(p.name), bc[1], bc[2], bc[3])
      if fam and not seen[key] then
        seen[key] = true
        local q = copy(p)
        q.family = fam
        M.byFamily[fam] = M.byFamily[fam] or {}
        table.insert(M.byFamily[fam], q)
        n = n + 1
      end
    end
  end
  local fromGame = 0
  for _, f in ipairs(M.FAMILIES) do
    if M.byFamily[f.name] then fromGame = fromGame + 1
    else
      M.byFamily[f.name] = {}
      for _, p in ipairs(M.FALLBACK[f.name]) do local q = copy(p); q.family = f.name; table.insert(M.byFamily[f.name], q) end
    end
  end
  -- a stable order, so a seed gives the same paints whatever order the game listed them in
  for _, l in pairs(M.byFamily) do
    table.sort(l, function(a, b) return (tostring(a.model) .. tostring(a.name)) < (tostring(b.model) .. tostring(b.name)) end)
  end
  M.stats.gamePaints, M.stats.familiesFromGame = n, fromGame
  M.source = n > 0 and 'game' or 'fallback'
  return n
end

local total
local function totalShare()
  if not total then total = 0; for _, f in ipairs(M.FAMILIES) do total = total + f.share end end
  return total
end

-- The paint for one uniform draw x in [0, 1): the family by its share, the paint inside it by where x fell in that
-- family's slice (one draw, so the model's RNG sequence is the same as with a plain colour pick).
function M.pick(x)
  if not next(M.byFamily) then M.setGamePaints(nil) end
  x = math.max(0, math.min(x or 0, 0.999999))
  local t, acc = x * totalShare(), 0
  for _, f in ipairs(M.FAMILIES) do
    if t < acc + f.share or f == M.FAMILIES[#M.FAMILIES] then
      local l = M.byFamily[f.name]
      local u = math.max(0, math.min((t - acc) / f.share, 0.999999))
      return l[math.floor(u * #l) + 1]
    end
    acc = acc + f.share
  end
end

-- The puppet / impostor colour of a paint (RGB 0..1).
function M.rgb(p)
  local bc = p and p.baseColor
  if not bc then return { 1, 1, 1 } end
  p.rgb = p.rgb or { bc[1], bc[2], bc[3] }   -- one table per paint (impostors ask every frame)
  return p.rgb
end

-- The paint as the game's live paint update takes it (a fresh table: the game may keep it).
function M.forGame(p)
  local bc = p.baseColor
  return { baseColor = { bc[1], bc[2], bc[3], bc[4] or 1 }, metallic = p.metallic, roughness = p.roughness,
    clearcoat = p.clearcoat, clearcoatRoughness = p.clearcoatRoughness }
end

-- GE only: the factory paints of these models (core_vehicles.getModel), into the per-family lists.
function M.loadFromGame(models)
  local cv = rawget(_G, 'core_vehicles')
  if not (cv and cv.getModel) then return 0 end
  local list, nModels = {}, 0
  local function addAll(tbl, model)
    if type(tbl) ~= 'table' then return end
    for name, p in pairs(tbl) do
      if type(p) == 'table' then
        local q = { name = p.name or name, model = model, baseColor = p.baseColor, metallic = p.metallic,
          roughness = p.roughness, clearcoat = p.clearcoat, clearcoatRoughness = p.clearcoatRoughness }
        list[#list + 1] = q
      end
    end
  end
  for _, name in ipairs(models or {}) do
    pcall(function()
      local md = cv.getModel(name)
      local m = md and md.model
      if not m then return end
      local before = #list
      addAll(m.paints, name)
      if type(m.defaultPaint) == 'table' then addAll({ m.defaultPaint }, name) end
      for _, c in pairs(md.configs or {}) do
        if type(c) == 'table' then
          addAll(c.paints, name)   -- often empty: then the config's defaultPaint
          if type(c.defaultPaint) == 'table' then addAll({ c.defaultPaint }, name) end
        end
      end
      if #list > before then nModels = nModels + 1 end
    end)
  end
  M.stats.models = nModels
  return M.setGamePaints(list)
end

return M
