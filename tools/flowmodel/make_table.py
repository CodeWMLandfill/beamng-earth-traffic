import glob, sys, numpy as np, pandas as pd, time
sys.path.insert(0,__import__('os').path.dirname(__import__('os').path.abspath(__file__))); from features import *  # noqa: F401,F403
t=time.time()
d=load_hpms(sorted(glob.glob('hpms/*.jsonl')))
d=d[d.aadt>0]
print('sections',len(d),time.time()-t,flush=True)
ramps=d[d.facility_type==4]
main=d[d.facility_type.isin([1,2])].copy()
main=main[main.f_system.isin([1,2,3])]
pop=Pop(['pop_us.npz','pop_ak.npz','pop_hi.npz'])
F=build(main,pop); print('loc feats',time.time()-t,flush=True)
N=network(main, main.facility_type.isin([1,2]), ramps, pop); print('net feats',time.time()-t,flush=True)
X=pd.concat([main[['stateid','county_id','f_system','urban_id','route_id','aadt','aadt_single_unit','aadt_combination','k_factor','dir_factor','speed_limit','through_lanes','facility_type','access_control','sectionlength','lon','lat']],F,N],axis=1)
X.to_parquet('sections.parquet')
# count segments: same state, route, aadt, lanes, within a 10 km cell
X['cell']=(np.floor(X.lon/0.1)).astype(int).astype(str)+'_'+(np.floor(X.lat/0.1)).astype(int).astype(str)
key=['stateid','route_id','aadt','through_lanes','cell']
X['through_lanes']=X.through_lanes.fillna(-1)
num=[c for c in X.columns if c not in key+['cell','route_id']]
X['w']=X.sectionlength
agg={c:'mean' for c in num}; agg['sectionlength']='sum'
S=X.groupby(key,dropna=False).agg(agg).reset_index()
print('segments',len(S),time.time()-t)
S.to_parquet('segments.parquet')
