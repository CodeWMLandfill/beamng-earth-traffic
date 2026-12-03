import numpy as np, pandas as pd
D=pd.read_parquet('tmas_prof.parquet'); D=D[D.fs.isin(['1','2','3'])].copy()
H=[f'h{k}' for k in range(24)]
D['cls']=np.where(D.fs=='3','arterial','motorway')
D['vb']=pd.cut(D.aadt_dir,[0,5000,15000,40000,1e9],labels=['<5k','5-15k','15-40k','>40k']).astype(str)
# asymmetry: pair the two directions of a station
D['am']=D[[f'h{k}' for k in range(6,10)]].sum(1); D['pm']=D[[f'h{k}' for k in range(15,19)]].sum(1)
g=D.groupby(['state','sid'])
D['ndir']=g.dir.transform('count')
D['amrank']=g.am.rank(ascending=False,method='first')  # 1 = AM-heavy (inbound-like) direction
D['sgn']=np.where(D.ndir==2,np.where(D.amrank==1,1.0,-1.0),0.0)
Y=D[H].values
def err(P): return 100*np.abs(P-Y).sum(1)/2   # % of the day's traffic put in the wrong hour
res={}
states=D.state.unique()
pred={k:np.zeros_like(Y) for k in ('national','class_vol','class_vol_asym','state_group')}
for s in states:
    te=(D.state==s).values; tr=~te; T=D[tr]
    m1=T.groupby(['cls','urban'])[H].mean(); m2=T.groupby(['cls','urban','vb'])[H].mean()
    # asymmetry component per group from paired stations
    P2=T[T.ndir==2]
    asym=P2.assign(**{h:P2[h]*P2.sgn for h in H}).groupby(['cls','urban','vb'])[H].mean()  # mean of sgn*shape = (amheavy-other)/2
    sym=P2.groupby(['cls','urban','vb'])[H].mean()
    Te=D[te]
    k1=list(zip(Te.cls,Te.urban)); k2=list(zip(Te.cls,Te.urban,Te.vb))
    pred['national'][te]=m1.loc[k1].values
    pred['class_vol'][te]=m2.loc[k2].values
    a=asym.reindex(k2).fillna(0).values; sy=sym.reindex(k2).values
    sy=np.where(np.isnan(sy),m2.loc[k2].values,sy)
    pred['class_vol_asym'][te]=sy+a*Te.sgn.values[:,None]
# in-state group (what the builder's grade-B profile uses), leave-one-station-out
grp=D.groupby(['state','cls','urban'])[H]
s_=grp.transform('sum'); n_=grp.transform('count')
pred['state_group']=((s_-D[H])/(n_.values-1).clip(1)).values
for k,P in pred.items():
    e=err(P); w=D.aadt_dir.values
    res[k]=dict(mean_err_pct=round(e.mean(),2), vol_weighted=round(np.average(e,weights=w),2))
for k,v in res.items(): print(f'{k:16s}',v)
for k in ('sat','sun'):
    print(k, D.groupby(['cls','urban'])[k].median().round(3).to_dict())
print(D.groupby(['cls','urban','vb']).size())
P2=D[D.ndir==2].copy()
tot=P2.groupby(['state','sid']).aadt_dir.transform('sum'); P2['split']=P2.aadt_dir/tot
x=P2[P2.amrank==1]
print('daily direction split (AM-heavy direction share): median %.3f, p10 %.3f, p90 %.3f, |dev|>5%% share %.2f'%(x.split.median(),x.split.quantile(.1),x.split.quantile(.9),((x.split-0.5).abs()>0.05).mean()))
# export profile tables
H=[f'h{k}' for k in range(24)]; Sh=[f's{k}' for k in range(24)]; U=[f'u{k}' for k in range(24)]
out={}
for (c,u,vb),g in D.groupby(['cls','urban','vb']):
    if len(g)<20: continue
    p2=g[g.ndir==2]
    asym=(p2[H].mul(p2.sgn,axis=0)).mean().values if len(p2)>=20 else np.zeros(24)
    out[f"{c}|{'U' if u else 'R'}|{vb}"]=dict(n=len(g),weekday=np.round(g[H].mean().values,4).tolist(),saturday=np.round(g[Sh].mean().values,4).tolist(),
        sunday=np.round(g[U].mean().values,4).tolist(),sat_factor=round(g.sat.median(),3),sun_factor=round(g.sun.median(),3),inbound_asym=np.round(asym,4).tolist())
import json; json.dump(dict(source='FHWA TMAS 2023, data.transportation.gov kv7k-jsg5; shares of the day per hour, by road class, urban/rural, one-direction AADT band. inbound_asym: add to the weekday profile for the direction with the morning peak (toward the city), subtract for the other.',groups=out),open('flowprofiles.json','w'),separators=(',',':'))
print(len(out),'profile groups')
