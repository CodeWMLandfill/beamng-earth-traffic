import numpy as np, pandas as pd, lightgbm as lgb, sys, json
from sklearn.model_selection import GroupKFold
S=pd.read_parquet('segments2.parquet')
S=S[(S.stateid!=19)&(S.aadt>=100)&S.lanes_dir.notna()&(S.lanes_dir<=8)].copy()
S['lanes_dir']=S.lanes_dir.round().clip(1,8)
S['urban']=(S.urban_id<99999).astype(int)
S['y']=np.log(S.aadt)
S['w']=S.sectionlength
FEATS=['lanes_dir','access_full','ref_type','ref_digits','ref_major','ref_spur',
 'pop1','pop3','pop10','pop30','pop100','pop300','corr40_min','corr40_sum','corr120_min','corr120_sum',
 'd_core','d_metro','d_bigmetro','fwy_km3','fwy_km15','fwy_km50','ramp_km1.5','ramp_km5','routes2','gflow30','gflow120','gflow400','poi1','poi3','poi10','poi30']
if len(sys.argv)>1: FEATS=[f for f in FEATS if f not in sys.argv[1].split(',')]
P=dict(objective='regression',learning_rate=0.05,num_leaves=63,min_data_in_leaf=100,feature_fraction=0.8,bagging_fraction=0.8,bagging_freq=1,lambda_l2=1.0,verbose=-1,num_threads=4)
import os; P.update(json.loads(os.environ.get('LGBP','{}'))); NR=int(os.environ.get('NR','600'))
gkf=GroupKFold(n_splits=10)
pred=np.zeros(len(S))
for k,(tr,te) in enumerate(gkf.split(S,groups=S.stateid)):
    m=lgb.train(P,lgb.Dataset(S.iloc[tr][FEATS],S.y.iloc[tr],weight=S.w.iloc[tr]),num_boost_round=NR)
    pred[te]=m.predict(S.iloc[te][FEATS])
S['pred']=pred
S['b_old']=np.log(S.lanes_dir*22000); S['b_now']=np.log(S.lanes_dir*40000)
S['b_oracle']=np.log(S.lanes_dir*np.where(S.urban==1,40000,12500))
def met(e,w):
    a=np.abs(e); o=np.argsort(a); cw=np.cumsum(w[o])/w.sum()
    med=a[o][np.searchsorted(cw,0.5)]
    return dict(med_abs_pct=round(100*(np.exp(med)-1),1), within25=round(100*(w*(a<np.log(1.25))).sum()/w.sum(),1),
                within50=round(100*(w*(a<np.log(1.5))).sum()/w.sum(),1), factor2=round(100*(w*(a<np.log(2))).sum()/w.sum(),1),
                bias_pct=round(100*(np.exp((w*e).sum()/w.sum())-1),1), rmse_log=round(np.sqrt((w*e*e).sum()/w.sum()),3))
res={}
for sub,mask in (('freeway (full access control)',S.access_full==1),('other F1-3',S.access_full!=1),('all',S.y==S.y)):
    T=S[mask]
    res[sub]={k:met((T[k]-T.y).values,T.w.values) for k in ('pred','b_old','b_now','b_oracle')}
    vy=T.y; r2=1-((T.w*(T.pred-vy)**2).sum()/(T.w*(vy-np.average(vy,weights=T.w))**2).sum())
    res[sub]['pred']['r2_log']=round(r2,3)
print(json.dumps(res,indent=1))
S[['stateid','aadt','pred','lanes_dir','access_full','urban','w','lon','lat','b_now','b_oracle']].to_parquet('cv_pred.parquet')
