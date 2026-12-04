-- Crash-hold probe (bug-hunt suite G6, 2026-12-03; owner: crashed-into cars "should only be swapped out as a last
-- ditch cause or once the player has left the area"). Two modes, chosen by the first line the harness prepends:
--   CRASH_MODE = 'kick'   the nearest bound soft body 20-200 m from the player is thrown sideways at 25 m/s (into
--                         the barrier or the next lane); its vid is kept in _G.__hwtCrash
--   CRASH_MODE = 'look'   where that car is now: still bound, wrecked flag, damage, distance to the player
local P = function(n) return package.loaded['hwTraffic/' .. n] end
local world, real = P('world'), P('real')
local pv = world and world.playerVehicle()
if not (real and pv) then return { err = 'no mod or player' } end
local pp = pv:getPosition()
local mode = rawget(_G, 'CRASH_MODE') or 'look'
if mode == 'kick' then
  local best, bd
  for _, e in ipairs(real.pool) do
    if e.state == 'bound' and not e.trailer then
      local v = world.getObj(e.vid)
      if v then
        local p = v:getPosition()
        local d = math.sqrt((p.x - pp.x) ^ 2 + (p.y - pp.y) ^ 2)
        if d > 20 and d < 200 and (not bd or d < bd) then best, bd = e, d end
      end
    end
  end
  if not best then return { done = false, kicked = false, why = 'no soft body 20-200 m away' } end
  local v = world.getObj(best.vid)
  local d = v:getDirectionVector()
  local side = vec3(d.y, -d.x, 0):normalized()                  -- to its right
  local dir = (vec3(d.x, d.y, 0):normalized() * 0.5 + side):normalized()
  -- one velocity kick on the whole vehicle. 2026-12-03: the vehicle-Lua obj:applyClusterVelocityScaleAdd does not
  -- exist (beamng.log "attempt to call method ... (a nil value)"); the GE object's method of that name is tried, and
  -- the car's breakgroups are broken too so that it is a wreck either way (damage well over the wreck threshold)
  local how = {}
  local ok, err = pcall(function()
    v:applyClusterVelocityScaleAdd(v:getRefNodeId(), 1, dir.x * 25, dir.y * 25, 0)
  end)
  how.geKick = ok or tostring(err)
  pcall(function() v:queueLuaCommand('beamstate.breakAllBreakgroups()') end)
  how.broke = true
  local vel = v:getVelocity()
  rawset(_G, '__hwtCrash', { vid = best.vid, car = best.car, t = world.now(), d0 = bd })
  return { done = true, kicked = true, how = how, vid = best.vid, dist = bd,
    speed0 = math.sqrt(vel.x ^ 2 + vel.y ^ 2) }
end
local c = rawget(_G, '__hwtCrash')
if not c then return { err = 'nothing kicked' } end
local e = real.byVid[c.vid]
local v = world.getObj(c.vid)
-- the pool re-binds vehicles to other model cars: only the same model car counts as held
local same = e and e.car == c.car
local out = { vid = c.vid, since = world.now() - c.t, state = e and e.state, same = same,
  bound = same and e.state == 'bound' or false }
out.wrecked = e and e.car and e.car.wrecked ~= nil
local o = rawget(_G, 'map') and map.objects and map.objects[c.vid]
out.damage = o and o.damage
if v then
  local p = v:getPosition()
  out.dist = math.sqrt((p.x - pp.x) ^ 2 + (p.y - pp.y) ^ 2)
  local vel = v:getVelocity()
  out.speed = math.sqrt(vel.x ^ 2 + vel.y ^ 2)
  local d = v:getDirectionVector()
  out.lateral = math.abs(vel.x * d.y - vel.y * d.x)       -- the kick worked if this is over ~10 m/s just after
end
out.carV = e and e.car and e.car.v
return out
