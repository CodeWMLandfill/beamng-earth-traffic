-- hwTraffic scenarios: one-click test situations for the debug window. Each acts on the model around the player
-- (the player's carriageway and s), so it works on any corridor. `ctx` = { W, cwId, s, lane, setTimeOfDay(hour) }.
local config = require('hwTraffic/config')
local micro = require('hwTraffic/micro')
local model = require('hwTraffic/model')
local diag = require('hwTraffic/diag')

local M = {}

local function ms(ctx) return ctx.W.mic[ctx.cwId] end
local function st(ctx) return ctx.W.mac[ctx.cwId] end

M.list = {
  { id = 'block', name = 'Block my lane 500 m ahead', desc = 'A stopped obstacle in your lane: queue, zipper merge, courtesy gaps.',
    run = function(ctx)
      local lane = math.max(0, ctx.lane or 0)
      micro.addBlock(ms(ctx), lane, ctx.s + 500, ctx.s + 512)
      local c = st(ctx).cw.cells
      local i = math.floor((ctx.s + 500) / c.len) + 1
      if st(ctx).block[i] then st(ctx).block[i] = 1 end
      return string.format('lane %d blocked at %.0f m', lane, ctx.s + 500)
    end },
  { id = 'block2', name = 'Close two lanes 800 m ahead', desc = 'Heavy bottleneck: forced merges and a long queue.',
    run = function(ctx)
      micro.addBlock(ms(ctx), 0, ctx.s + 800, ctx.s + 900)
      micro.addBlock(ms(ctx), 1, ctx.s + 800, ctx.s + 900)
      local c = st(ctx).cw.cells
      local i = math.floor((ctx.s + 850) / c.len) + 1
      if st(ctx).block[i] then st(ctx).block[i] = 2 end
      return 'lanes 0 and 1 closed'
    end },
  { id = 'slow', name = 'Slow car ahead (40 km/h)', desc = 'One slow car 300 m ahead in your lane: overtaking, MOBIL.',
    run = function(ctx)
      micro.spawnSlow(ms(ctx), math.max(0, ctx.lane or 0), ctx.s + 300, 40)
      return 'slow car placed'
    end },
  { id = 'jam', name = 'Jam 2 to 4 km ahead', desc = 'Fills the macro cells 2-4 km ahead to 80 veh/km/lane: a queue tail coming at you.',
    run = function(ctx)
      local S = st(ctx)
      local c = S.cw.cells
      for i = 1, S.n do
        local s = (i - 0.5) * c.len
        if s > ctx.s + 2000 and s < ctx.s + 4000 and not (S.windowA and i >= S.windowA and i <= S.windowB) then
          local add = 80 / 1000 * c.lanes[i] - S.k[i]
          if add > 0 then S.k[i] = S.k[i] + add; S.totalIn = S.totalIn + add * c.len end
        end
      end
      return 'jam placed'
    end },
  { id = 'rush', name = 'Rush hour (17:30)', desc = 'Model clock to 17:30 weekday, warm start 1.5 h.',
    run = function(ctx)
      local W = ctx.W
      W.hour0 = 17.5 - W.t / 3600
      W.dayType = 'weekday'
      model.warmStart(W, config.v.warmStart_h)
      if ctx.setTimeOfDay then ctx.setTimeOfDay(17.5) end
      return 'clock 17:30'
    end },
  { id = 'night', name = 'Night (23:00)', desc = 'Model clock and the sky to 23:00: impostor lights, puppet lights.',
    run = function(ctx)
      local W = ctx.W
      W.hour0 = 23 - W.t / 3600
      if ctx.setTimeOfDay then ctx.setTimeOfDay(23) end
      return 'clock 23:00'
    end },
  { id = 'surge', name = 'On-ramp surge x3 (5 min)', desc = 'Triples every on-ramp: merge cells break down first.',
    run = function(ctx)
      for _, id in ipairs(ctx.W.cor.order) do
        for _, r in ipairs(ctx.W.cor.cways[id].ramps) do
          if r.kind == 'on' then r.share = (r.share or 0.08) * 3; r.surgeUntil = ctx.W.t + 300 end
        end
      end
      return 'ramps x3 for 5 min'
    end },
  { id = 'empty', name = 'Empty road', desc = 'Removes every car (model and queues): checks clean spawning.',
    run = function(ctx)
      for _, id in ipairs(ctx.W.cor.order) do
        local S, Ms = ctx.W.mac[id], ctx.W.mic[id]
        local keep = {}
        for _, c in ipairs(Ms.cars) do if c.pinned then keep[#keep + 1] = c elseif ctx.onRemove then ctx.onRemove(c, 'scenario') end end
        Ms.cars = keep
        Ms.ghost = {}
        for i = 1, S.n do S.k[i] = 0 end
        S.upQ, S.pendingIn = 0, 0
        for j in pairs(S.rampQ) do S.rampQ[j] = 0 end
        S.totalIn, S.totalOut = 0, 0
      end
      return 'road emptied'
    end },
  { id = 'clear', name = 'Clear blocks and slow cars', desc = 'Undo the scenario changes.',
    run = function(ctx)
      for _, id in ipairs(ctx.W.cor.order) do
        micro.clearBlocks(ctx.W.mic[id])
        local S = ctx.W.mac[id]
        for i = 1, S.n do S.block[i] = 0 end
        for _, c in ipairs(ctx.W.mic[id].cars) do c.slowV = nil end
        for _, r in ipairs(ctx.W.cor.cways[id].ramps) do if r.surgeUntil then r.share, r.surgeUntil = nil, nil end end
      end
      return 'cleared'
    end },
}

function M.run(id, ctx)
  for _, s in ipairs(M.list) do
    if s.id == id then
      local ok, res = pcall(s.run, ctx)
      diag.event('scenario', { id = id, ok = ok, res = tostring(res) })
      diag.log(ok and 'I' or 'E', 'scenario', '%s: %s', id, tostring(res))
      return ok, res
    end
  end
  return false, 'unknown scenario'
end

-- expire timed changes
function M.update(W)
  for _, id in ipairs(W.cor.order) do
    for _, r in ipairs(W.cor.cways[id].ramps) do
      if r.surgeUntil and W.t > r.surgeUntil then r.share, r.surgeUntil = nil, nil end
    end
  end
end

return M
