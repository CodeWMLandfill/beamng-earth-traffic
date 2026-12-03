-- hwTraffic flowdefaults: daily volume for a road with no data at all (tier 4), from what the game can see: lanes per
-- direction, motorway or not, urban or rural when known. The numbers are the length-weighted median two-way AADT of
-- every US interstate, freeway and principal arterial in FHWA HPMS 2024 (tools/flowmodel/, docs/FLOW_MODEL.md).
-- Held-out-state error on motorways: 54 % median for this table against 169 % for the old lanes x 40000.
-- Packs built with the flow model (tools/build_us.py) carry better per-place numbers (30 %); this is the last resort.
local M = {}

-- two-way AADT (veh/day) by road class, setting and lanes in one direction (1..6)
M.AADT = {
  motorway = {
    urban = { 10600, 33900, 82600, 140000, 175900, 206700 },
    rural = { 5100, 18500, 54400, 69000, 69000, 69000 },
    any = { 6600, 23600, 76000, 136300, 175600, 206700 },
  },
  -- other divided roads (US non-freeway arterials; low for European dual carriageways, see docs/FLOW_MODEL.md)
  trunk = {
    urban = { 10300, 19400, 34600, 40700, 40700, 40700 },
    rural = { 3100, 8700, 21000, 21000, 21000, 21000 },
    any = { 4200, 14700, 34400, 40500, 40500, 40500 },
  },
}
-- share of combination trucks (semis) and single-unit trucks, HPMS 2024 length-weighted means
M.SEMI_SHARE = { motorway = { urban = 0.094, rural = 0.22, any = 0.15 }, trunk = { urban = 0.033, rural = 0.115, any = 0.08 } }
M.SINGLE_UNIT_SHARE = 0.05
-- weekday-relative day volumes from TMAS 2023 (6,960 station-directions): rural motorways barely drop at weekends
M.WEEKEND = {
  motorway = { urban = { saturday = 0.882, sunday = 0.748 }, rural = { saturday = 0.984, sunday = 0.969 } },
  trunk = { urban = { saturday = 0.865, sunday = 0.711 }, rural = { saturday = 0.909, sunday = 0.801 } },
}

local function row(class, setting)
  local c = M.AADT[class] or M.AADT.motorway
  return c[setting] or c.any
end

-- Two-way AADT for a road with `lanes` lanes per direction. class: 'motorway' (default) or 'trunk';
-- setting: 'urban', 'rural' or nil (unknown).
function M.twoWay(lanes, class, setting)
  local r = row(class, setting)
  local n = math.floor((tonumber(lanes) or 2) + 0.5)
  if n < 1 then n = 1 end
  if n > #r then
    -- wider than the table: add the last step's volume per extra lane
    return r[#r] + (n - #r) * (r[#r] - r[#r - 1])
  end
  return r[n]
end

function M.semiShare(class, setting)
  local c = M.SEMI_SHARE[class] or M.SEMI_SHARE.motorway
  return c[setting] or c.any
end

return M
