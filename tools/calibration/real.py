import sys, json, numpy as np, pandas as pd
p = pd.read_csv(sys.argv[1])
MPH=1.609344
p['day']=(p.timestep-1)//288; p['tod']=(p.timestep-1)%288; p['dow']=(4+p.day)%7
p['q']=p.flow*12; p['v']=p.speed*MPH; p['k']=p.q/p.v.clip(lower=1)
G=0.0064
lanes=(p.k/(p.occupy.clip(lower=1e-3)/G)).groupby(p.location).median().round().clip(1,6)
p['lanes']=p.location.map(lanes); p['ql']=p.q/p.lanes; p['kl']=p.k/p.lanes
p['dtype']=np.where(p.day==3,'holiday',np.where(p.dow<5,'weekday',np.where(p.dow==5,'saturday','sunday')))
cong=p.groupby('location').apply(lambda g:(g.speed<45).mean())
free=cong[cong<0.002].index
out={}
# 1 demand shares at free-flowing stations
prof={}
for dt in ['weekday','saturday','sunday','holiday']:
    g=p[p.location.isin(free)&(p.dtype==dt)]
    h=g.groupby([g.tod//12,'location','day']).q.mean().groupby(level=0).mean()
    prof[dt]=(h/h.sum()).round(4).tolist()
out['profile_free']=prof
# daily volume per lane per direction (free stations, weekday)
g=p[p.location.isin(free)&(p.dtype=='weekday')]
daily=g.groupby(['location','day']).ql.sum()/12
out['daily_per_lane_free']=dict(median=float(daily.median()),p25=float(daily.quantile(.25)),p75=float(daily.quantile(.75)))
g=p[(p.dtype=='weekday')]
daily=g.groupby(['location','day']).ql.sum()/12
out['daily_per_lane_all']=dict(median=float(daily.median()),p25=float(daily.quantile(.25)),p75=float(daily.quantile(.75)))
# peak hour factor K (peak hour share of daily) per station weekday
# 2 breakdown flow & discharge at congestion-capable stations
eps=[]
for s,gs in p[p.location.isin(cong[cong>0.01].index)].groupby('location'):
    gs=gs.sort_values('timestep'); slow=(gs.speed.values<45); ql=gs.ql.values; v=gs.v.values
    q15=pd.Series(ql).rolling(3).mean().values; tod=gs.tod.values; day=gs.day.values; dt=gs.dtype.values
    i=0;n=len(slow)
    while i<n:
        if slow[i]:
            j=i
            while j<n and slow[j]: j+=1
            if j-i>=4 and i>12 and not slow[i-12:i].any():
                pre=np.nanmax(q15[i-3:i]); dis=float(np.median(ql[i:j])); vpre=float(np.mean(v[i-3:i]))
                eps.append(dict(st=int(s),day=int(day[i]),dt=dt[i],start=tod[i]/12,dur=(j-i)*5,pre=pre,dis=dis,vpre=vpre,vin=float(np.median(v[i:j]))))
            i=j
        else: i+=1
E=pd.DataFrame(eps)
out['episodes']=dict(n=len(E),
  pre=E.pre.quantile([.1,.25,.5,.75,.9]).round(0).tolist(),
  dis=E.dis.quantile([.1,.25,.5,.75,.9]).round(0).tolist(),
  drop_med=float((1-E.dis/E.pre).median()),
  dur=E.dur.quantile([.25,.5,.75,.9]).tolist(),
  vpre_med=float(E.vpre.median()), vin_med=float(E.vin.median()),
  per_daytype={dt:dict(n=int((E.dt==dt).sum()), per_day=float((E.dt==dt).sum()/max(1,p[p.dtype==dt].day.nunique()))) for dt in ['weekday','saturday','sunday','holiday']},
  start_hist_wd=np.histogram(E[E.dt=='weekday'].start,bins=np.arange(0,24.01,1))[0].tolist(),
  dur_by_start=E[E.dt=='weekday'].groupby((E.start//2)*2).dur.median().to_dict())
# 3 speed-flow upper branch: median speed by flow/lane bin when uncongested (occ<0.12, speed>50mph)
u=p[(p.speed>50)]
b=pd.cut(u.ql,np.arange(0,2401,200)); sf=u.groupby(b,observed=True).v.agg(['median','size'])
out['speed_flow']={str(k):[round(r['median'],1),int(r['size'])] for k,r in sf.iterrows()}
# share of 5-min flow observations above thresholds
for thr in [1800,2000,2160,2300]: out.setdefault('q_above',{})[thr]=float((p.ql>thr).mean())
# congested share by hour weekday (all stations)
wd=p[p.dtype=='weekday']; out['slow_hour_wd']=wd.groupby(wd.tod//12).speed.apply(lambda x:(x<45).mean()).round(4).tolist()
we=p[p.dtype!='weekday']; out['slow_hour_we']=we.groupby(we.tod//12).speed.apply(lambda x:(x<45).mean()).round(4).tolist()
out['n_free']=len(free); out['n_cong_st']=int((cong>0.01).sum())
json.dump(out,open(sys.argv[2],'w'),indent=1,default=float)
print(json.dumps(out,default=float)[:4000])
