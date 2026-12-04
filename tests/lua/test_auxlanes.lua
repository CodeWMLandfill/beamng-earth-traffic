-- Owner 2026-12-03: "Cars often still aren't in their correct lanes. I-40 West of Albuquerque". The US data there
-- has 2 and 3 lanes every few hundred metres (auxiliary lanes at the ramps, OSM lanes tag). Centred on the line,
-- every lane jumped half a lane on each 3-lane stretch. corridor.anchorLanes keeps the through lanes in place and
-- leaves the auxiliary lane to the ramp zone.
local config = require('hwTraffic/config')
local corridor = require('hwTraffic/corridor')
local micro = require('hwTraffic/micro')

local S = {}

local function cells(lanes)
  local c = { n = #lanes, len = 200, lanes = lanes }
  corridor.anchorLanes(c, 1600)
  return c
end

function S.short_wider_runs_are_auxiliary_lanes()
  local c = cells({ 2, 2, 3, 3, 2, 2, 3, 2 })
  T.eq(table.concat(c.lanesRef, ','), '2,2,2,2,2,2,2,2', 'short 3-lane runs between 2-lane ones anchor on 2')
  c = cells({ 2, 2, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 2 })     -- 2.2 km of 3 lanes: a real third lane
  T.eq(c.lanesRef[5], 3, 'a long wider stretch keeps its own count')
  c = cells({ 2, 2, 3, 3, 3 })                              -- widening to the end: not auxiliary
  T.eq(c.lanesRef[4], 3, 'a widening that does not narrow again keeps its count')
  c = cells({ 2, 4, 3, 2 })
  T.eq(table.concat(c.lanesRef, ','), '2,2,2,2', 'mixed wider run anchors on the narrower ends')
  c = cells({ 3, 2, 2, 3 })
  T.eq(table.concat(c.lanesRef, ','), '3,2,2,3', 'a lane drop is not touched')
end

function S.through_lanes_stay_put_past_an_auxiliary_lane()
  local cw = { cells = cells({ 2, 2, 3, 3, 2, 2 }) }
  local w = config.v.laneWidth_m
  for lane = 0, 1 do
    local a, b = micro.laneLat(cw, lane, 100), micro.laneLat(cw, lane, 700)
    T.ok(math.abs(a - b) < 1e-6, string.format('lane %d: %.2f before, %.2f on the auxiliary stretch', lane, a, b))
  end
  T.eq(cw.cells.lanes[3], 2, 'the auxiliary lane is out of the model (the ramp zone is the acceleration lane)')
  T.ok(w > 0, 'lane width')
end

return S
