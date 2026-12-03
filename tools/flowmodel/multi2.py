import numpy as np, pandas as pd, lightgbm as lgb, os
from sklearn.model_selection import GroupKFold
exec(open(os.path.join(os.path.dirname(os.path.abspath(__file__)),'multi.py')).read().split('def rep')[0].replace("regs=sys.argv[1].split(',') if len(sys.argv)>1 else ['GB','NZ','AU-NSW']","regs=['GB','NZ','AU-NSW']"))
F=F[F.counted].copy()
mus=fit(S)
def stats(e):
    a=np.abs(e); return f"median {100*(np.exp(np.median(a))-1):5.1f}%  f2 {100*np.mean(a<np.log(2)):4.1f}%"
rs=np.random.RandomState(0)
for r in regs:
    R=F[F.region==r].copy(); R['blk']=(np.floor(R.lon/1.0)).astype(int)*1000+(np.floor(R.lat/1.0)).astype(int)
    pin=np.zeros(len(R)); pus=mus.predict(R[SHIP]); pcal=np.zeros(len(R))
    other=F[F.region!=r]
    for tr,te in GroupKFold(5).split(R,groups=R.blk):
        m=fit(pd.concat([S,other,R.iloc[tr]])); pin[te]=m.predict(R.iloc[te][SHIP])
        # calibration only: US model + per-class median offset from the training blocks
        A=R.iloc[tr]; off={k:np.median(A.y[A.mwf==k]-pus[tr][(A.mwf==k).values]) for k in (True,False)}
        pcal[te]=pus[te]+np.array([off[k] for k in R.iloc[te].mwf])
    for nm,mk in (('motorway',R.mwf.values),('other',~R.mwf.values)):
        c=mk&R.counted.values; y=R.y.values[c]
        print(f"{r:7s} {nm:8s} n {c.sum():5d} | US only {stats(pus[c]-y)} | US + class offset from own counts {stats(pcal[c]-y)} | trained with own counts {stats(pin[c]-y)}")
