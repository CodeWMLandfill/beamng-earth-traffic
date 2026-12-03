-- Aidan 2026-12-03: "add standard beam traffic outside of the highways when enabled". The game's own traffic runs on
-- every road that is not one of our highways (worldtraffic.lua): it shares the 10 physics cars with our soft bodies
-- (the mod first on highways), its cars are never taken over, and one that drives onto our highway is respawned by
-- the game at a hidden moment (pinned into our model like the player until then).
local config = require('hwTraffic/config')
local corridor = require('hwTraffic/corridor')
local worldtraffic = require('hwTraffic/worldtraffic')

local S = {}

function S.budget_shares_the_physics_cap()
  local v = { physicsCap = 10, worldMax = 8, worldNearHighway = 2, realSlots = 10 }
  T.eq(worldtraffic.worldTarget(v, false, 0), 8, 'away from highways: worldMax')
  T.eq(worldtraffic.worldTarget(v, false, 5), 5, 'our soft bodies still bound off the highway leave 5')
  T.eq(worldtraffic.worldTarget(v, true, 0), 2, 'on a highway: at most worldNearHighway')
  T.eq(worldtraffic.worldTarget(v, true, 9), 1, 'nine soft bodies wanted: one left for the game')
  T.eq(worldtraffic.worldTarget(v, true, 12), 0, 'never below zero')
  T.eq(worldtraffic.ourCap(v, 0), 10, 'no game cars active: all of realSlots')
  T.eq(worldtraffic.ourCap(v, 3), 7, 'three game cars active: seven soft bodies')
  T.eq(worldtraffic.ourCap(v, 14), 0, 'never below zero')
  v.realSlots = 6
  T.eq(worldtraffic.ourCap(v, 1), 6, 'realSlots still the most')
end

function S.on_highway_only_along_its_lanes()
  local cw = T.straightCorridor(4000, 3, {})
  local cor = corridor.new('test', 'test')
  corridor.add(cor, cw)
  T.eq((worldtraffic.onHighway(cor, 1000, 2, 1, 0)), 'test', 'in the lanes, heading along')
  T.eq((worldtraffic.onHighway(cor, 1000, -3, -1, 0)), 'test', 'the other way along (wrong way) still counts')
  T.eq(worldtraffic.onHighway(cor, 1000, 0, 0, 1), nil, 'a road crossing it (bridge or junction)')
  T.eq(worldtraffic.onHighway(cor, 1000, 25, 1, 0), nil, 'a frontage road 25 m beside it')
  T.eq(worldtraffic.onHighway(cor, 5000, 0, 1, 0), nil, 'past its end')
end

