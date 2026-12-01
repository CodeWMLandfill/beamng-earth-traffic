// Writes the golden CTM trace the Lua macro model is checked against (tests/lua/test_macro.lua).
// Source: the Freeway Traffic Lab dashboard's sim.js runCTM (copied to tests/golden/sim.js so the test does not
// depend on the lab folder). Usage: node tools/golden_ctm.js
const path = require('path');
const fs = require('fs');
const { runCTM } = require(path.join(__dirname, '..', 'tests', 'golden', 'sim.js'));
const cfg = { lengthKm: 15, dx: 0.5, lanes: 3, vf: 105, cap: 2100, w: 18, capDrop: 0.09, bottleneckAt: 10,
  bottleneckLanes: 2, rampAt: 7, rampShare: 0.12, demandPeak: 5400, hours: 12, sampleMin: 5 };
const out = runCTM(cfg);
fs.writeFileSync(path.join(__dirname, '..', 'tests', 'golden', 'ctm_default.json'),
  JSON.stringify({ cfg, dt: out.dt, n: out.n, t: out.t, speed: out.speed, density: out.density, queueVeh: out.queueVeh }));
console.log('wrote', out.speed.length, 'samples of', out.n, 'cells, dt', out.dt);
