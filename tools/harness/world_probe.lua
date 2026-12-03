-- Game traffic off the highways (PR #26 worldtraffic.lua; owner 2026-12-03: "I'm worried it might also randomly spawn
-- on the highways our mod is controlling"). One chunk for the harness `lua {code}` command; changes nothing.
--   state, list, active        the game's traffic: its state, cars listed, cars active (physics running)
--   bound, physics             our bound soft bodies; physics = bound + the game's active cars (cap: 10)
--   onHw, onHwLong             game cars on one of our carriageways now / for over 3 s; onHwNear: of those, < 400 m
--   ours                       game-listed cars that are ours (must be 0)
--   nearest                    the nearest active game car to the player (m)
--   wt                         worldtraffic.summary() and its stats (respawned, pinned, unlisted, apiMissing)
local P = function(n) return package.loaded['hwTraffic/' .. n] end
local main = rawget(_G, 'hwTraffic_main')
local S = main and main.S
local world, real, wt = P('world'), P('real'), P('worldtraffic')
local pv = world and world.playerVehicle()
if not (S and pv) then return { err = 'no mod or player' } end
local pp = pv:getPosition()
local g = rawget(_G, 'gameplay_traffic')
local out = { cor = S.cor and S.cor.name, onC = S.onCorridor, beside = S.beside, t = world.now() }
if not g then out.err = 'no gameplay_traffic'; return out end
local okS, st = pcall(function() return g.getState and g.getState() end)
out.state = okS and st or ('err ' .. tostring(st))
local okL, list = pcall(function() return g.getTrafficList() end)
list = okL and list or {}
out.list = #list
local active, ours, onHw, onHwLong, onHwNear, nearest = 0, 0, 0, 0, 0, nil
local mem = rawget(_G, '__hwtWorldSeen') or {}
rawset(_G, '__hwtWorldSeen', mem)
local seen, now, hw = {}, world.now(), {}
for _, id in ipairs(list) do
  if real and (real.byVid[id] or (real.byTrailer and real.byTrailer[id])) then ours = ours + 1 end
  local veh = world.getObj(id)
  if veh and id ~= pv:getId() then
    local okA, a = pcall(function() return veh:getActive() end)
    if not okA or a then
      active = active + 1
      local p = veh:getPosition()
      local d = math.sqrt((p.x - pp.x) ^ 2 + (p.y - pp.y) ^ 2)
      if not nearest or d < nearest then nearest = d end
      if wt and S.cor then
        local dir = veh:getDirectionVector()
        local cw, s = wt.onHighway(S.cor, p.x, p.y, dir.x, dir.y)
        if cw then
          onHw = onHw + 1
          seen[id] = true
          mem[id] = mem[id] or now
          if now - mem[id] > 3 then onHwLong = onHwLong + 1 end
          if d < 400 then onHwNear = onHwNear + 1 end
          hw[#hw + 1] = { id = id, cw = cw, s = math.floor(s), d = math.floor(d), since = math.floor((now - mem[id]) * 10) / 10 }
        end
      end
    end
  end
end
for id in pairs(mem) do if not seen[id] then mem[id] = nil end end
local bound = 0
for _, e in ipairs(real and real.pool or {}) do if e.state == 'bound' or e.state == 'binding' then bound = bound + 1 end end
out.active, out.ours, out.onHw, out.onHwLong, out.onHwNear = active, ours, onHw, onHwLong, onHwNear
out.hw = hw
out.nearest = nearest and math.floor(nearest)
out.bound, out.physics = bound, bound + active
out.vehicles = be:getObjectCount()
if wt then
  local okW, sm = pcall(wt.summary)
  out.wt = okW and sm or tostring(sm)
  out.wtStats = wt.stats
end
local diag = P('diag')
local errs = 0
for _, t in pairs(diag and diag.timers or {}) do errs = errs + (t.errors or 0) end
out.errors = errs
return out
