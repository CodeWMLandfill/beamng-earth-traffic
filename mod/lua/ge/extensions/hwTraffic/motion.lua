-- hwTraffic motion: the player's motion vector, and how it is about to change. Pure Lua.
--
-- Tier choice (tiers.lua) works from where the player is GOING, not where the car is pointing: in a spin the body
-- turns while the car keeps sliding along the road, and driving against traffic the body points "backwards" along
-- the carriageway. So the state here is built from the velocity:
--   speed, direction of travel (velocity; the body heading only below motionMinSpeed_ms),
--   omega   how fast the direction of travel is turning now (rad/s, counter-clockwise +, smoothed),
--   omegaT  where that rate is heading: the steering input's steady turn while the tyres grip, the measured rate
--           while sliding (steering does little to the path then),
--   slip    angle between body and travel (0 = gripping, reversing counts as gripping backwards).
-- The steering sign is learned online (steering input x body yaw rate while gripping), so no assumption about
-- which way the game's steering_input is signed; until it is learned the steering is not used.
local config = require('hwTraffic/config')

local M = {}

local abs, sqrt, atan2, exp, min, max, pi = math.abs, math.sqrt, math.atan2, math.exp, math.min, math.max, math.pi

local function wrap(a)
  while a > pi do a = a - 2 * pi end
  while a < -pi do a = a + 2 * pi end
  return a
end
M.wrap = wrap

function M.new()
  return { speed = 0, vx = 0, vy = 0, dirX = 0, dirY = 1, hx = 0, hy = 1, omega = 0, omegaT = 0, slip = 0,
    reversing = false, steer = 0, steerSign = 0, calib = 0, angPrev = nil, hangPrev = nil, hrate = 0 }
end

-- m: state; dt: seconds since last update; vx, vy: world velocity; hx, hy: body forward; steer: input -1..1 or nil
function M.update(m, dt, vx, vy, hx, hy, steer)
  local v = config.v
  local sp = sqrt(vx * vx + vy * vy)
  local hl = sqrt(hx * hx + hy * hy)
  if hl > 1e-6 then hx, hy = hx / hl, hy / hl end
  m.vx, m.vy, m.speed, m.hx, m.hy = vx, vy, sp, hx, hy
  m.steer = steer or 0
  local moving = sp > v.motionMinSpeed_ms
  if moving then m.dirX, m.dirY = vx / sp, vy / sp else m.dirX, m.dirY = hx, hy end
  if not dt or dt <= 0 then return m end
  local ang, hang = atan2(vy, vx), atan2(hy, hx)
  -- rates of the travel direction and of the body (raw, then smoothed)
  local rate, hrate = 0, 0
  if moving and m.angPrev then rate = wrap(ang - m.angPrev) / dt end
  if m.hangPrev then hrate = wrap(hang - m.hangPrev) / dt end
  m.angPrev = moving and ang or nil
  m.hangPrev = hang
  local a = 1 - exp(-dt / v.motionSmooth_s)
  m.omega = m.omega + (rate - m.omega) * a
  m.hrate = m.hrate + (hrate - m.hrate) * a
  -- slip: body vs travel; travelling backwards (reversing, or after a 180) is gripping the other way round
  local slip = moving and abs(wrap(ang - hang)) or 0
  m.reversing = slip > pi / 2
  if m.reversing then slip = pi - slip end
  m.slip = slip
  -- learn the steering sign while gripping and turning: sum of steer x body yaw rate (forward), decaying slowly
  local st = m.steer
  -- (gripping = small slip AND body turning with the travel direction; a spin passes through small slip too)
  if moving and sp > 5 and slip < 0.08 and abs(st) > 0.05 and not m.reversing and abs(m.hrate - m.omega) < 0.2 then
    m.calib = m.calib * (1 - min(1, dt / 60)) + st * m.hrate * dt
    if abs(m.calib) > v.steerCalib then m.steerSign = m.calib > 0 and 1 or -1 end
  end
  -- target rate: steady turn from the steering while gripping (limited by tyre grip), the measured rate while sliding
  local grip = 1 - (slip - v.gripSlip_rad) / v.gripFade_rad
  grip = max(0, min(1, grip))
  local ss = 0
  if m.steerSign ~= 0 and moving then
    ss = m.steerSign * st * min(sp * v.steerCurvMax, v.latAccMax_ms2 / max(sp, 1))
    if m.reversing then ss = -ss end
  end
  m.omegaT = grip * ss + (1 - grip) * m.omega
  return m
end

-- The motion in a road frame at the player's position: tangent (tx, ty) and road curvature kappa (rad/m,
-- counter-clockwise +). Returns vs (along the road, signed), vl (to the right of travel, the frame of micro's lat),
-- and the turn rates of the travel direction relative to the road, in that frame (+ = turning right).
function M.roadFrame(m, tx, ty, kappa)
  local vs = m.vx * tx + m.vy * ty
  local vl = m.vx * ty - m.vy * tx           -- right of travel is (ty, -tx)
  local follow = vs * (kappa or 0)
  return vs, vl, -(m.omega - follow), -(m.omegaT - follow)
end

-- Path in the road frame, sampled every dt for H seconds: returns arrays ts, ss, ls (s and lat offsets from now).
-- The rate eases from omega to omegaT over motionTau_s; the total turn is capped at maxTurn_rad (a car does not
-- U-turn on a motorway, and the prediction is unreliable that far out anyway). Speed is held.
function M.path(vs, vl, omega, omegaT, H, dt, out)
  local v = config.v
  out = out or {}
  local ts, ss, ls = out.ts or {}, out.ss or {}, out.ls or {}
  out.ts, out.ss, out.ls = ts, ss, ls
  local speed = sqrt(vs * vs + vl * vl)
  local ang0 = atan2(vl, vs)
  local ang, s, l, t = ang0, 0, 0, 0
  local n = 1
  ts[1], ss[1], ls[1] = 0, 0, 0
  local cap = v.maxTurn_rad
  while t < H - 1e-9 do
    local om = omegaT + (omega - omegaT) * exp(-(t + dt / 2) / v.motionTau_s)
    local a1 = ang + om * dt
    if a1 - ang0 > cap then a1 = ang0 + cap elseif a1 - ang0 < -cap then a1 = ang0 - cap end
    local am = (ang + a1) / 2
    s = s + speed * math.cos(am) * dt
    l = l + speed * math.sin(am) * dt
    ang = a1
    t = t + dt
    n = n + 1
    ts[n], ss[n], ls[n] = t, s, l
  end
  for i = n + 1, #ts do ts[i], ss[i], ls[i] = nil, nil, nil end
  out.n = n
  return out
end

return M
