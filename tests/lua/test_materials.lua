-- Puppet materials (0.7.1): a grey stand-in materials file the game wrote to the user folder is removed, and our
-- values are put back onto hwt_* materials that are already registered (else LOD 1 cars are plain white).
-- T (assertions) is the global from stub.lua
local S = {}

function S.grey_stand_ins_are_removed_and_repaired()
  local E = require('engine_stub')
  local puppets = require('hwTraffic/puppets')
  local shapes = require('hwTraffic/shapes')
  -- the user folder holds the game's grey copy; the hwt_* materials are registered from it
  local removed = {}
  local savedRead, savedRemove = jsonReadFile, FS.removeFile
  jsonReadFile = function(p)
    if p == puppets.MATERIALS and not removed[p] then
      return { hwt_body = { name = 'hwt_body', mapTo = 'hwt_body', Stages = { { diffuseColor = { 1, 1, 1, 1 } }, {}, {}, {} } } }
    end
    return nil
  end
  FS.removeFile = function(_, p) removed[p] = true; return true end
  E.named = E.named or {}
  local fields = {}
  for name in pairs(shapes.MATERIALS) do
    local f = {}
    fields[name] = f
    E.named[name] = { setField = function(_, k, _, v) f[k] = v end, flush = function() f.flushed = true end,
      reload = function() f.reloaded = true end }
  end
  puppets.resetMaterials()
  puppets.loadMaterials()
  jsonReadFile, FS.removeFile = savedRead, savedRemove
  T.ok(removed[puppets.MATERIALS], 'grey stand-in file removed')
  T.ok(puppets.matInfo.staleRemoved, 'reported')
  T.eq(puppets.matInfo.fixed, 7, 'all 7 materials set')
  T.eq(fields.hwt_body.instanceDiffuse, '1', 'body takes the paint colour')
  T.eq(fields.hwt_glass.baseColorFactor, '0.04 0.06 0.08 1', 'glass is dark')
  T.eq(fields.hwt_tail.emissiveFactor, '0.25 0 0', 'tail lamps glow')
  T.ok(fields.hwt_head.reloaded, 'material reloaded')
  for name in pairs(shapes.MATERIALS) do E.named[name] = nil end
end

function S.our_own_file_is_kept()
  require('engine_stub')
  local puppets = require('hwTraffic/puppets')
  local removed = false
  local savedRead, savedRemove = jsonReadFile, FS.removeFile
  jsonReadFile = function(p)
    if p == puppets.MATERIALS then return { hwt_body = { Stages = { { instanceDiffuse = true }, {}, {}, {} } } } end
  end
  FS.removeFile = function() removed = true end
  local r = puppets.removeStaleMaterials()
  jsonReadFile, FS.removeFile = savedRead, savedRemove
  T.ok(not r and not removed, 'our materials file is never removed')
end

return S
