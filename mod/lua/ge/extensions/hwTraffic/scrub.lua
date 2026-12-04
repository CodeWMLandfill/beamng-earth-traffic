-- hwTraffic scrub: what leaves the player's PC, cleaned first (reports and stats, 2026-12-04). Pure Lua, tested offline.
--   clean(text, user)   user names in paths, OneDrive organisations, Steam ids and names, emails, IP addresses out
--                       (ported from Earth Rally's report.clean, which has been through players' logs)
--   tail(text, bytes)   the last whole lines of a text, at most bytes long
--   gameErrors(text, n) the last n error and warning lines of beamng.log
--   region(place)       BeamNG.Earth's status-bar place { region, country } -> 'US-UT', 'DE-BY', 'FI' or nil
--   hex32()             a random 32-hex id
local M = {}

local function lines(text)
  local out = {}
  for l in (text .. '\n'):gmatch('(.-)\r?\n') do out[#out + 1] = l end
  if out[#out] == '' then out[#out] = nil end
  return out
end
M.lines = lines

-- (a dotted quad whose parts are all 0..255, not part of a longer dotted number such as a version)
local function scrubIps(l)
  return (l:gsub('()(%d+)%.(%d+)%.(%d+)%.(%d+)()', function(s, a, b, c, d, e)
    local before, after = l:sub(s - 1, s - 1), l:sub(e, e + 1)
    if before == '.' or before:match('[%w_]') or after:match('^%.%d') or after:match('^%d') then return nil end
    if a == '0' then return nil end     -- (0.38.3.0 is the game's version, not an address)
    for _, p in ipairs({ a, b, c, d }) do if tonumber(p) > 255 then return nil end end
    return '<removed>'
  end))
end

local function ip6Shape(m)
  if m:find(':::', 1, true) then return false end
  local double = m:find('::', 1, true)
  if double and m:find('::', double + 1, true) then return false end
  local groups = 0
  for g in m:gmatch('[^:]+') do
    if #g > 4 then return false end
    groups = groups + 1
  end
  if double then return groups >= 2 end
  return groups == 8
end

local function scrubIp6(l)
  return (l:gsub('()([%x:]+)()', function(s, m, e)
    if #m < 6 or not m:find(':', 1, true) then return nil end
    if l:sub(s - 1, s - 1):match('[%w%.]') or l:sub(e, e):match('%w') then return nil end
    if not ip6Shape((m:gsub(':$', ''))) then return nil end
    return '<removed>'
  end))
end

local function anyCase(s)
  local p = s:gsub('[%^%$%(%)%%%.%[%]%*%+%-%?]', '%%%0'):gsub('%a', function(c) return '[' .. c:lower() .. c:upper() .. ']' end)
  return '%f[%w]' .. p .. '%f[%W]'
end

function M.cleanLine(l, userPat)
  local low = l:lower()
  if low:find('%f[%w]h2%f[%W]') or low:find('hardware hash') or low:find('hwid')
    or (low:find('steam') and (low:find('name') or low:find('persona') or low:find('user'))) then
    return '<line removed>'
  end
  l = l:gsub('([A-Za-z]:[\\/]+[Uu][Ss][Ee][Rr][Ss][\\/]+)[^\\/\r\n"\']+', '%1<you>')
  l = l:gsub('(/[Uu]sers/)[^/\r\n"\']+', '%1<you>')
  l = l:gsub('(/home/)[^/\r\n"\']+', '%1<you>')
  l = l:gsub('([Oo]ne[Dd]rive ?%- ?)[^\\/\r\n"\']+', '%1<removed>')
  l = l:gsub('7656119%d%d%d%d%d%d%d%d%d%d', '<removed>')
  l = l:gsub('[%w%.%-_+]+@[%w%-]+%.[%w%.%-]+', '<removed>')
  l = scrubIps(l)
  l = scrubIp6(l)
  if userPat then l = l:gsub(userPat, '<you>') end
  return l
end

-- The text with the player's details taken out, line by line. user: the Windows user name, if known.
function M.clean(text, user)
  local userPat = (type(user) == 'string' and #user >= 3) and anyCase(user) or nil
  local out = {}
  for _, l in ipairs(lines(text or '')) do out[#out + 1] = M.cleanLine(l, userPat) end
  return table.concat(out, '\n')
end

-- The last whole lines of text, at most bytes long.
function M.tail(text, bytes)
  text = text or ''
  if #text <= bytes then return text end
  local cut = text:sub(#text - bytes + 1)
  local nl = cut:find('\n', 1, true)
  return nl and cut:sub(nl + 1) or cut
end

-- The last n error / warning lines of beamng.log ('|E|' / '|W|' in its level column), oldest first.
function M.gameErrors(text, n)
  local out = {}
  for _, l in ipairs(lines(text or '')) do
    if l:find('|E|', 1, true) or l:find('|W|', 1, true) then
      out[#out + 1] = l
      if #out > n then table.remove(out, 1) end
    end
  end
  return out
end

-- ------------------------------------------------------------------ regions
-- BeamNG.Earth's status bar names the place in words; the stats and reports carry ISO 3166 codes. Subdivisions for
-- the countries the mod has (or plans) data for; elsewhere the country alone.
local SUB = {
  US = { Alabama = 'AL', Alaska = 'AK', Arizona = 'AZ', Arkansas = 'AR', California = 'CA', Colorado = 'CO',
    Connecticut = 'CT', Delaware = 'DE', ['District of Columbia'] = 'DC', Florida = 'FL', Georgia = 'GA', Hawaii = 'HI',
    Idaho = 'ID', Illinois = 'IL', Indiana = 'IN', Iowa = 'IA', Kansas = 'KS', Kentucky = 'KY', Louisiana = 'LA',
    Maine = 'ME', Maryland = 'MD', Massachusetts = 'MA', Michigan = 'MI', Minnesota = 'MN', Mississippi = 'MS',
    Missouri = 'MO', Montana = 'MT', Nebraska = 'NE', Nevada = 'NV', ['New Hampshire'] = 'NH', ['New Jersey'] = 'NJ',
    ['New Mexico'] = 'NM', ['New York'] = 'NY', ['North Carolina'] = 'NC', ['North Dakota'] = 'ND', Ohio = 'OH',
    Oklahoma = 'OK', Oregon = 'OR', Pennsylvania = 'PA', ['Rhode Island'] = 'RI', ['South Carolina'] = 'SC',
    ['South Dakota'] = 'SD', Tennessee = 'TN', Texas = 'TX', Utah = 'UT', Vermont = 'VT', Virginia = 'VA',
    Washington = 'WA', ['West Virginia'] = 'WV', Wisconsin = 'WI', Wyoming = 'WY', ['Puerto Rico'] = 'PR' },
  CA = { Alberta = 'AB', ['British Columbia'] = 'BC', Manitoba = 'MB', ['New Brunswick'] = 'NB',
    ['Newfoundland and Labrador'] = 'NL', ['Nova Scotia'] = 'NS', Ontario = 'ON', ['Prince Edward Island'] = 'PE',
    Quebec = 'QC', ['Québec'] = 'QC', Saskatchewan = 'SK', ['Northwest Territories'] = 'NT', Nunavut = 'NU', Yukon = 'YT' },
  AU = { ['New South Wales'] = 'NSW', Victoria = 'VIC', Queensland = 'QLD', ['South Australia'] = 'SA',
    ['Western Australia'] = 'WA', Tasmania = 'TAS', ['Northern Territory'] = 'NT', ['Australian Capital Territory'] = 'ACT' },
  DE = { ['Baden-Württemberg'] = 'BW', Bayern = 'BY', Bavaria = 'BY', Berlin = 'BE', Brandenburg = 'BB', Bremen = 'HB',
    Hamburg = 'HH', Hessen = 'HE', Hesse = 'HE', ['Mecklenburg-Vorpommern'] = 'MV', Niedersachsen = 'NI',
    ['Lower Saxony'] = 'NI', ['Nordrhein-Westfalen'] = 'NW', ['North Rhine-Westphalia'] = 'NW',
    ['Rheinland-Pfalz'] = 'RP', ['Rhineland-Palatinate'] = 'RP', Saarland = 'SL', Sachsen = 'SN', Saxony = 'SN',
    ['Sachsen-Anhalt'] = 'ST', ['Saxony-Anhalt'] = 'ST', ['Schleswig-Holstein'] = 'SH', ['Thüringen'] = 'TH',
    Thuringia = 'TH' },
  GB = { England = 'ENG', Scotland = 'SCT', Wales = 'WLS', ['Northern Ireland'] = 'NIR' },
}
local COUNTRY = {
  ['United States'] = 'US', ['United States of America'] = 'US', USA = 'US', Canada = 'CA', Mexico = 'MX',
  ['United Kingdom'] = 'GB', UK = 'GB', ['Great Britain'] = 'GB', Ireland = 'IE', Germany = 'DE', Deutschland = 'DE',
  France = 'FR', Spain = 'ES', ['España'] = 'ES', Portugal = 'PT', Italy = 'IT', Italia = 'IT', Netherlands = 'NL',
  ['The Netherlands'] = 'NL', Nederland = 'NL', Belgium = 'BE', Luxembourg = 'LU', Switzerland = 'CH', Austria = 'AT',
  ['Österreich'] = 'AT', Denmark = 'DK', Norway = 'NO', Sweden = 'SE', Finland = 'FI', Suomi = 'FI', Iceland = 'IS',
  Poland = 'PL', Polska = 'PL', Czechia = 'CZ', ['Czech Republic'] = 'CZ', Slovakia = 'SK', Hungary = 'HU',
  Slovenia = 'SI', Croatia = 'HR', Romania = 'RO', Bulgaria = 'BG', Greece = 'GR', Serbia = 'RS', Estonia = 'EE',
  Latvia = 'LV', Lithuania = 'LT', Ukraine = 'UA', Turkey = 'TR', ['Türkiye'] = 'TR', Russia = 'RU', Japan = 'JP',
  ['South Korea'] = 'KR', China = 'CN', Taiwan = 'TW', India = 'IN', Thailand = 'TH', Malaysia = 'MY',
  Singapore = 'SG', Indonesia = 'ID', Philippines = 'PH', Vietnam = 'VN', Australia = 'AU', ['New Zealand'] = 'NZ',
  Brazil = 'BR', Brasil = 'BR', Argentina = 'AR', Chile = 'CL', Colombia = 'CO', Peru = 'PE', ['South Africa'] = 'ZA',
  Morocco = 'MA', Egypt = 'EG', ['United Arab Emirates'] = 'AE', ['Saudi Arabia'] = 'SA', Israel = 'IL',
}

local function trim(s) return (tostring(s or ''):gsub('^%s+', ''):gsub('%s+$', '')) end

function M.region(place)
  if type(place) ~= 'table' then return nil end
  local c = COUNTRY[trim(place.country)]
  if not c then
    local code = trim(place.country):match('^(%u%u)$')
    c = code
  end
  if not c then return nil end
  local subs = SUB[c]
  local r = subs and subs[trim(place.region)]
  return r and (c .. '-' .. r) or c
end

-- ------------------------------------------------------------------ ids
-- Its own generator, so the game's math.random (and the traffic's fixed seeds in tests) are never touched. Seeded
-- from the clock, the high-resolution clock and a fresh table's address.
local st = nil
local function nextByte()
  if not st then
    local t = (os.clockhp and os.clockhp() or os.clock()) * 1e6
    local addr = tonumber(tostring({}):match('0x(%x+)') or '0', 16) or 0
    st = (os.time() * 7919 + math.floor(t) + addr) % 4294967296
  end
  st = (st * 1664525 + 1013904223) % 4294967296
  return math.floor(st / 16777216)
end
function M.hex32()
  local out = {}
  for i = 1, 16 do out[i] = string.format('%02x', nextByte()) end
  return table.concat(out)
end

return M
