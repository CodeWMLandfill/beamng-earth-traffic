import numpy as np, pandas as pd, lightgbm as lgb, json, sys
from sklearn.model_selection import GroupKFold
SHIP=['lanes_dir','access_full','ref_type','ref_digits','ref_major','ref_spur',
 'pop1','pop3','pop10','pop30','pop100','pop300','corr40_min','corr40_sum','corr120_min','corr120_sum',
 'd_core','d_metro','d_bigmetro','fwy_km3','fwy_km15','fwy_km50','ramp_km1.5','ramp_km5','routes2','poi1','poi3','poi10','poi30']
S=pd.read_parquet('segments2.parquet')
import os; EX=int(os.environ.get('EXCL','0'))
S=S[(S.stateid!=EX)&(S.stateid!=19)&(S.aadt>=100)&S.lanes_dir.notna()&(S.lanes_dir<=8)].copy(); S['lanes_dir']=S.lanes_dir.round().clip(1,8)
S['w']=S.sectionlength; S['y']=np.log(S.aadt)
P=dict(objective='huber',alpha=0.5,learning_rate=0.05,num_leaves=31,min_data_in_leaf=300,feature_fraction=0.8,bagging_fraction=0.8,bagging_freq=1,lambda_l2=1.0,verbose=-1,num_threads=4,seed=1)
def compact(m):
    d=m.dump_model(); trees=[]
    for t in d['tree_info']:
        feat=[];thr=[];left=[];right=[];dl=[];val=[]
        def walk(n):
            i=len(feat); feat.append(-1);thr.append(0);left.append(-1);right.append(-1);dl.append(0);val.append(0)
            if 'leaf_value' in n:
                val[i]=round(n['leaf_value'],5); return i
            assert n['decision_type']=='<='
            feat[i]=n['split_feature']; thr[i]=float(n['threshold']); dl[i]=(1 if n['default_left'] else 0) if n.get('missing_type')=='NaN' else 2
            left[i]=walk(n['left_child']); right[i]=walk(n['right_child']); return i
        walk(t['tree_structure'])
        trees.append([feat,thr,left,right,dl,val])
    return dict(features=d['feature_names'],trees=trees)
out={'version':1,'trained':'2026-12-03','data':'FHWA HPMS 2024 (F1-F3 mainline, 50 states + DC, Iowa excluded), Meta HRSL population, Overture places 2026-11-18',
     'target':'log two-way AADT'}
FOR=[r for r in os.environ.get('FOREIGN','').split(',') if r]
if FOR:
    Fx=pd.concat([pd.read_parquet(f'st_{r}.parquet') for r in FOR]); Fx=Fx[Fx.counted&(Fx.aadt>=100)].copy()
    Fx['y']=np.log(Fx.aadt); Fx['w']=float(os.environ.get('WF','5'))
    out['data']+=', counted stations: '+', '.join(f"{r} {int((Fx.region==r).sum())}" for r in FOR)+' (weight %s miles each)'%os.environ.get('WF','5')
    TR=pd.concat([S[SHIP+['y','w']],Fx[SHIP+['y','w']]])
else:
    TR=S
m=lgb.train(P,lgb.Dataset(TR[SHIP],TR.y,weight=TR.w),600)
out['aadt']=compact(m)
# self-check of the compact evaluator
def ev(model,x):
    s=0.0
    for feat,thr,left,right,dl,val in model['trees']:
        i=0
        while feat[i]>=0:
            v=x[feat[i]]
            go_left = (0.0<=thr[i] if dl[i]==2 else dl[i]==1) if v!=v else v<=thr[i]
            i=left[i] if go_left else right[i]
        s+=val[i]
    return s
X=S[SHIP].values[:500]; a=m.predict(S[SHIP].iloc[:500]); b=np.array([ev(out['aadt'],x) for x in X])
print('max eval diff',np.abs(a-b).max())
# semi (combination truck) share
T=S[S.aadt_combination.notna()&S.aadt_single_unit.notna()].copy()
T['comb']=(T.aadt_combination/T.aadt).clip(0,0.9); T['su']=(T.aadt_single_unit/T.aadt).clip(0,0.9); T=T[(T.comb+T.su)<0.95]
Pq=dict(P); Pq['objective']='regression'
out['semi_share']=compact(lgb.train(Pq,lgb.Dataset(T[SHIP],T.comb,weight=T.w),300))
out['single_unit_share']=float(np.average(T.su,weights=T.w))
# urban flag from population (matches HPMS urban area codes) for profile choice
S['urb']=(S.urban_id<99999)
best=max(((np.average((S.pop3>=t)==S.urb,weights=S.w),t) for t in np.arange(6,12,0.1)))
out['urban_pop3_log1p']=round(best[1],2); print('urban rule acc',best)
# lite table for the game: weighted median AADT by lanes x motorway x ref class
S['refc']=np.where(S.ref_type==0,np.where(S.ref_major==1,'major',np.where(S.ref_spur==1,'spur','national')),np.select([S.ref_type==1,S.ref_type==2],['us','state'],'none'))
S['mw']=np.where(S.access_full==1,'motorway','trunk')
S['L']=S.lanes_dir.clip(1,6).astype(int)
def wmed(g):
    o=np.argsort(g.y.values); cw=np.cumsum(g.w.values[o])/g.w.sum(); return g.y.values[o][np.searchsorted(cw,0.5)]
lite={}
for (mw,rc,L),g in S.groupby(['mw','refc','L']):
    if g.w.sum()>50: lite.setdefault(mw,{}).setdefault(rc,{})[int(L)]=int(round(np.exp(wmed(g)),-2))
for (mw,L),g in S.groupby(['mw','L']):
    lite.setdefault(mw,{}).setdefault('any',{})[int(L)]=int(round(np.exp(wmed(g)),-2))
for mw in lite:
    for rc in lite[mw]:
        t=lite[mw][rc]; prev=0
        for L in sorted(t):
            t[L]=max(t[L],prev); prev=t[L]
out['lite']=lite
# leave-state-out check of the lite table
pred=np.zeros(len(S))
for tr,te in GroupKFold(10).split(S,groups=S.stateid):
    A=S.iloc[tr]; tab={k:wmed(g) for k,g in A.groupby(['mw','refc','L']) if g.w.sum()>20}; tab2={k:wmed(g) for k,g in A.groupby(['mw','L'])}
    B=S.iloc[te]; pred[te]=[tab.get((a,b,c),tab2.get((a,c),np.log(20000))) for a,b,c in zip(B.mw,B.refc,B.L)]
F=S.access_full==1; e=np.abs(pred-S.y)[F]; w=S.w[F]; o=np.argsort(e.values); cw=np.cumsum(w.values[o])/w.sum()
print('lite table freeway median err %.1f%%, factor2 %.1f%%'%(100*(np.exp(e.values[o][np.searchsorted(cw,0.5)])-1),100*np.average(e<np.log(2),weights=w)))
print(json.dumps(lite,indent=0)[:1500])
json.dump(out,open(os.environ.get('OUT','flowmodel.json'),'w'),separators=(',',':'))
import os; print('size',os.path.getsize('flowmodel.json'))
