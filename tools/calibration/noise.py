import sys, numpy as np, pandas as pd
p=pd.read_csv(sys.argv[1]); p['day']=(p.timestep-1)//288; p['tod']=(p.timestep-1)%288
cong=p.groupby('location').apply(lambda g:(g.speed<45).mean()); free=cong[cong<0.002].index
cvs=[];pois=[];ac1=[];ac3=[]
for s,g in p[p.location.isin(free)].groupby('location'):
    g=g.sort_values('timestep'); f=g.flow.values.astype(float)
    m=pd.Series(f).rolling(13,center=True).mean().values
    ok=(m>100)&(g.tod.values>=72)&(g.tod.values<=240)  # 6:00-20:00, 5-min count >100
    r=(f/m)[ok]; cvs.append(np.nanstd(r)); pois.append(np.nanmean(1/np.sqrt(m[ok])))
    x=pd.Series(np.where(ok,f/m-1,np.nan)); ac1.append(x.autocorr(1)); ac3.append(x.autocorr(3))
cv=np.nanmedian(cvs); pc=np.nanmedian(pois)
print('5-min CV vs 1h mean', round(cv,4), 'poisson part', round(pc,4), 'extra', round(np.sqrt(max(cv**2-pc**2,0)),4), 'ac1', round(np.nanmedian(ac1),3),'ac3',round(np.nanmedian(ac3),3))
# 15-min CV
cvs=[]
for s,g in p[p.location.isin(free)].groupby('location'):
    g=g.sort_values('timestep'); f=pd.Series(g.flow.values.astype(float)).rolling(3).mean().values
    m=pd.Series(g.flow.values.astype(float)).rolling(13,center=True).mean().values
    ok=(m>100)&(g.tod.values>=72)&(g.tod.values<=240); cvs.append(np.nanstd((f/m)[ok]))
print('15-min CV', round(np.nanmedian(cvs),4))
# day-to-day variation of the same hour (weekdays): CV of hourly volume across weekdays
p['dow']=(4+p.day)%7; w=p[(p.dow<5)&(p.day!=3)&p.location.isin(free)]
hv=w.groupby(['location','day',w.tod//12]).flow.sum().unstack()
cvd=hv.groupby(level=0).apply(lambda d:(d.std()/d.mean())).median()
print('day-to-day CV by hour', cvd.round(3).tolist())
