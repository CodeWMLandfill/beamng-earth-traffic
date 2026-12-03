import argparse, glob, json, math, os, sys
from collections import defaultdict
import numpy as np, pandas as pd
sys.path.insert(0,os.path.join(os.path.dirname(os.path.abspath(__file__)),'..'))
from usdata import flowmodel
from scipy.spatial import cKDTree
region,stations,pack,popf,plf=sys.argv[1:6]
chains=[json.load(open(f)) for f in sorted(glob.glob(os.path.join(pack,region,region+'[0-9]*.json')))]
z=np.load(popf); pop=flowmodel.Grid(z['a'].astype(float),float(z['lon0']),float(z['lat1']))
z=np.load(plf); places=flowmodel.Grid(z['a'].astype(float),float(z['lon0']),float(z['lat1']))
ctx=flowmodel.Context(chains,pop,places,flowmodel.chain_is_motorway)
cl,ch=[],[]
for c in chains:
    P=c['points']
    for k in range(1,len(P)):
        cl.append(((P[k][1]+P[k-1][1])/2,(P[k][0]+P[k-1][0])/2)); ch.append(math.atan2(P[k][0]-P[k-1][0],(P[k][1]-P[k-1][1])*math.cos(math.radians(P[k][0]))))
T=cKDTree(flowmodel._xyz(np.array([p[0] for p in cl]),np.array([p[1] for p in cl])))
st=defaultdict(list)
for line in open(stations):
    r=json.loads(line)
    if r.get('dirAadt'): st[(r['id'],round(r['lat'],4),round(r['lon'],4))].append(r)
rows=[]
for key,rs in st.items():
    d=[r for r in rs if not r.get('both')]
    aadt=sum(r['dirAadt'] for r in d[:2]) if len(d)>=2 else 2*(d[0] if d else rs[0])['dirAadt']
    r=rs[0]
    rows.append(dict(region=region,sid=str(r['id']),lon=r['lon'],lat=r['lat'],aadt=aadt,lanes=r.get('lanes') or 2,mw=r.get('fclass')==1,ref=r.get('chainRef') or '',
                     counted=bool(r.get('counted')),semi=r.get('semiPct'),truck=r.get('truckPct'),year=r.get('year')))
R=pd.DataFrame(rows)
_,ix=T.query(flowmodel._xyz(R.lon.values,R.lat.values)); hdg=np.array(ch)[ix]
road=[]
for r in rows:
    f=flowmodel.road_features(r['lanes'],r['mw'],r['ref']); f['_ref']=r['ref']; road.append(f)
F=pd.DataFrame(ctx.features(R.lon.values,R.lat.values,hdg,road))
out=pd.concat([R,F],axis=1); out.to_parquet(f'st_{region}.parquet'); print(region,len(out))
