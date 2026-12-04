-- recorder.lua (2026-12-03): snapshots keep the cars in one flat array; export() gives one array per car as before.
local S = {}

function S.flat_snapshots_export_one_array_per_car()
  local rec = require('hwTraffic/recorder')
  rec.clear()
  local cars = { { id = 5, s = 12.34, lane = 1, v = 27.26, tier = 'puppet', lat = 0.123 },
    { id = 6, s = 40, lane = 2, v = 0, tier = 'micro' } }
  local W = { t = 10, hour0 = 17, cor = { name = 'x', order = { 'A' } }, mic = { A = { cars = cars } } }
  rec.update(W, nil, 1, nil)
  T.eq(#rec.buf, 1, 'one snapshot')
  T.eq(rec.buf[1].cars, nil, 'no table per car in memory')
  T.eq(#rec.buf[1].flat, 2 * rec.FIELDS, 'flat array')
  local out = rec.export(W, {})
  local c = out.snaps[1].cars
  T.eq(#c, 2, 'two cars exported')
  T.eq(c[1][1], 5); T.eq(c[1][2], 1); T.near(c[1][3], 12.3, 1e-9); T.eq(c[1][4], 1); T.near(c[1][5], 27.3, 1e-9)
  T.eq(c[1][6], 1, 'puppet tier'); T.near(c[1][7], 0.12, 1e-9)
  T.eq(c[2][6], 0, 'micro tier')
  T.eq(out.snaps[1].flat, nil, 'no flat array in the file')
  rec.clear()
end

return S
