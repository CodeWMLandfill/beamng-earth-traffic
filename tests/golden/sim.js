/* Traffic simulation core: microscopic (IDM + MOBIL + reaction delay + noise) and
   macroscopic (Cell Transmission Model with triangular fundamental diagram and capacity drop).
   Runs in the browser (window.TrafficSim) and in Node (module.exports). Units: m, s. */
(function (root) {
  'use strict';

  // ---------- small seeded RNG so runs are reproducible ----------
  function rng(seed) {
    let s = seed >>> 0 || 1;
    const r = () => { s ^= s << 13; s >>>= 0; s ^= s >> 17; s ^= s << 5; s >>>= 0; return s / 4294967296; };
    r.normal = () => { let u = 0, v = 0; while (u === 0) u = r(); v = r(); return Math.sqrt(-2 * Math.log(u)) * Math.cos(2 * Math.PI * v); };
    return r;
  }

  const DEFAULTS = {
    // geometry
    mode: 'freeway',          // 'freeway' | 'ring'
    length: 4000, lanes: 3,
    ringLength: 230, ringCars: 22,
    // on-ramp
    ramp: true, rampStart: 2400, rampEnd: 2700, rampFlow: 500,   // veh/h
    // demand (veh/h, all mainline lanes)
    inflow: 4200, truckShare: 0.08,
    // IDM (calibration defaults are overwritten by the dashboard with NGSIM-calibrated values)
    v0: 30, T: 1.2, s0: 2.0, a: 1.0, b: 1.6, delta: 4,
    heterogeneity: 0.15,      // spread of driver desired speed / headway
    reaction: 0.6,            // s, perception-reaction delay applied to acceleration commands
    anticipation: 1.0,        // 0..1 how much drivers compensate their delay by looking ahead
    noise: 0.15,              // m/s^2 acceleration noise (driver imperfection)
    // MOBIL
    politeness: 0.3, lcThreshold: 0.2, passThreshold: 0.6, // extra reluctance to pass in free-flowing traffic (> 65 km/h)
    bSafe: 4.0, keepRight: 0.0, courtesy: 0.5, zipper: 0,
    // incident
    incident: false, incidentLane: 0, incidentX: 3000, rubberneck: 0.7,
    blocks: [],
    arrivals: 'm3',           // 'm3' bunched (Cowan M3) | 'poisson' | 'even'
    bunchK: 2, minHeadway: 1.5, // M3: share of bunched vehicles = 1 - exp(-bunchK * minHeadway * q_lane[veh/s])               // user lane blocks / closures: {lane, x0, x1}
    // detectors
    detectors: [500, 1500, 2300, 2900, 3500], detPeriod: 30,
    dt: 0.2, seed: 7,
  };

  class Micro {
    constructor(opts) {
      this.p = Object.assign({}, DEFAULTS, opts || {});
      this.r = rng(this.p.seed);
      this.t = 0; this.nextId = 1; this.vehs = []; this.queue = 0; this.rampQueue = 0;
      this.inAcc = 0; this.rampAcc = 0; this.lcCount = 0; this.distTravelled = 0;
      this.det = this.p.detectors.map(x => ({ x, n: 0, invv: 0, out: [] }));
      this.tsBuf = []; this.tsEvery = 1; this.tsNext = 0;
      if (this.p.mode === 'ring') this._initRing();
    }
    _driver(truck) {
      const p = this.p, h = p.heterogeneity, r = this.r;
      const f = () => Math.max(0.6, 1 + h * r.normal());
      const d = truck
        ? { len: 12, v0: Math.min(p.v0, 25) * Math.max(0.85, 1 + 0.05 * r.normal()), T: p.T * 1.3 * f(), s0: p.s0 + 1, a: p.a * 0.6, b: p.b, truck: true }
        : { len: 4.6 + r() * 0.8, v0: p.v0 * Math.max(0.75, 1 + 0.6 * h * r.normal()), T: p.T * f(), s0: p.s0 * (0.8 + 0.4 * r()), a: p.a * f(), b: p.b * f(), truck: false };
      if (!truck && p.driverPool && p.driverPool.length) {
        const q = p.driverPool[Math.floor(r() * p.driverPool.length)];
        d.T = q[0] * p.T / (p.poolT || q[0]) ; d.s0 = q[1]; d.a = Math.max(0.5, q[2]); d.b = Math.max(1.0, Math.min(4, q[3]));
      }
      d.courteous = r() < 0.6; d.id = this.nextId++; d.accQ = []; d.acc = 0; d.lcCool = 0; d.lcPhase = r();
      return d;
    }
    _initRing() {
      const p = this.p, n = p.ringCars, L = p.ringLength;
      for (let i = 0; i < n; i++) {
        const d = this._driver(false); d.x = i * L / n + 0.3 * this.r.normal(); d.v = 0; d.lane = 0; this.vehs.push(d);
      }
    }
    // IDM acceleration of vehicle with speed v behind gap s to leader speed vl (vl=null => free road)
    idm(d, v, s, vl, v0eff) {
      const p = this.p, v0 = v0eff || d.v0;
      let acc = d.a * (1 - Math.pow(v / v0, p.delta));
      if (s !== null) {
        const ss = d.s0 + Math.max(0, v * d.T + v * (v - vl) / (2 * Math.sqrt(d.a * d.b)));
        acc -= d.a * Math.pow(ss / Math.max(s, 0.1), 2);
      }
      return Math.max(acc, -9);
    }
    _lanesSorted() {
      const by = {};
      for (const d of this.vehs) (by[d.lane] = by[d.lane] || []).push(d);
      for (const k in by) by[k].sort((a, b) => a.x - b.x);
      return by;
    }
    // leader & follower of position x in lane array arr (sorted ascending x); excludes self
    _neigh(arr, x, self) {
      let lo = 0, hi = arr ? arr.length : 0;
      if (!arr) return { lead: null, foll: null };
      while (lo < hi) { const m = (lo + hi) >> 1; if (arr[m].x <= x) lo = m + 1; else hi = m; }
      let lead = lo < arr.length ? arr[lo] : null; let fi = lo - 1;
      if (fi >= 0 && arr[fi] === self) fi--;
      if (lead === self) lead = lo + 1 < arr.length ? arr[lo + 1] : null;
      const foll = fi >= 0 ? arr[fi] : null;
      if (this.p.mode === 'ring' && arr.length) {
        return { lead: lead || (arr[0] !== self ? arr[0] : arr[1] || null), foll: foll || (arr[arr.length - 1] !== self ? arr[arr.length - 1] : null) };
      }
      return { lead, foll };
    }
    _gap(fx, lead) {
      if (!lead) return null;
      let g = lead.x - lead.len - fx;
      if (this.p.mode === 'ring' && g < -1) g += this.p.ringLength;
      return g;
    }
    _blocks() {
      const p = this.p, b = p.blocks.slice();
      if (p.incident) b.push({ lane: p.incidentLane, x0: p.incidentX, x1: p.incidentX + 8 });
      return b;
    }
    _blockAhead(lane, x, range) { // nearest block in lane whose start is ahead of x (within range)
      let best = null; for (const b of this._blocks()) if (b.lane === lane && b.x1 > x && b.x0 - x < range && (!best || b.x0 < best.x0)) best = b; return best;
    }
    _v0At(d) {
      const p = this.p;
      if (d.slow) return d.v0;
      for (const b of this._blocks()) if (d.lane !== b.lane && d.x > b.x0 - 150 && d.x < b.x1 + 50) return d.v0 * p.rubberneck;
      if (p.incident && d.lane !== p.incidentLane && Math.abs(d.x - p.incidentX) < 150) return d.v0 * p.rubberneck;
      return d.v0;
    }
    // obstacles: incident (stopped virtual vehicle) and end of ramp
    _obstacle(lane, x) {
      const p = this.p;
      let best = null;
      if (p.mode === 'freeway') { const b = this._blockAhead(lane, x, 1e9); if (b) best = { x: Math.max(b.x0, x + 0.5), len: 0, v: 0 }; }
      // drivers on the ramp only 'see' the end of the merge lane in its last 120 m (they expect to merge before)
      if (lane === -1 && x > p.rampEnd - 120) { const o = { x: p.rampEnd, len: 0, v: 0 }; if (!best || o.x < best.x) best = o; }
      return best;
    }
    _accIn(d, lane, x, v, by, anticipate) {
      const { lead } = this._neigh(by[lane], x, d);
      let s = null, vl = 0;
      if (lead) { s = this._gap(x, lead); vl = lead.v; }
      const ob = this._obstacle(lane, x);
      if (ob) { const so = ob.x - x; if (s === null || so < s) { s = so; vl = 0; } }
      if (anticipate && this.p.reaction > 0) {
        // drivers compensate their reaction time by extrapolating the situation (Treiber's Human Driver Model idea)
        const tau = this.p.reaction * this.p.anticipation;
        if (s !== null) s = Math.max(0.1, s - (v - vl) * tau);
        v = Math.max(0, v + (d.acc || 0) * tau);
      }
      let acc = this.idm(d, v, s, vl, this._v0At(d));
      // zipper merge: right-lane drivers in the merge zone ease off (max 1.5 m/s^2) to let a ramp car ahead of them in
      if (lane === 0 && this.p.ramp && this.p.zipper > 0 && x > this.p.rampStart - 50 && x < this.p.rampEnd && by[-1]) {
        const { lead: rl } = this._neigh(by[-1], x, d);
        if (rl && rl.x > this.p.rampStart && rl.x - rl.len - x < 60 && rl.x - rl.len - x > 0 && (s === null || rl.x - rl.len - x < s)) {
          const c = this.idm(Object.assign({}, d, { T: d.T * 0.5, s0: d.s0 * 0.5 }), v, rl.x - rl.len - x, rl.v, this._v0At(d));
          acc = Math.min(acc, Math.max(c, -1.5 * this.p.zipper));
        }
      }
      // courtesy at blockages: a driver who sees a car just ahead in the next lane waiting to get out of a blocked lane eases off to let it in
      if (anticipate && d.courteous && lane >= 0 && this.p.mode === 'freeway' && this._nBlocks) {
        for (const al of [lane - 1, lane + 1]) {
          if (!by[al]) continue;
          const { lead: m } = this._neigh(by[al], x, d);
          if (m && m.wantsMerge && !m.slow) { const g = m.x - m.len - x; if (g > d.s0 + 1.5 && g < 45) { /* too close alongside: drive on */ const c = this.idm(Object.assign({}, d, { T: d.T * 0.4, s0: d.s0 * 0.5 }), v, g, m.v, this._v0At(d)); acc = Math.min(acc, Math.max(c, -2.5)); } }
        }
      }
      return acc;
    }
    _laneOK(lane, x) {
      const p = this.p;
      if (lane === -1) return p.ramp && x > p.rampStart - 200 && x < p.rampEnd;
      if (lane < 0 || lane >= p.lanes) return false;
      for (const b of this._blocks()) if (b.lane === lane && x > b.x0 - 6 && x < b.x1 + 6) return false;
      return true;
    }
    _mobil(d, by) {
      const p = this.p; if (d.lcCool > 0 || d.slow) return;
      const cur = d.lane, aCur = this._accIn(d, cur, d.x, d.v, by);
      let best = null, bestGain = 0;
      const options = d.lane === -1 ? [0] : [cur - 1, cur + 1];
      for (const nl of options) {
        if (!this._laneOK(nl, d.x) || nl === -1) continue;
        if (d.lane === -1 && d.x < p.rampStart) continue;
        const { lead: nlead, foll: nfoll } = this._neigh(by[nl], d.x, d);
        // safety: gaps and new follower deceleration
        const gapF = nfoll ? d.x - d.len - nfoll.x : 1e9, gapL = nlead ? nlead.x - nlead.len - d.x : 1e9;
        // drivers stuck behind a blockage accept tighter gaps the closer they get (forced merge)
        const urg = d.wantsMerge ? d.wantsMerge : 0, bSafe = p.bSafe + 4 * urg;
        if (gapF < 1 - 0.5 * urg || gapL < 1 - 0.5 * urg) continue;
        const aNew = this._accIn(d, nl, d.x, d.v, by);
        let aNF = 0, aNFnew = 0;
        if (nfoll) {
          aNF = this._accIn(nfoll, nl, nfoll.x, nfoll.v, by);
          aNFnew = this.idm(nfoll, nfoll.v, gapF, d.v, this._v0At(nfoll));
          if (aNFnew < -bSafe) continue;
        }
        if (aNew < -bSafe) continue;
        // old follower gain
        const { foll: ofoll } = this._neigh(by[cur], d.x, d);
        let dOF = 0;
        if (ofoll) {
          const aOF = this._accIn(ofoll, cur, ofoll.x, ofoll.v, by);
          const { lead: olead } = this._neigh(by[cur], d.x + 0.01, d);
          const sOF = olead ? this._gap(ofoll.x, olead) : null;
          dOF = this.idm(ofoll, ofoll.v, sOF, olead ? olead.v : 0, this._v0At(ofoll)) - aOF;
        }
        let bias = 0;
        if (d.lane === -1) bias = 2 + 4 * Math.max(0, (d.x - p.rampStart) / (p.rampEnd - p.rampStart)); // must merge
        else if (this._blockAhead(cur, d.x, 400)) bias = 3 + 3 * Math.max(0, 1 - (this._blockAhead(cur, d.x, 400).x0 - d.x) / 400); // leave blocked lane
        else if (this._blockAhead(nl, d.x, 400)) bias = -5;
        else if (p.ramp && cur === 0 && nl === 1 && d.x > p.rampStart - 400 && d.x < p.rampEnd) bias = p.courtesy; // make room for merging traffic
        else if (p.ramp && nl === 0 && d.x > p.rampStart - 400 && d.x < p.rampEnd) bias = -p.courtesy;
        else bias = nl < cur ? p.keepRight : -p.keepRight;   // lane 0 = right lane
        const gain = aNew - aCur + p.politeness * (aNFnew - aNF + dOF) + bias - p.lcThreshold - (d.v > 18 && d.lane !== -1 ? p.passThreshold : 0);
        if (gain > bestGain) { bestGain = gain; best = nl; }
      }
      if (best !== null) { d.lane = best; d.lcCool = 4; if (cur !== -1) this.lcCount++; }
    }
    _insert(dt) {
      const p = this.p;
      if (p.mode !== 'freeway') return;
      if (p.arrivals === 'even') {
        this.inAcc += p.inflow / 3600 * dt;
        while (this.inAcc >= 1) { this.inAcc -= 1; this.queue++; }
      } else {
        // each lane is its own random arrival stream (Cowan M3: a share of drivers arrive bunched behind the previous car)
        if (!this.nextArr) { this.nextArr = []; this.laneQ = []; }
        const qL = p.inflow / 3600 / p.lanes;
        for (let l = 0; l < p.lanes; l++) {
          if (this.nextArr[l] === undefined) { this.nextArr[l] = this.t + this._headway(qL).h * this.r(); this.laneQ[l] = []; }
          while (this.t >= this.nextArr[l]) { const h = this._headway(qL); this.laneQ[l].push(h.bunched); this.nextArr[l] += h.h; }
        }
      }
      this.rampAcc += (p.ramp ? p.rampFlow : 0) / 3600 * dt;
      while (this.rampAcc >= 1) { this.rampAcc -= 1; this.rampQueue++; }
      const by = this._lanesSorted();
      const tryIns = (lane, x0, bunched) => {
        const arr = by[lane]; const first = arr && arr.length ? arr.find(v => v.x >= x0) : null;
        const d = this._driver(this.r() < p.truckShare);
        let vIns = d.v0 * 0.9;
        if (first) {
          const gap = first.x - first.len - x0;
          vIns = Math.min(vIns, first.v);
          // enter only at an equilibrium gap (vehicles wait upstream otherwise, like an on-road queue)
          if (gap < d.s0 + vIns * d.T * (bunched ? 0.9 : 1.05)) return false;
        }
        d.x = x0; d.v = vIns; d.lane = lane; this.vehs.push(d); (by[lane] = by[lane] || []).push(d); by[lane].sort((a, b) => a.x - b.x);
        return true;
      };
      if (this.laneQ) {
        for (let l = 0; l < p.lanes; l++) {
          let n = 0; while (this.laneQ[l].length && n < 2) { if (tryIns(l, 0, this.laneQ[l][0])) { this.laneQ[l].shift(); n++; } else break; }
        }
        this.queue = this.laneQ.reduce((a, q) => a + q.length, 0);
      }
      let tries = 0;
      while (!this.laneQ && this.queue > 0 && tries < p.lanes) {
        // choose lane with largest space at entry
        let bestL = 0, bestS = -1;
        for (let l = 0; l < p.lanes; l++) { const a = by[l]; const f = a && a.length ? a[0].x - a[0].len : 1e9; if (f > bestS) { bestS = f; bestL = l; } }
        if (tryIns(bestL, 0)) this.queue--; else break;
        tries++;
      }
      if (this.rampQueue > 0 && p.ramp && tryIns(-1, p.rampStart - 200)) this.rampQueue--;
    }
    _headway(q) { // q veh/s in this lane stream; returns {h, bunched}
      const p = this.p, r = this.r, D = Math.min(p.minHeadway, 0.5 / Math.max(q, 1e-6));
      if (q <= 0) return { h: 3600, bunched: false };
      if (p.arrivals === 'poisson') return { h: -Math.log(1 - r()) / q, bunched: false };
      const alpha = Math.exp(-p.bunchK * D * q); // share of free (unbunched) drivers
      if (r() > alpha) return { h: D * (1 + 0.2 * r()), bunched: true };
      const lam = alpha * q / Math.max(1e-6, 1 - D * q);
      return { h: D + -Math.log(1 - r()) / lam, bunched: false };
    }
    step() {
      const p = this.p, dt = p.dt, r = this.r;
      this._nBlocks = this._blocks().length;
      this._insert(dt);
      let by = this._lanesSorted();
      // lane changes (each driver considers ~1x per second)
      for (const d of this.vehs) {
        d.lcCool -= dt;
        if (p.mode === 'freeway') {
          d.wantsMerge = 0;
          if (this._nBlocks && d.lane >= 0) { const b = this._blockAhead(d.lane, d.x, 250); if (b) d.wantsMerge = Math.max(0.05, Math.min(1, 1 - (b.x0 - d.x) / 250)); }
          if (d.lane === -1 || d.wantsMerge || ((this.t + d.lcPhase) % 1) < dt) this._mobil(d, by);
        }
      }
      by = this._lanesSorted();
      // accelerations with reaction delay
      const nDelay = Math.round(p.reaction / dt);
      for (const d of this.vehs) {
        let a = this._accIn(d, d.lane, d.x, d.v, by, true) + p.noise * r.normal() / Math.sqrt(dt) * Math.sqrt(0.2);
        d.accQ.push(a);
        d.accCmd = d.accQ.length > nDelay ? d.accQ.shift() : 0;
        // emergency override: reaction delay can't cause a crash at very short gaps (humans brake reflexively)
        if (a < -3 && d.accCmd > a) d.accCmd = a;
      }
      for (const d of this.vehs) {
        const vn = Math.max(0, d.v + d.accCmd * dt);
        const dx = (d.v + vn) / 2 * dt;
        const xOld = d.x;
        d.x += dx; d.acc = d.accCmd; d.v = vn; this.distTravelled += dx;
        if (p.mode === 'ring') { if (d.x >= p.ringLength) d.x -= p.ringLength; }
        else if (d.lane >= 0) {
          for (const de of this.det) if (xOld < de.x && d.x >= de.x) { de.n++; de.invv += 1 / Math.max(vn, 0.5); const lt = (de.lastT = de.lastT || {}); if (lt[d.lane] !== undefined) { (de.hw = de.hw || []).push(this.t - lt[d.lane]); if (de.hw.length > 3000) de.hw.shift(); } lt[d.lane] = this.t; }
        }
      }
      // prevent overlap (numerical safety)
      if (p.mode === 'freeway') this.vehs = this.vehs.filter(d => d.x < p.length && !(d.lane === -1 && d.x > p.rampEnd + 5));
      this.t += dt;
      if (this.t + 1e-9 >= this.tsNext) { this._record(); this.tsNext += this.tsEvery; }
      if (Math.abs(this.t / p.detPeriod - Math.round(this.t / p.detPeriod)) < dt / 2 / p.detPeriod) this._aggDet();
    }
    _record() {
      this.tsBuf.push({ t: this.t, pts: this.vehs.map(d => [d.lane, Math.round(d.x * 10) / 10, Math.round(d.v * 10) / 10, d.id]) });
      if (this.tsBuf.length > 900) this.tsBuf.shift();
    }
    _aggDet() {
      const p = this.p, T = p.detPeriod;
      for (const de of this.det) {
        const q = de.n / T * 3600 / p.lanes; // veh/h/lane
        const v = de.n > 0 ? de.n / de.invv : null; // harmonic mean m/s (space-mean estimate)
        de.out.push({ t: this.t, q, v: v === null ? null : v * 3.6, k: v ? q / (v * 3.6) : 0 });
        if (de.out.length > 2000) de.out.shift();
        de.n = 0; de.invv = 0;
      }
    }
    spawnSlow(lane, x, speedKmh) {
      const p = this.p; if (lane < 0 || lane >= p.lanes) return false;
      const by = this._lanesSorted(); const { lead, foll } = this._neigh(by[lane], x, null);
      const d = this._driver(false); d.slow = true; d.v0 = speedKmh / 3.6; d.len = 4.8; d.T = 1.2; d.a = 1.0; d.b = 1.6;
      // fit into the gap at the clicked spot
      if (lead && lead.x - lead.len - x < 4) x = lead.x - lead.len - 4;
      if (foll && x - d.len - foll.x < 4) { if (lead && lead.x - lead.len - foll.x < d.len + 8) return false; x = foll.x + d.len + 4; }
      d.x = x; d.lane = lane; d.v = Math.min(d.v0, lead ? lead.v : d.v0, foll ? foll.v : d.v0); this.vehs.push(d); return true;
    }
    run(seconds) { const n = Math.round(seconds / this.p.dt); for (let i = 0; i < n; i++) this.step(); }
    snapshot() { return this.vehs.map(d => ({ lane: d.lane, x: d.x, v: d.v, len: d.len, truck: d.truck, id: d.id })); }
  }

  // ---------- Macroscopic Cell Transmission Model ----------
  // FD per lane: vf (km/h), cap (veh/h/lane), w (km/h), kj (veh/km/lane). capDrop fraction when cell is in queue.
  function runCTM(o) {
    const c = Object.assign({
      lengthKm: 15, dx: 0.5, lanes: 3, vf: 105, cap: 2100, w: 18, capDrop: 0.09,
      bottleneckAt: 10, bottleneckLanes: 2, rampAt: 7, rampShare: 0.12,
      demandPeak: 5400, profile: null, hours: 24,
      incident: null, // {at: km, start: h, dur: h, lanesBlocked: 1}
      sampleMin: 5,
    }, o || {});
    const n = Math.round(c.lengthKm / c.dx);
    const dt = c.dx / c.vf * 3600 * 0.95;        // s, CFL
    const kc = c.cap / c.vf, kj = kc + c.cap / c.w;
    const lanesAt = i => (i * c.dx >= c.bottleneckAt ? c.bottleneckLanes : c.lanes);
    const k = new Float64Array(n); // veh/km (all lanes)
    const steps = Math.round(c.hours * 3600 / dt);
    const out = { dt, n, dx: c.dx, speed: [], density: [], flow: [], t: [], tt: [], queueVeh: [], kc, kj };
    let nextS = 0, upQ = 0, rampQ = 0;
    const prof = c.profile || Array.from({ length: 288 }, (_, i) => 0.3 + 0.7 * Math.exp(-Math.pow((i / 12 - 8) / 1.5, 2)));
    for (let s = 0; s < steps; s++) {
      const th = s * dt / 3600; // hours
      const slot = Math.min(prof.length - 1, Math.floor(th * 12) % prof.length);
      const dem = c.demandPeak * prof[slot];
      const lanesEff = i => {
        let L = lanesAt(i);
        if (c.incident && Math.abs(i * c.dx - c.incident.at) < c.dx / 2 + 1e-9 && th >= c.incident.start && th < c.incident.start + c.incident.dur) L = Math.max(0.3, L - c.incident.lanesBlocked);
        return L;
      };
      const send = i => { const L = lanesEff(i); const congested = k[i] / lanesAt(i) > kc * 1.05; return Math.min(c.vf * k[i], c.cap * L * (congested ? 1 - c.capDrop : 1)); };
      const recv = i => { const L = lanesAt(i); const Le = lanesEff(i); return Math.min(c.cap * Le, c.w * (kj * L - k[i])); };
      const fl = new Float64Array(n + 1); // flow into cell i (veh/h)
      // upstream boundary with point queue
      upQ += dem * dt / 3600;
      fl[0] = Math.min(upQ * 3600 / dt, recv(0)); upQ -= fl[0] * dt / 3600;
      const rampIdx = Math.round(c.rampAt / c.dx);
      rampQ += dem * c.rampShare * dt / 3600;
      for (let i = 1; i < n; i++) {
        let S = send(i - 1), R = recv(i);
        if (i === rampIdx) {
          const rs = Math.min(rampQ * 3600 / dt, 1800);
          const tot = S + rs;
          if (tot <= R) { fl[i] = S; rampQ -= rs * dt / 3600; k[i] += rs * dt / 3600 / c.dx; }
          else { const share = S / Math.max(tot, 1e-9); fl[i] = R * share; const rr = R * (1 - share); rampQ -= rr * dt / 3600; k[i] += rr * dt / 3600 / c.dx; }
        } else fl[i] = Math.min(S, R);
      }
      fl[n] = send(n - 1);
      for (let i = 0; i < n; i++) k[i] = Math.max(0, k[i] + (fl[i] - fl[i + 1]) * dt / 3600 / c.dx);
      if (s * dt >= nextS) {
        nextS += c.sampleMin * 60;
        const sp = [], de = [], fq = []; let tt = 0;
        for (let i = 0; i < n; i++) {
          const q = Math.min(c.vf * k[i], fl[i + 1]); const v = k[i] > 1e-6 ? Math.min(c.vf, fl[i + 1] / k[i]) : c.vf;
          sp.push(Math.round(v)); de.push(Math.round(k[i] / lanesAt(i) * 10) / 10); fq.push(Math.round(q / lanesAt(i)));
          tt += c.dx / Math.max(v, 3);
        }
        out.speed.push(sp); out.density.push(de); out.flow.push(fq); out.t.push(th); out.tt.push(tt * 60 + (upQ + rampQ) / Math.max(c.cap * c.lanes, 1) * 60);
        out.queueVeh.push(upQ + rampQ);
      }
    }
    return out;
  }

  const api = { Micro, runCTM, DEFAULTS, rng };
  if (typeof module !== 'undefined' && module.exports) module.exports = api; else root.TrafficSim = api;
})(typeof window !== 'undefined' ? window : globalThis);
