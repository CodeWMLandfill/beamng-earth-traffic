-- "Build corridor here" on a road graph stored the way BeamNG 0.40 stores it (probe M0, West Coast USA, 2026-12-02):
-- a one-way link sits only under its outNode (nodes[out].links[in]); traffic runs inNode -> outNode. Before the fix
-- the walk saw no way on from any freeway node and the corridor was 0.5 km instead of the 11 km asked for.
local S = {}

local function gameLayout(m)
  for a, nd in pairs(m.nodes) do
    for b, l in pairs(nd.links) do
      if l.oneWay then
        l.outNode = (l.inNode == a) and b or a
        if l.inNode == a then nd.links[b] = nil end     -- keep it only under the outNode
      end
    end
  end
end

local function km(status) return tonumber(tostring(status):match('([%d%.]+) km')) end

function S.oneway_graph_stored_at_outnode()
  local E = require('engine_stub')
  local config = require('hwTraffic/config')
  config.t.autoLoad = false
  gameLayout(map.getMap())
  local main = require('hwTraffic/main')
  main.onExtensionLoaded()
  -- northbound, between the on-ramp (y 2000) and the off-ramp (y 4000)
  E.player = E.newVehicle(vec3(1.8, 3000, 0.5), vec3(0, 1, 0), 0)
  for _ = 1, 30 do E.frame = E.frame + 1; main.onUpdate(E.dt, E.dt, E.dt) end
  T.ok(main.buildHere(8000, 3000), 'corridor built')
  local len = km(main.S.status)
  T.ok(len and len >= 10.5, 'corridor about 11 km long: ' .. tostring(main.S.status))
  T.ok(tostring(main.S.status):find('2 carriageways'), 'the southbound side found too: ' .. tostring(main.S.status))
end

return S
