"""Check the flow model against counting stations outside the training data (any country): station file from the
country builder (one JSON line per station-direction: lat, lon, dirAadt, both, lanes, fclass, chainRef, counted...)
plus that country's pack (for the motorway network around each station).

  python tools/flowmodel/validate_stations.py --stations GB_stations.jsonl --pack <folder holding us/GB> \
      --region GB --pop <pop npz> --places <places npz> [--counted-only]
"""
import argparse, glob, json, math, os, sys
from collections import defaultdict
import numpy as np
sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), '..'))
from usdata import flowmodel  # noqa: E402

ap = argparse.ArgumentParser()
ap.add_argument('--stations', required=True); ap.add_argument('--pack', required=True); ap.add_argument('--region', required=True)
ap.add_argument('--pop', required=True); ap.add_argument('--places', required=True)
ap.add_argument('--model', default=flowmodel.MODEL_PATH); ap.add_argument('--counted-only', action='store_true')
ap.add_argument('--out'); ap.add_argument('--trunk-as-motorway', action='store_true')
a = ap.parse_args()
chains = [json.load(open(f)) for f in sorted(glob.glob(os.path.join(a.pack, a.region, a.region + '[0-9]*.json')))]
z = np.load(a.pop); pop = flowmodel.Grid(z['a'].astype(float), float(z['lon0']), float(z['lat1']))
z = np.load(a.places); places = flowmodel.Grid(z['a'].astype(float), float(z['lon0']), float(z['lat1']))
fm = flowmodel.FlowModel.__new__(flowmodel.FlowModel)
fm.m = flowmodel.load(a.model); fm.ctx = flowmodel.Context(chains, pop, places, flowmodel.chain_is_motorway); fm.urban_cut = fm.m['urban_pop3_log1p']
# chain points with headings, for the heading at each station
cl, ch = [], []
for c in chains:
    P = c['points']
    for k in range(1, len(P)):
        cl.append(((P[k][1] + P[k - 1][1]) / 2, (P[k][0] + P[k - 1][0]) / 2))
        ch.append(math.atan2(P[k][0] - P[k - 1][0], (P[k][1] - P[k - 1][1]) * math.cos(math.radians(P[k][0]))))
from scipy.spatial import cKDTree  # noqa: E402
T = cKDTree(flowmodel._xyz(np.array([p[0] for p in cl]), np.array([p[1] for p in cl])))
st = defaultdict(list)
for line in open(a.stations):
    r = json.loads(line)
    if r.get('dirAadt') and (r.get('counted') or not a.counted_only):
        st[(r['id'], round(r['lat'], 4), round(r['lon'], 4))].append(r)
rows = []
for key, rs in st.items():
    d = [r for r in rs if not r.get('both')]
    if len(d) >= 2:
        aadt = sum(r['dirAadt'] for r in d[:2])
    else:
        aadt = 2 * (d[0] if d else rs[0])['dirAadt']
    r = rs[0]
    rows.append(dict(lon=r['lon'], lat=r['lat'], aadt=aadt, lanes=r.get('lanes') or 2, mw=r.get('fclass') == 1,
                     ref=r.get('chainRef') or '', counted=bool(r.get('counted')), semi=r.get('semiPct')))
lon = np.array([r['lon'] for r in rows]); lat = np.array([r['lat'] for r in rows])
_, ix = T.query(flowmodel._xyz(lon, lat))
hdg = np.array(ch)[ix]
road = []
for r in rows:
    f = flowmodel.road_features(r['lanes'], r['mw'] or a.trunk_as_motorway, r['ref']); f['_ref'] = r['ref']; road.append(f)
pr = fm.predict(lon, lat, hdg, road)
p = np.array([q['aadt'] for q in pr]); y = np.array([r['aadt'] for r in rows]); L = np.array([r['lanes'] for r in rows], float)
mw = np.array([r['mw'] for r in rows])
lite = fm.m['lite']


def lite_pred(r):
    t = lite['motorway' if r['mw'] else 'trunk']['any']
    return t.get(str(int(min(6, max(1, r['lanes'])))), 20000)


pl = np.array([lite_pred(r) for r in rows], float)


def rep(name, pred, m):
    if not m.any():
        return
    e = np.log(pred[m]) - np.log(y[m]); ae = np.abs(e)
    print(f'  {name:28s} n {m.sum():5d}  median {100 * (math.exp(np.median(ae)) - 1):5.1f}%  within 25% '
          f'{100 * np.mean(ae < math.log(1.25)):4.1f}%  factor 2 {100 * np.mean(ae < math.log(2)):4.1f}%  '
          f'bias {100 * (math.exp(np.mean(e)) - 1):+5.1f}%')


for name, m in (('motorway', mw), ('other dual carriageway', ~mw), ('all', np.ones(len(y), bool))):
    print(f'{a.region} {name} (stations)')
    rep('flow model', p, m)
    rep('flow model, country-calibrated', p * math.exp(np.median(np.log(y) - np.log(p))), m)
    rep('lite table (lanes x class)', pl, m)
    rep('lanes x 22000', L * 22000, m)
    rep('lanes x 40000 (0.8 mod)', L * 40000, m)
semi = np.array([r['semi'] if r['semi'] is not None else np.nan for r in rows], float)
sp = np.array([100 * q['semi'] for q in pr]); k = np.isfinite(semi)
if k.any():
    print(f'  semi share: model MAE {np.mean(np.abs(sp[k] - semi[k])):.1f} pp, fixed 8 % MAE {np.mean(np.abs(8 - semi[k])):.1f} pp '
          f'(mean real {semi[k].mean():.1f} %, model {sp[k].mean():.1f} %, n {k.sum()})')
if a.out:
    json.dump(dict(y=y.tolist(), p=p.tolist(), mw=mw.tolist(), lanes=L.tolist(), lon=lon.tolist(), lat=lat.tolist()), open(a.out, 'w'))
