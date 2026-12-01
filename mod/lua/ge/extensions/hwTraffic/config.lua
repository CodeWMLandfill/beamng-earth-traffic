-- hwTraffic config: every tunable number and every debug toggle in one table, so the debug window can show and
-- change all of them. Values follow the v1 plan (Traffic mod v1: programming plan, 2026-12-01).
local M = {}

M.VERSION = '0.6.0'

-- Master switch. false = the mod does nothing at all: no corridor, no model, no swaps, no puppets or impostors, no
-- debug window or overlays, and the game's own traffic is left alone. Saved in config.json, so it stays off across
-- restarts. Change it with main.setEnabled (the "Traffic: On/Off" UI app, the Overview tab, or the console:
-- hwTraffic_main.setEnabled(false/true)), not by writing it directly: turning off has to hand the traffic back.
M.modEnabled = true

-- Tunables. Units in the names: _s seconds, _m metres, _ms m/s (speeds) unless noted, _kmh, _vkl (veh/km/lane).
M.v = {
  -- real cars (tier 1)
  realSlots = 10,
  promoteHorizonFree_s = 7.0,     -- promote this early while slots are free (v1: 5)
  promoteHorizonBusy_s = 4.0,     -- ... and this early when more than busyCount cars are close (v1: 3)
  busyCount = 7,
  forceAt_s = 2.0,                -- swap anyway (even in view) at this reach time (v1: 1)
  -- safety bubble round the player: a model car in the player's lane or the next one, closer than
  -- bubbleBase_m + closing speed x bubbleTime_s, MUST be real. It goes first, ignores the hidden-moment rule, may
  -- take the slot of any real car outside the bubble at once, and up to bubblePromotionsPerFrame swap per frame.
  bubbleAhead_m = 35, bubbleBehind_m = 20, bubbleTime_s = 2.5, bubblePromotionsPerFrame = 3,
  realSpacing_m = 2.0,            -- a swap-in needs this much clear road ahead and behind (other vehicles, player)
  realSideGap_m = 0.6,            -- ... and this much beside it
  hiddenDist_m = 30,              -- a swap farther than this counts as hidden
  incumbentBonus_s = 0.3,
  minResidency_s = 0.5,
  demoteAt_s = 9.0,               -- a real car may be demoted once its reach time passes this (v1: 6)
  behindWeight = 0.5,             -- reach-time weight for cars behind (plan: x2 on reach time)
  vMargin_ms = 4.0,
  contactGap_m = 12.0,
  laneChange_s = 3.0,
  candidateRange_m = 600,
  maxPromotionsPerFrame = 1,
  standby = 2,                    -- real vehicles kept active + reset out of sight, ready for an instant swap
  -- which real vehicle stands in for which model car (match.lua, 0.6). Cost = body (0 same variant, 1 same type,
  -- 3 near, 4-8 other types, never for a semi and anything else) + size + paint; above matchMaxCost the swap waits
  matchMaxCost = 4.0,
  matchLenWeight = 1.0,           -- per metre of length difference
  matchHeightWeight = 2.0,        -- per metre of height difference (what reads first)
  matchColourWeight = 0.8,        -- per unit of RGB distance (0..1.7)
  matchRepeatBonus = 1.0,         -- the vehicle that stood in for this car last time
  matchParkedPenalty = 0.5,       -- a parked vehicle needs 2-3 frames to wake (standby is instant)
  -- our own pool of real vehicles (fleet.lua): spawned when the mod turns on, deleted when it turns off
  poolSize = 17,                  -- vehicles in our pool (POOL shares; each kind keeps at least one); 11..40
  matchSemiMismatch = 20,         -- cost of a semi for a car or a car for a semi: only ever taken when forced
  poolSpawnGap_s = 0.5,           -- one spawn at a time (a spawn stalls the game 0.2-1 s)
  semiOverlap_m = 2.4,            -- how far the trailer's front sits over the tractor (hitch geometry, tune in game)
  -- the player's motion (motion.lua) and how tiers use it: everything follows the motion vector, not the heading
  motionMinSpeed_ms = 1.5,        -- below this the body heading stands in for the direction of travel
  motionSmooth_s = 0.15,          -- smoothing of the measured turn rates
  motionTau_s = 0.6,              -- the turn rate eases from the measured one to the steering's over this time
  maxTurn_rad = 1.2,              -- predicted path turns at most this much in total
  steerCurvMax = 0.12,            -- full steering = this curvature (1/m) at low speed ...
  latAccMax_ms2 = 8.0,            -- ... limited by this lateral grip at speed
  steerCalib = 0.05,              -- learned steering sign is trusted past this much evidence
  gripSlip_rad = 0.10,            -- slip angle under which steering fully predicts the turn ...
  gripFade_rad = 0.25,            -- ... fading to nothing this much further (sliding: measured rate only)
  predictHorizon_s = 6.0,         -- predicted-path contact search
  predictStep_s = 0.2,
  predictPadS_m = 1.0, predictPadL_m = 0.3,
  predictGrow_ms = 0.35,          -- the contact box grows this much per second ahead (prediction uncertainty)
  reachRise = 3.0,                -- a car's reach time may rise at most this many seconds per second
  -- preference (ranking only): cars in view, near the view centre and close, or right next to the player, take the
  -- soft-body slots first. Multiplier on reach time: in view up to x(1 - losBonus), within closeRange_m x(1 - closeBonus)
  losRange_m = 150, losBonus = 0.5,
  closeRange_m = 40, closeBonus = 0.4,
  bubbleHold_s = 0.75,            -- a car stays in the safety bubble this long after leaving it
  offCorridorGrace_s = 2.0,       -- the player keeps its carriageway this long after leaving its width (spins)
  stickLat_m = 2.0,               -- the current carriageway wins unless another line is this much closer
  yieldAt_s = 0.6,                -- a puppet with no slot under this reach time yields
  urgentDist_m = 15,
  aiAggression = 0.3,             -- ai aggression for real cars (lower = calmer)
  wanderLimit_m = 0.9,            -- a real car this far from its lane centre for wanderTime_s counts as wandering
  wanderTime_s = 1.0,
  turnLimit_deg = 35,             -- a real car heading this far off the road is logged as a sharp turn
  swapYawLimit_deg = 25,          -- a just-swapped car slewing this far off the road is put back on its lane
  swapYawRetries = 2,             -- rescues per swap before the car goes back to a puppet
  overlapPad_m = 0.4,             -- ghost-overlap box padding

  -- puppets (tier 2)
  puppetCap = 150,                -- set by the preset
  puppetRange_m = 400,            -- in view; scaled by the weights below
  offscreenWeight = 0.35,
  opposingWeight = 0.7,
  puppetHysteresis = 0.15,
  puppetPixelSkip = 1.0,          -- skip a pose push while screen motion stays under this many pixels
  screenPxPerRad = 1663,          -- 1080p, 60 degree FOV (1 m at d metres ~ 1663/d px)
  laneChangeDur_s = 4.0,          -- 3 to 5 s lateral profile
  lcCooldown_s = 10,              -- pause after a lane change before the next discretionary one (x0.7..1.3)
  lcNoReturn_s = 30,              -- no discretionary change back to the lane just left within this time

  -- impostors (tier 3)
  impostorCap = 3000,
  impostorRangeDay_m = 10000,
  impostorRangeNight_m = 10000,
  impostorNear_m = 350,           -- impostors start where puppets end, at least this far
  impostorCabin_m = 700,          -- day impostors nearer than this get a cabin box on top (impostorShapes)

  -- micro model (IDM + MOBIL), defaults from the Freeway Traffic Lab calibration
  microHz = 5,
  window_m = 700,                 -- micro window half-length along the player's carriageway
  windowBehind_m = 450,
  opposingWindow_m = 450,
  v0_ms = 30, T_s = 1.2, s0_m = 2.9, a_ms2 = 1.3, b_ms2 = 1.6, delta = 4,
  heterogeneity = 0.15,
  politeness = 0.3, lcThreshold = 0.25, passThreshold = 0.6, bSafe_ms2 = 4.0, keepRight = 0.1,
  courtesy = 0.6,                 -- share of drivers who open a gap for a merging car
  zipperRange_m = 250,            -- forced merges start this far before a blockage
  noise_ms2 = 0.15,
  truckShare = 0.08,
  laneWidth_m = 3.65,
  densityCap_vkl = 60,            -- jam density cap next to the player
  densityCapZone_m = 150,
  m3BunchK = 2.0, m3MinHeadway_s = 1.5,

  -- macro model (CTM)
  cell_m = 200,
  link_m = 10000,
  loadRadius_m = 100000,
  macroStep_s = 2.0,              -- model seconds per macro step (CFL: 200 m / 30 m/s = 6.7 s max)
  vf_kmh = 108, capacity_vhl = 2160, waveSpeed_kmh = 15, jamDensity_vkl = 133, capacityDrop = 0.09,
  macroSliceCells = 400,          -- cells updated per frame at most (time slicing)
  warmStart_h = 1.5,              -- fast-forward this much model time on load
  usAhead_m = 15000,              -- US data: corridor length ahead of the player ...
  usBehind_m = 5000,              -- ... and behind
  usFollowMargin_m = 3000,        -- move the corridor when the player is this close to its end (and the road goes on)
  timeScale = 1.0,                -- model time per game time (debug)

  -- budgets (ms per frame of our GE Lua)
  budgetTotal_ms = 1.0,
  autoTargetFrame_ms = 16.7,
  autoEnabled = true,
}

