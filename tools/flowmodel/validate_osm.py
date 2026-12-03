"""End-to-end check of tools/usdata/flowmodel.py on a built state pack (OSM chains + HPMS runs): features from OSM
exactly as build_us.py computes them, model trained without that state, error against the pack's HPMS AADT runs.

  python tools/flowmodel/validate_osm.py --pack <us folder> --state WA --pop pop_us.npz --places placesgrid_us.npz
      [--model flowmodel_noWA.json]
Only runs whose HPMS lanes agree with OSM (+-1 per direction) count, so mismatched conflation doesn't count as model
error (see docs/FLOW_MODEL.md)."""
import argparse, glob, json, math, os, sys
import numpy as np
sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), '..'))
from usdata import flowmodel  # noqa: E402

ap = argparse.ArgumentParser()
ap.add_argument('--pack', required=True); ap.add_argument('--state', required=True)
ap.add_argument('--pop', required=True); ap.add_argument('--places', required=True)
ap.add_argument('--model', default=flowmodel.MODEL_PATH)
a = ap.parse_args()
chains = [json.load(open(f)) for f in sorted(glob.glob(os.path.join(a.pack, a.state, a.state + '*.json')))]
z = np.load(a.pop); pop = flowmodel.Grid(z['a'].astype(float), float(z['lon0']), float(z['lat1']))
z = np.load(a.places); places = flowmodel.Grid(z['a'].astype(float), float(z['lon0']), float(z['lat1']))
fm = flowmodel.FlowModel.__new__(flowmodel.FlowModel)
fm.m = flowmodel.load(a.model); fm.ctx = flowmodel.Context(chains, pop, places, flowmodel.chain_is_motorway); fm.urban_cut = fm.m['urban_pop3_log1p']
lon, lat, hdg, road, y, w, ok, lanes = [], [], [], [], [], [], [], []
for c in chains:
    P, s, ln = c['points'], c['s'], c['lanes']
    infos = c['data']['infos']
    for s0, s1, ii in c['data']['runs']:
        inf = infos[ii]
        if inf.get('res') != 'aadt' or not inf.get('aadt'):
            continue
        k = min(len(s) - 1, max(1, flowmodel._bisect(s, (s0 + s1) / 2)))
        p0, p1 = P[k - 1], P[k]
        lon.append(p1[1]); lat.append(p1[0])
        hdg.append(math.atan2(p1[0] - p0[0], (p1[1] - p0[1]) * math.cos(math.radians(p0[0]))))
        L = ln[min(k - 1, len(ln) - 1)]
        r = flowmodel.road_features(L, True, c.get('ref')); r['_ref'] = (c.get('ref') or c.get('name') or '').split(';')[0].strip()
        road.append(r); y.append(inf['aadt']); w.append(s1 - s0); lanes.append(L)
        hl = (inf.get('dataLanes') or 0) / (1 if inf.get('oneWay') else 2)
        ok.append(abs(hl - L) <= 1 and (inf.get('dataLanes') or 0) > 1)
pr = fm.predict(lon, lat, hdg, road)
p = np.array([q['aadt'] for q in pr]); y = np.array(y, float); w = np.array(w); ok = np.array(ok); lanes = np.array(lanes)


def rep(name, pred, m):
    e = np.log(pred[m]) - np.log(y[m]); ae = np.abs(e); ww = w[m]; o = np.argsort(ae); cw = np.cumsum(ww[o]) / ww.sum()
    print(f'{name:26s} km {ww.sum() / 1000:6.0f}  median {100 * (math.exp(ae[o][np.searchsorted(cw, 0.5)]) - 1):5.1f}%  '
          f'within 25% {100 * np.average(ae < math.log(1.25), weights=ww):4.1f}%  factor 2 '
          f'{100 * np.average(ae < math.log(2), weights=ww):4.1f}%  bias {100 * (math.exp(np.average(e, weights=ww)) - 1):+5.1f}%')


rep('flow model', p, ok)
rep('lanes x 22000 (builder)', lanes * 22000.0, ok)
rep('lanes x 40000 (0.8 mod)', lanes * 40000.0, ok)
print(f'runs left out (HPMS lanes disagree with OSM): {w[~ok].sum() / 1000:.0f} km')
