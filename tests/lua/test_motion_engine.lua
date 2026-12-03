-- The player's carriageway and motion on the fake engine (engine_stub.lua): a spin and a U-turn into the oncoming
-- traffic. Before 0.5.1 the carriageway test used the body heading: the player dropped off the road model whenever
-- the body pointed backwards, every real car was handed back ("gone") and taken again a moment later (flicker), and
-- driving against the traffic the player was never on a carriageway at all (no swaps).
local S = {}

local function setup()
  local E = require('engine_stub')
  local config = require('hwTraffic/config')
  config.t.autoLoad = false
  config.t.worldTraffic = false     -- the takeover path (E.spawnTraffic); test_worldtraffic covers the game traffic
  local main = require('hwTraffic/main')
  main.onExtensionLoaded()
  E.player = E.newVehicle(vec3(1.8, 0, 0.5), vec3(0, 1, 0), 27)
  E.spawnTraffic(12)
  return E, main
end

local function step(E, main, n, each)
  for _ = 1, n do
    E.frame = E.frame + 1
    if each then each() end
    for _, v in pairs(E.vehicles) do
      if v.active then
        if v ~= E.player and v.ai == 'path' and v.aiSpeed then v.vel = v.dir * math.min(v.aiSpeed, 40) end
        v.pos = v.pos + v.vel * E.dt
      end
      if v.resetAt and E.frame >= v.resetAt then v.resetAt = nil; main.onVehicleResetted(v.id) end
    end
    main.onUpdate(E.dt, E.dt, E.dt)
  end
end

function S.spin_and_wrong_way_on_fake_engine()
  local E, main = setup()
  step(E, main, 30)
  T.ok(main.buildHere(8000, 3000), 'corridor built')
  step(E, main, 60 * 20)                                    -- 20 s driving north with the traffic
  local S2 = main.S
  T.ok(S2.onCorridor, 'on the corridor')
  local cw0 = S2.playerCw
  T.ok(S2.T.stats.promotions > 0, 'promotions before the spin: ' .. S2.T.stats.promotions)

  -- spin: the body turns at 6 rad/s for 3 s while the car slides on north at 22 m/s
  local gone0 = S2.T.stats.demGone or 0
  local off, changed, yaw = 0, 0, 0
  step(E, main, 60 * 3, function()
    yaw = yaw + 6 * E.dt
    E.player.dir = vec3(-math.sin(yaw), math.cos(yaw), 0)
    E.player.vel = vec3(0, 22, 0)
    if not S2.onCorridor then off = off + 1 end
    if S2.playerCw ~= cw0 then changed = changed + 1 end
  end)
  T.eq(off, 0, 'never off the corridor during the spin')
  T.eq(changed, 0, 'carriageway kept during the spin')
  T.eq((S2.T.stats.demGone or 0) - gone0, 0, 'no real car handed back as gone during the spin')
  T.ok(S2.playerMotion.vs > 15, 'motion along the road while spinning: ' .. S2.playerMotion.vs)

  -- U-turn: now driving south (against the traffic) on the same carriageway
  E.player.dir = vec3(0, -1, 0)
  E.player.vel = vec3(0, -25, 0)
  local offW = 0
  local promo0 = S2.T.stats.promotions
  step(E, main, 60 * 15, function() if not S2.onCorridor or S2.playerCw ~= cw0 then offW = offW + 1 end end)
  T.eq(offW, 0, 'driving against the traffic stays on its carriageway')
  T.ok(S2.playerMotion.vs < -20, 'signed motion along the carriageway: ' .. S2.playerMotion.vs)
  T.ok(S2.T.pm and S2.T.pm.sign == -1, 'travelling towards lower s')
  T.ok(S2.T.stats.promotions > promo0, string.format('oncoming cars promoted: %d', S2.T.stats.promotions - promo0))
  -- the real cars are the ones the player is driving into (lower s), not the ones left behind
  local ahead, behind = 0, 0
  for c in pairs(S2.T.real) do if c.s < S2.player.s then ahead = ahead + 1 else behind = behind + 1 end end
  -- (some stay real just behind: the model's cars brake for a wrong-way player and the player drives through
  -- the queue, so cars just passed are still in the bubble)
  T.ok(ahead >= 3, string.format('real cars ahead of the motion %d, behind %d', ahead, behind))
  print(string.format('      motion: promotions %d (wrong way %d), real ahead %d behind %d, misses %d',
    S2.T.stats.promotions, S2.T.stats.promotions - promo0, ahead, behind, S2.T.stats.misses))
end

return S