-- Our pool of real vehicles (fleet.lua): every look the model draws has a stand-in, the semi included (the game's
-- own traffic never spawns semis). n per kind at the default poolSize (17 vehicles; at most realSlots drive at once, the rest
-- stay parked and cost no physics). models: stock vehicles tried in order (the first the game has is used);
-- trailer: coupled behind a semi. The variant is the intended look; the game's own body style wins when it has one.
M.POOL = {
  { variant = 'sedan', n = 3, models = { 'bastion', 'midsize', 'pessima', 'legran' } },
  { variant = 'sedan_full', n = 2, models = { 'fullsize', 'wendover', 'bluebuck' } },
  { variant = 'sedan_hatch', n = 2, models = { 'covet', 'vivace', 'sunburst' } },
  { variant = 'sedan_wagon', n = 1, models = { 'etk800', 'legran' } },
  { variant = 'suv', n = 2, models = { 'roamer' } },
  { variant = 'suv_cross', n = 2, models = { 'hopper', 'roamer' } },
  { variant = 'pickup', n = 1, models = { 'pickup' } },
  { variant = 'pickup_crew', n = 1, models = { 'pickup' } },
  { variant = 'van', n = 1, models = { 'van' } },
  { variant = 'van_mini', n = 1, models = { 'lansdale' } },
  { variant = 'truck', n = 1, models = { 'us_semi' }, trailer = { 'dryvan' } },
}

