import numpy as np, pandas as pd, sys, os
sys.path.insert(0,__import__('os').path.dirname(__import__('os').path.abspath(__file__))); from features import xyz, Pop
from scipy.spatial import cKDTree
X=pd.read_parquet('sections.parquet')
z=np.load('graphflow.npz'); uniq=z['uniq']; G=float(z['G'])
cy=np.mod(uniq,1000000); cx=(uniq-cy)//1000000
T=cKDTree(xyz(cx*G+G/2,cy*G+G/2))
d,i=T.query(xyz(X.lon.values,X.lat.values),k=4)
fl=z['flow']
for j,D in enumerate((30,120,400)):
    v=fl[j][i].max(1); v[d[:,0]>2]=np.nan
    X[f'gflow{D}']=np.log1p(v)
if os.path.exists('places_us.npz'):
    p=np.load('places_us.npz'); res=float(p['res'])
    lon0,lat1=-170.0,72.0; H=int(round((72-18)/res)); W=int(round(110/res))
    a=np.zeros((H,W),np.float32)
    r=((lat1-(p['cy']+0.5)*res)/res).astype(int); c=(((p['cx']+0.5)*res-lon0)/res).astype(int)
    k=(r>=0)&(r<H)&(c>=0)&(c<W); np.add.at(a,(r[k],c[k]),p['n'][k])
    np.savez_compressed('placesgrid_us.npz',a=a,lon0=lon0,lat1=lat1,res=res)
    PG=Pop(['placesgrid_us.npz'])
    for rr in (1,3,10,30):
        X[f'poi{rr}']=np.log1p(PG.box(X.lon.values,X.lat.values,rr))
X.to_parquet('sections2.parquet')
X['cell']=(np.floor(X.lon/0.1)).astype(int).astype(str)+'_'+(np.floor(X.lat/0.1)).astype(int).astype(str)
key=['stateid','route_id','aadt','through_lanes','cell']
X['through_lanes']=X.through_lanes.fillna(-1)
num=[c for c in X.columns if c not in key+['cell','route_id']]
agg={c:'mean' for c in num}; agg['sectionlength']='sum'
S=X.groupby(key,dropna=False).agg(agg).reset_index()
S.to_parquet('segments2.parquet'); print(len(S))
