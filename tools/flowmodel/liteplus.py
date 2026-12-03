"""In-game fallback model: lanes, motorway, and population boxes from a 0.25 deg world building grid shipped in the mod."""
import numpy as np, pandas as pd, lightgbm as lgb, json, os, sys
from sklearn.model_selection import GroupKFold
R=0.25; H,W=int(180/R),int(360/R)
A=np.load(os.environ.get('WB','world_bld_005.npy'))
f=int(round(R/0.05)); G=A.reshape(H,f,W,f).sum((1,3))
# quantised log values exactly as shipped: q = round(log1p(count)*QS), 0..93
QS=93/np.log1p(G.max()); Q=np.clip(np.round(np.log1p(G)*QS),0,93).astype(np.int16)
Gq=np.expm1(Q/QS)        # what the game reconstructs
S=np.zeros((H+1,W+1)); S[1:,1:]=Gq.cumsum(0).cumsum(1)
def box(lon,lat,k):
    r=np.clip(((90-lat)/R).astype(int),0,H-1); c=np.clip(((lon+180)/R).astype(int),0,W-1)
    r0=np.clip(r-k,0,H); r1=np.clip(r+k+1,0,H); c0=np.clip(c-k,0,W); c1=np.clip(c+k+1,0,W)
    return S[r1,c1]-S[r0,c1]-S[r1,c0]+S[r0,c0]
K=(0,1,2,5)
def feats(lon,lat,lanes,mw):
    X=pd.DataFrame({'lanes_dir':np.clip(np.round(lanes),1,8),'motorway':mw.astype(float)})
    for k in K: X[f'b{k}']=np.log1p(box(lon,lat,k))
    return X
LF=['lanes_dir','motorway']+[f'b{k}' for k in K]
S_=pd.read_parquet('segments2.parquet')
S_=S_[(S_.stateid!=19)&(S_.aadt>=100)&S_.lanes_dir.notna()&(S_.lanes_dir<=8)].copy()
X=feats(S_.lon.values,S_.lat.values,S_.lanes_dir.values,(S_.access_full==1).values); X['y']=np.log(S_.aadt.values); X['w']=S_.sectionlength.values; X['g']=S_.stateid.values; X['region']='US'
F=[]
for r in ('GB','NZ','AU-NSW')+tuple(x for x in os.environ.get('MORE','').split(',') if x):
    st=pd.read_parquet(f'st_{r}.parquet'); st=st[st.counted&(st.aadt>=100)]
    x=feats(st.lon.values,st.lat.values,st.lanes.values.astype(float),st.mw.values.astype(bool)); x['y']=np.log(st.aadt.values); x['w']=5.0; x['g']=r; x['region']=r; F.append(x)
F=pd.concat(F)
P=dict(objective='huber',alpha=0.5,learning_rate=0.05,num_leaves=15,min_data_in_leaf=300,feature_fraction=0.9,bagging_fraction=0.8,bagging_freq=1,verbose=-1,num_threads=4,seed=1)
NR=300
def fit(D): return lgb.train(P,lgb.Dataset(D[LF],D.y,weight=D.w),NR)
D=pd.concat([X,F])
pred=np.zeros(len(D))
for tr,te in GroupKFold(10).split(D,groups=D.g.astype(str)):
    pred[te]=fit(D.iloc[tr]).predict(D.iloc[te][LF])
D['pred']=pred
def med(e,w=None):
    a=np.abs(e)
    if w is None: return 100*(np.exp(np.median(a))-1)
    o=np.argsort(a); cw=np.cumsum(w[o])/w.sum(); return 100*(np.exp(a[o][np.searchsorted(cw,.5)])-1)
U=D[D.region=='US']
for mwv,nm in ((1,'freeway'),(0,'other')):
    u=U[U.motorway==mwv]; print(f'US {nm}: lite+ held-out-state median {med((u.pred-u.y).values,u.w.values):.1f}%')
for r in F.region.unique():
    for mwv,nm in ((1,'motorway'),(0,'other')):
        u=D[(D.region==r)&(D.motorway==mwv)]
        if len(u): print(f'{r} {nm}: leave-country-out median {med((u.pred-u.y).values):.1f}% (n {len(u)})')
m=fit(D)
sys.path.insert(0,'/home/user/work/src')
d=m.dump_model(); trees=[]
for t in d['tree_info']:
    feat=[];thr=[];left=[];right=[];miss=[];val=[]
    def walk(n):
        i=len(feat); feat.append(-1);thr.append(0);left.append(-1);right.append(-1);miss.append(0);val.append(0)
        if 'leaf_value' in n: val[i]=round(n['leaf_value'],4); return i
        feat[i]=n['split_feature']; thr[i]=float(n['threshold']); miss[i]=(1 if n['default_left'] else 0)
        left[i]=walk(n['left_child']); right[i]=walk(n['right_child']); return i
    walk(t['tree_structure']); trees.append([feat,thr,left,right,miss,val])
# grid as rows of printable chars (33 + q), empty rows skipped; run of '!' = 0
rows={}
for r in range(H):
    q=Q[r]
    nz=np.nonzero(q)[0]
    if len(nz)==0: continue
    c0,c1=nz[0],nz[-1]+1
    rows[str(r)]=[int(c0),''.join(chr(33+int(v)) for v in q[c0:c1])]
out=dict(v=1,res=R,qscale=float(QS),boxes=list(K),features=LF,trees=trees,rows=rows,
         source='Overture buildings 2026-11-18 per 0.25 deg cell (log1p count x qscale, chars from 33); trees: LightGBM on HPMS 2024 + GB/NZ/AU-NSW counted stations')
json.dump(out,open(os.environ.get('OUT','worldflow.json'),'w'),separators=(',',':'))
print('size',os.path.getsize(os.environ.get('OUT','worldflow.json')),'trees',len(trees),'rows',len(rows))
# reference predictions for the Lua test
ref=[(-122.33,47.61,3,1),(-117.0,47.7,2,1),(-110.0,44.0,2,1),(-0.12,51.5,3,1),(151.2,-33.87,3,0)]
X0=feats(np.array([r[0] for r in ref]),np.array([r[1] for r in ref]),np.array([r[2] for r in ref],float),np.array([r[3] for r in ref],bool))
print('REF',json.dumps([[*r,round(float(np.exp(p)))] for r,p in zip(ref,m.predict(X0[LF]))]))