-- Presets: the counts that scale per PC.
M.PRESETS = {
  Low = { puppetCap = 50, impostorCap = 1000, impostorRangeDay_m = 3000, impostorRangeNight_m = 6000 },
  Medium = { puppetCap = 100, impostorCap = 2000, impostorRangeDay_m = 6000, impostorRangeNight_m = 10000 },
  High = { puppetCap = 150, impostorCap = 3000, impostorRangeDay_m = 10000, impostorRangeNight_m = 10000 },
}
M.preset = 'High'

-- Debug toggles: freeze, isolate, force.
M.t = {
  enabled = true,
  showUI = true,                 -- the debug window (console: hwTraffic_main.toggleUI())
  autoLoad = true,               -- load the first corridor pack when BeamNG.Earth is ready
  autoTakeover = true,           -- take over the game's traffic cars once the player is on the corridor
  adaptiveRange = true,          -- LOD 2 range shrinks while its count cap is full (nearest first), up to the max
  ownPool = true,                -- spawn our own pool (fleet.lua) when the mod turns on; off = only the game's traffic
  matchCars = true,              -- pick the stand-in by look (match.lua); off = the first free vehicle (0.5 behaviour)
  -- how the game AI drives a real car (A/B for lane weaving, debug window > Config > Switches):
  --   'path'        ai.driveUsingPath on our route (v1 default)
  --   'pathNoAvoid' the same with avoidCars off (the AI does not swerve round other cars)
  --   'traffic'     the game's traffic mode (its own lane keeping and lane changes; may take an exit)
  realDrive = 'path',
  takeoverMode = 'remove',       -- 'remove' (out of gameplay_traffic) | 'protect' (claim flags, stays listed)
  quatOrder = 1,                 -- swap rotation: 1 = inv(cur) * target, 2 = target * inv(cur) (probe P2 decides)
  puppetFlip = false,            -- puppet meshes face the other way (probe P9 / visual check)
  puppetLights = true,
  freezeMacro = false, freezeMicro = false, freezeTiers = false,
  noPromotions = false, noDemotions = false, freezeRoutes = false, freezeImpostors = false,
  isolate = 'none',              -- 'none' | 'real' | 'puppets' | 'impostors' | 'macro'
  forceDataTier = 0,             -- 0 = as built, 1..4 = force every link to that fallback tier
  densityCap = true,
  swapSpinUp = true, swapBrakeRelease = true, swapGearMatch = true, swapFlipSpin = false,
  stepOnce = false,
  showOverlays = true,
  -- car looks (tools/make_meshes.py lookalike meshes, debug window > Models)
  puppetLodShapes = false,       -- puppets use <name>_lod.dae (near + far detail level) instead of <name>.dae
  impostorShapes = true,         -- day impostors in their car's paint and size, with a cabin when near
  -- all-US highway data (us/ folder, tools/build_us.py): load the road under the player when BeamNG.Earth is ready,
  -- and move the corridor along with the player (the traffic round the player restarts at each move)
  autoLoadUS = true,
  usFollow = true,
}