-- the fake engine: the game's traffic starts off; setupTraffic spawns three cars: one on a side road, one on our
-- northbound lanes just ahead of the player (in view), one on the southbound lanes far behind him (hidden)
function S.game_traffic_runs_beside_ours_on_fake_engine()
  local E = require('engine_stub')
  local diag = require('hwTraffic/diag')
  config.t.autoLoad = false
  config.t.worldTraffic = true
  local main = require('hwTraffic/main')
  local real = require('hwTraffic/real')
  local list, state, calls = {}, 'off', { setup = 0, amount = {}, tele = {}, removed = {}, deactivate = 0, delete = 0 }
  local side, ahead, behind
  local function move(veh, x, y, dx, dy, sp)
    veh.pos = vec3(x, y, 0.5); veh.dir = vec3(dx, dy, 0); veh.vel = vec3(dx, dy, 0) * sp
  end
  gameplay_traffic.getState = function() return state end
  gameplay_traffic.getTrafficList = function() return list end
  gameplay_traffic.setupTraffic = function(n)
    calls.setup = calls.setup + 1
    calls.setupN = n
    side = E.newVehicle(vec3(400, 1000, 0.5), vec3(1, 0, 0), 0)
    ahead = E.newVehicle(vec3(1.8, 100, 0.5), vec3(0, 1, 0), 27)
    behind = E.newVehicle(vec3(-25, -2500, 0.5), vec3(0, -1, 0), 27)
    list[#list + 1] = side.id; list[#list + 1] = ahead.id; list[#list + 1] = behind.id
    state = 'on'
  end
  gameplay_traffic.setActiveAmount = function(n) calls.amount[#calls.amount + 1] = n end
  gameplay_traffic.forceTeleport = function(id)
    calls.tele[id] = (calls.tele[id] or 0) + 1
    move(E.vehicles[id], 600, 3000, 1, 0, 0)        -- the game puts it on some other road
  end
  gameplay_traffic.removeTraffic = function(id)
    calls.removed[id] = true
    for i, x in ipairs(list) do if x == id then table.remove(list, i); break end end
  end
  gameplay_traffic.deactivate = function() calls.deactivate = calls.deactivate + 1; state = 'off' end
  gameplay_traffic.deleteVehicles = function() calls.delete = calls.delete + 1; list = {} end

  main.onExtensionLoaded()
  E.player = E.newVehicle(vec3(1.8, 0, 0.5), vec3(0, 1, 0), 27)
  local worst, pinnedSeen, smuggled = 0, false, nil
  for f = 1, 60 * 60 do
    E.frame = f
    local dt = E.dt
    for _, v in pairs(E.vehicles) do
      if v.active then
        if v ~= E.player and v.ai == 'path' and v.aiSpeed then v.vel = v.dir * math.min(v.aiSpeed, 40) end
        v.pos = v.pos + v.vel * dt
      end
      if v.resetAt and f >= v.resetAt then v.resetAt = nil; main.onVehicleResetted(v.id) end
    end
    if f == 30 then T.ok(main.buildHere(8000, 3000), 'corridor built: ' .. tostring(main.S.status)) end
    -- one of our own pool cars slips into the game's list (its pooling): it must come out again
    if f == 1800 and #real.pool > 0 then smuggled = real.pool[1].vid; list[#list + 1] = smuggled end
    main.onUpdate(dt, dt, dt)
    local nReal = 0
    for _ in pairs(main.S.T.real) do nReal = nReal + 1 end
    worst = math.max(worst, nReal + worldtraffic.active)
    if worldtraffic.guests[ahead and ahead.id or -1] then pinnedSeen = true end
  end
  for name, t in pairs(diag.timers) do T.eq(t.errors or 0, 0, 'no errors in ' .. name) end
  T.eq(calls.setup, 1, 'the game traffic started once')
  T.eq(calls.setupN, config.v.worldMax, 'with worldMax cars')
  T.ok(main.S.onCorridor, 'player on the corridor')
  for _, x in ipairs({ side, ahead, behind }) do T.ok(not real.byVid[x.id], 'the game cars are never taken over') end
  T.ok(calls.tele[behind.id], 'the hidden car on our highway was sent elsewhere')
  T.ok(not calls.tele[side.id], 'the side-road car stays')
  T.ok(not calls.tele[ahead.id], 'the car in view just ahead is not teleported away in front of the player')
  T.ok(pinnedSeen, 'the car ahead is pinned into our model')
  local g = worldtraffic.guests[ahead.id]
  T.ok(g and g.car.tier == 'player' and g.car.pinned, 'pinned like the player: never drawn or promoted')
  local inModel = false
  for _, c in ipairs(main.S.W.mic[g.cwId].cars) do if c == g.car then inModel = true end end
  T.ok(inModel, 'model cars see it')
  T.eq(calls.amount[#calls.amount], config.v.worldNearHighway, 'on the highway the game keeps worldNearHighway')
  T.ok(worst <= config.v.physicsCap, 'soft bodies + game cars never above the cap: ' .. worst)
  T.ok(real.stats.binds > 0, 'our soft bodies still bound: ' .. real.stats.binds)
  T.ok(smuggled and calls.removed[smuggled], 'our own car taken out of the game list again')
  T.ok(main.uiState().world.state == 'on', 'the Traffic tab shows it')
  -- mod off: the game traffic we started is removed, no guest is left in the model
  local W = main.S.W
  main.setEnabled(false)
  T.eq(calls.deactivate, 1, 'deactivated on mod off'); T.eq(calls.delete, 1, 'and deleted')
  for _, id in ipairs(W.cor.order) do
    for _, c in ipairs(W.mic[id].cars) do T.ok(not c.guest, 'no guest left behind') end
  end
  T.eq(worldtraffic.state, 'idle', 'idle again')
  main.setEnabled(true)
end

return S
