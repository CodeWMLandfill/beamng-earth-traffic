-- hwTrafficVE: the vehicle-Lua half of hwTraffic. Loaded on every vehicle the mod takes over:
--   veh:queueLuaCommand('extensions.load("hwTrafficVE")')
-- prime(speed, gear, flip, spin, brake): make a just-teleported car drivable at speed in the same step, to stop
-- spin-outs: release the parking brake, pick a gear, spin each wheel up to rolling speed with a one-step tangential
-- force on its tread nodes (balanced so the body gets no second push). Idea from BeamNG.Earth spawnMotion.lua (MIT).
-- Several calls are UNVERIFIED and pcall'd; the result goes back to GE (hwTraffic_main.onPrime) for the swap log:
--   input.event('parkingbrake', 0, FILTER_DIRECT), controller.mainController.shiftToGearIndex(n)
-- The wheel-spin sign is the open question from the swap study: probe P1 compares flip = false / true via slip().
local M = {}

local primeLog = {}

local function nodeIds(wid, w)
  local out, seen = {}, {}
  local function add(t)
    if type(t) ~= 'table' then return end
    for _, x in pairs(t) do
      local id = tonumber(type(x) == 'table' and (x.cid or x.id) or x)
      if id and not seen[id] then seen[id] = true; out[#out + 1] = id end
    end
  end
  add(w.treadNodes); add(w.nodes)
  local dw = v and v.data and v.data.wheels and v.data.wheels[wid]
  if dw then add(dw.treadNodes); add(dw.nodes) end
  return out
end

local function spinWheels(speed, flip)
  local dt = 1 / ((tonumber(physicsFPS) or 2000))
  local dir, upv = obj:getDirectionVector(), obj:getDirectionVectorUp()
  local bv = obj:getVelocity()
  local done = 0
  for wid, w in pairs(wheels.wheels or {}) do
    local r, n1, n2 = tonumber(w.radius), tonumber(w.node1), tonumber(w.node2)
    if r and r > 0.08 and n1 and n2 then
      local p1, p2 = vec3(obj:getNodePosition(n1)), vec3(obj:getNodePosition(n2))
      local axis = (p2 - p1):normalized()
      local c = (p1 + p2) * 0.5
      local rows, bottom, bottomScore = {}, nil, math.huge
      for _, id in ipairs(nodeIds(wid, w)) do
        if id ~= n1 and id ~= n2 then
          local rel = vec3(obj:getNodePosition(id)) - c
          rel = rel - axis * rel:dot(axis)
          local rl = rel:length()
          if rl > r * 0.35 and rl < r * 1.6 then
            rows[#rows + 1] = { id = id, rel = rel, rl = rl }
            local sc = rel:dot(upv)
            if sc < bottomScore then bottom, bottomScore = rel, sc end
          end
        end
      end
      if #rows >= 6 and bottom then
        -- rolling without slip: the contact patch moves backwards relative to the body
        local sign = axis:cross(bottom):dot(dir) >= 0 and -1 or 1
        if flip then sign = -sign end
        local forces, mean = {}, vec3(0, 0, 0)
        for _, nd in ipairs(rows) do
          local t = axis:cross(nd.rel):normalized() * sign
          local nv = vec3(obj:getNodeVelocityVectorXYZ(nd.id))
          local cur = (nv - bv):dot(t)
          local want = speed * nd.rl / r
          local f = t * (obj:getNodeMass(nd.id) * (want - cur) / dt)
          forces[#forces + 1] = { id = nd.id, f = f }
          mean = mean + f
        end
        mean = mean / #forces
        for _, x in ipairs(forces) do
          local f = x.f - mean
          obj:applyForceVector(x.id, float3(f.x, f.y, f.z))
        end
        done = done + 1
      end
    end
  end
  return done
end

-- Gear for a car that lands rolling at `speed` m/s. v0.3 always asked for gear 1: at motorway speed that is far
-- over the rev limit and the engine braking locks the driven wheels; rear-drive cars then slide round 90 degrees
-- right after the swap (Aidan's video, 0.4.1). Pick a gear by speed out of the gearbox's forward gears instead
-- (top gear from 30 m/s), and let the car's own shifting take over from there. nil = leave the gear alone.
function M.gearFor(speed)
  local n
  local ok = pcall(function()
    local gb = powertrain and powertrain.getDevice and powertrain.getDevice('gearbox')
    if gb then
      n = tonumber(gb.maxGearIndex)
      if not n and type(gb.gearRatios) == 'table' then
        n = 0
        for k in pairs(gb.gearRatios) do if tonumber(k) and k > n then n = k end end
      end
    end
  end)
  if not ok or not n or n < 1 then return nil end
  return M.gearIndexFor(speed, n)
end

function M.gearIndexFor(speed, nGears)
  speed = tonumber(speed) or 0   -- 2026-12-03 drives: logged "bad argument #2 to 'max' (number expected, got nil)"
  local g = math.ceil(nGears * math.max(0, speed) / 30)
  return math.max(1, math.min(nGears, g))
end

function M.prime(speed, gear, flip, spin, brake)
  speed = tonumber(speed) or 0
  primeLog = {}
  local function try(name, fn)
    local ok, res = pcall(fn)
    primeLog[#primeLog + 1] = name .. '=' .. (ok and tostring(res) or ('ERR ' .. tostring(res)))
  end
  if brake ~= false then
    try('parkingbrake', function() input.event('parkingbrake', 0, FILTER_DIRECT); return true end)
    try('brake', function() input.event('brake', 0, FILTER_DIRECT); return true end)
  end
  if gear then
    try('gear', function()
      local g = gear
      if g == 'match' then g = M.gearFor(speed) end
      if not g then return 'skip' end
      controller.mainController.shiftToGearIndex(g)
      return g
    end)
  end
  if spin ~= false and speed > 0.5 then
    try('wheels', function() return spinWheels(speed, flip) end)
  end
  obj:queueGameEngineLua(string.format('if hwTraffic_main then hwTraffic_main.onPrime(%d, %q) end',
    obj:getId(), table.concat(primeLog, ' ')))
end

-- slip check that does not depend on any sign convention: the lowest node of each wheel should be nearly still in
-- the world when the wheel rolls. Reports the worst wheel's contact-node speed (m/s) to GE.
local function contactSlip()
  local worst = 0
  local upv = obj:getDirectionVectorUp()
  for wid, w in pairs(wheels.wheels or {}) do
    local best, bestScore = nil, math.huge
    for _, id in ipairs(nodeIds(wid, w)) do
      local sc = vec3(obj:getNodePosition(id)):dot(upv)
      if sc < bestScore then best, bestScore = id, sc end
    end
    if best then
      local s = vec3(obj:getNodeVelocityVectorXYZ(best)):length()
      if s > worst then worst = s end
    end
  end
  return worst
end

function M.slip(tag)
  local ok, s = pcall(contactSlip)
  obj:queueGameEngineLua(string.format('if hwTraffic_main then hwTraffic_main.onSlip(%d, %s, %.3f) end', obj:getId(),
    string.format('%q', tostring(tag or '')), ok and s or -1))
end

function M.lights(on)
  pcall(function() electrics.setLightsState(on and 1 or 0) end)
end

-- couple(on): hitch (true) or unhitch (false) a semi's trailer (our own pool, fleet.lua). UNVERIFIED function names,
-- each tried if it exists; what ran goes back to GE (hwTraffic_main.onCouple) for the swap log.
-- 0.9.3 (owner, again: "Semis still aren't attached"): the game's auto coupling catches only within the coupler's
-- own radius (us_semi fifth wheel: couplerRadius 0.1 m) and only on a vehicle with an active coupler, so a trailer
-- set down a few cm off never latched. Now every coupler node of this vehicle (fifth wheel / kingpin tags) is asked to
-- attach with a 1.5 m catch radius, and again for a few seconds (M.updateGFX), on the tractor and on the trailer.
M.CATCH_M = 1.5
local catchT = 0
local function attachWide()
  local nodes = v and v.data and v.data.nodes
  local n = 0
  if type(nodes) ~= 'table' then return 0 end
  for _, nd in pairs(nodes) do
    if type(nd) == 'table' and nd.cid and type(nd.couplerTag) == 'string' and nd.couplerTag:lower():find('fifth')
      and not nd.couplerWeld then
      local ok = pcall(obj.attachCoupler, obj, nd.cid, nd.couplerTag, nd.couplerStrength or 1000000, M.CATCH_M,
        nd.couplerLockRadius or 0.025, nd.couplerLatchSpeed or 0.3, nd.couplerTargets or 0)
      if ok then n = n + 1 end
    end
  end
  return n
end

function M.updateGFX(dt)
  if catchT > 0 then
    catchT = catchT - dt
    if math.floor((catchT + dt) / 0.5) ~= math.floor(catchT / 0.5) then attachWide() end
  end
end

function M.couple(on)
  local did = {}
  if on then
    local n = attachWide()
    catchT = 4
    did[#did + 1] = 'attachCoupler x' .. n .. ' (' .. M.CATCH_M .. ' m)'
  else
    catchT = 0
  end
  local bs = rawget(_G, 'beamstate')
  local names = on and { 'activateAutoCoupling' } or { 'disableAutoCoupling', 'detachCouplers' }
  for _, n in ipairs(names) do
    if bs and type(bs[n]) == 'function' then
      local ok = pcall(bs[n])
      did[#did + 1] = n .. (ok and '' or ' (error)')
    end
  end
  local msg = #did > 0 and table.concat(did, ', ') or 'no coupling function'
  obj:queueGameEngineLua(string.format('if hwTraffic_main and hwTraffic_main.onCouple then hwTraffic_main.onCouple(%d, %q) end',
    obj:getId(), msg))
end

-- couplerInfo(): where this vehicle's hitch is, for a semi's trailer to be put exactly on the tractor's fifth wheel
-- (0.8.2, owner: "semi trucks not latched to trailer": the trailer was placed by a fixed overlap guess, often too far
-- for the auto coupling to catch). A tractor reports its coupler node (couplerTag, a fifth wheel first), a trailer
-- the node that couples to it (tag). Along / up offsets from the vehicle's position, in its own heading.
function M.couplerInfo()
  local best, bestKind, score = nil, nil, -1
  local nodes = v and v.data and v.data.nodes
  if type(nodes) == 'table' then
    for _, n in pairs(nodes) do
      if type(n) == 'table' and n.cid then
        local tag, ctag = n.tag, n.couplerTag
        local kind, sc = nil, -1
        if type(ctag) == 'string' then kind, sc = 'coupler', ctag:lower():find('fifth') and 3 or 1
        elseif type(tag) == 'string' then kind, sc = 'hitch', tag:lower():find('fifth') and 2 or 0 end
        if kind and sc > score then best, bestKind, score = n.cid, kind, sc end
      end
    end
  end
  local along, up, tagName = nil, nil, nil
  if best then
    local ok = pcall(function()
      local p = obj:getNodePosition(best)
      local d, u = obj:getDirectionVector(), obj:getDirectionVectorUp()
      along = p.x * d.x + p.y * d.y + p.z * d.z
      up = p.x * u.x + p.y * u.y + p.z * u.z
    end)
    if not ok then along = nil end
    local n = nodes[best] or {}
    tagName = n.couplerTag or n.tag
  end
  obj:queueGameEngineLua(string.format(
    'if hwTraffic_main and hwTraffic_main.onCouplerInfo then hwTraffic_main.onCouplerInfo(%d, %s, %s, %q, %q) end',
    obj:getId(), along and string.format('%.3f', along) or 'nil', up and string.format('%.3f', up) or 'nil',
    tostring(bestKind), tostring(tagName)))
end

-- probe P5 / P6: the AI's state for the debug window
function M.aiReport(tag)
  local ok, st = pcall(function() return ai.getState and ai.getState() or {} end)
  local mode = ok and st and (st.mode or st.aiMode) or '?'
  obj:queueGameEngineLua(string.format('if hwTraffic_main then hwTraffic_main.onAiReport(%d, %q, %q) end', obj:getId(),
    tostring(tag or ''), tostring(mode)))
end

return M