-- What players and the menus call each tier, nearest to farthest (Aidan, 2026-12-01). Internal names (car.tier,
-- module names, config keys) stay as they are; only what is shown uses these.
M.LOD = {
  real = 'LOD Soft Body',       -- the game's own physics car
  puppet = 'LOD 1',             -- our moving low-poly model (puppets.lua)
  impostor = 'LOD 2',           -- far cars: a box by day, lights at night (impostors.lua)
  micro = 'LOD 3',              -- simulated car by car, not drawn
  macro = 'LOD 4',              -- traffic flow numbers only (macro.lua)
}
M.LOD_INFO = {
  real = 'physics car', puppet = 'moving model', impostor = 'far cars, lights at night', micro = 'simulated, not drawn',
  macro = 'traffic flow only',
}
function M.lodName(tier) return M.LOD[tier] or tostring(tier) end

-- Overlays shown in the world.
M.o = {
  tiers = true, reach = false, swaps = true, macro = false, flow = false, routes = false,
  micro = false, overlap = true, minimap = true,
  quality = false,               -- the corridor coloured by data-quality grade, with source labels near the camera
}

-- 'Custom' (a preset value changed in the ESC menu) keeps the values as they are.
function M.applyPreset(name)
  if name == 'Custom' then M.preset = 'Custom'; return true end
  local p = M.PRESETS[name]
  if not p then return false end
  for k, v in pairs(p) do M.v[k] = v end
  M.preset = name
  return true
end

-- Auto mode: trims or restores the puppet and impostor caps from the frame time. Holds a 10 s minimum between
-- direction changes so it cannot oscillate faster than that (acceptance: at most one reversal per 10 s).
M.auto = { scale = 1.0, lastChange = -1e9, lastDir = 0, over = 0, under = 0, reason = 'start' }

function M.autoUpdate(now, frameMs, dt)
  local a, v = M.auto, M.v
  if not v.autoEnabled then a.scale = 1.0; return a.scale end
  local target = v.autoTargetFrame_ms
  if frameMs > target * 1.1 then a.over, a.under = a.over + dt, 0
  elseif frameMs < target * 0.85 then a.under, a.over = a.under + dt, 0
  else a.over, a.under = 0, 0 end
  local function change(dir, why)
    if a.lastDir ~= 0 and dir ~= a.lastDir and now - a.lastChange < 10 then return end
    if now - a.lastChange < 1.0 then return end
    a.scale = math.max(0.2, math.min(1.0, a.scale + dir * 0.1))
    a.lastChange, a.lastDir, a.reason = now, dir, why
  end
  if a.over >= 1.0 and a.scale > 0.2 then change(-1, string.format('frame %.1f ms > %.1f', frameMs, target)); a.over = 0 end
  if a.under >= 5.0 and a.scale < 1.0 then change(1, string.format('frame %.1f ms < %.1f', frameMs, target)); a.under = 0 end
  return a.scale
end

function M.puppetBudget() return math.floor(M.v.puppetCap * M.auto.scale + 0.5) end
function M.impostorBudget() return math.floor(M.v.impostorCap * M.auto.scale + 0.5) end

M.applyPreset('High')

return M
