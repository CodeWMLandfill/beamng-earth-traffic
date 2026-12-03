import numpy as np, pandas as pd, lightgbm as lgb, json, sys; sys.argv=sys.argv[:1]
from sklearn.model_selection import GroupKFold
exec(open(__import__('os').path.join(__import__('os').path.dirname(__import__('os').path.abspath(__file__)),'train.py')).read().split("P=dict")[0].replace("import numpy as np, pandas as pd, lightgbm as lgb, sys, json",""))
FEATS=FEATS+['pop_rank_dummy'] if False else FEATS
T=S[S.aadt_combination.notna()&S.aadt_single_unit.notna()].copy()
T['comb']=(T.aadt_combination/T.aadt).clip(0,0.9); T['su']=(T.aadt_single_unit/T.aadt).clip(0,0.9)
T=T[(T.comb+T.su)<0.95]
P=dict(objective='regression',learning_rate=0.05,num_leaves=63,min_data_in_leaf=100,feature_fraction=0.8,bagging_fraction=0.8,bagging_freq=1,verbose=-1,num_threads=4)
res={}
for tgt,base in (('comb',0.08),('su',None)):
    y=T[tgt].values; pred=np.zeros(len(T))
    for tr,te in GroupKFold(10).split(T,groups=T.stateid):
        m=lgb.train(P,lgb.Dataset(T.iloc[tr][FEATS],y[tr],weight=T.w.iloc[tr]),600)
        pred[te]=m.predict(T.iloc[te][FEATS])
    T[tgt+'_pred']=pred
    w=T.w.values
    fwy=(T.access_full==1).values
    for nm,mk in (('freeway',fwy),('all',np.ones(len(T),bool))):
        e=np.abs(pred-y)[mk]; ww=w[mk]
        b=np.abs((base if base is not None else np.average(y,weights=w))-y)[mk]
        res[f'{tgt}/{nm}']=dict(mean_share=round(100*np.average(y[mk],weights=ww),1), model_mae_pp=round(100*np.average(e,weights=ww),2), const_mae_pp=round(100*np.average(b,weights=ww),2),
            model_within3pp=round(100*np.average(e<0.03,weights=ww),1), const_within3pp=round(100*np.average(b<0.03,weights=ww),1))
print(json.dumps(res,indent=1))
T[['stateid','comb','comb_pred','su','su_pred','w','access_full']].to_parquet('cv_truck.parquet')
