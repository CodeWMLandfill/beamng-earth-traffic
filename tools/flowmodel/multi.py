import numpy as np, pandas as pd, lightgbm as lgb, json, sys, os
from sklearn.model_selection import GroupKFold
SHIP=['lanes_dir','access_full','ref_type','ref_digits','ref_major','ref_spur','pop1','pop3','pop10','pop30','pop100','pop300','corr40_min','corr40_sum','corr120_min','corr120_sum','d_core','d_metro','d_bigmetro','fwy_km3','fwy_km15','fwy_km50','ramp_km1.5','ramp_km5','routes2','poi1','poi3','poi10','poi30']
S=pd.read_parquet('segments2.parquet')
S=S[(S.stateid!=19)&(S.aadt>=100)&S.lanes_dir.notna()&(S.lanes_dir<=8)].copy(); S['lanes_dir']=S.lanes_dir.round().clip(1,8)
S['region']='US'; S['w']=S.sectionlength; S['y']=np.log(S.aadt); S['counted']=True; S['mwf']=S.access_full==1
regs=sys.argv[1].split(',') if len(sys.argv)>1 else ['GB','NZ','AU-NSW']
WF=float(os.environ.get('WF','5'))
F=pd.concat([pd.read_parquet(f'st_{r}.parquet') for r in regs])
F=F[F.aadt>=100].copy(); F['y']=np.log(F.aadt); F['w']=WF; F['mwf']=F.mw
P=dict(objective='huber',alpha=0.5,learning_rate=0.05,num_leaves=31,min_data_in_leaf=300,feature_fraction=0.8,bagging_fraction=0.8,bagging_freq=1,lambda_l2=1.0,verbose=-1,num_threads=4,seed=1)
def fit(D): return lgb.train(P,lgb.Dataset(D[SHIP],D.y,weight=D.w),600)
def rep(name,p,T):
    e=p-T.y.values; a=np.abs(e)
    return f"{name:24s} n {len(T):5d} median {100*(np.exp(np.median(a))-1):5.1f}%  within25 {100*np.mean(a<np.log(1.25)):4.1f}%  f2 {100*np.mean(a<np.log(2)):4.1f}%  bias {100*(np.exp(np.median(e))-1):+5.1f}% (median)"
mus=fit(S)
for r in regs:
    tr=pd.concat([S,F[F.region!=r]]); m=fit(tr)
    T=F[(F.region==r)&F.counted]
    for nm,mk in (('motorway',T.mwf),('other',~T.mwf)):
        TT=T[mk]
        print(r,nm); print('  '+rep('US only',mus.predict(TT[SHIP]),TT)); print('  '+rep('US + other countries',m.predict(TT[SHIP]),TT))
# US check: leave-states-out with all foreign in training (5 folds to save time)
pred=np.zeros(len(S)); pu=np.zeros(len(S))
for tr,te in GroupKFold(5).split(S,groups=S.stateid):
    pred[te]=fit(pd.concat([S.iloc[tr],F])).predict(S.iloc[te][SHIP])
fw=(S.access_full==1).values; e=np.abs(pred-S.y.values)[fw]; w=S.w.values[fw]; o=np.argsort(e); cw=np.cumsum(w[o])/w.sum()
print('US freeway held-out states, with foreign in training: median %.1f%%'%(100*(np.exp(e[o][np.searchsorted(cw,.5)])-1)))
