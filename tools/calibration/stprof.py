import os
HERE=os.path.dirname(os.path.abspath(__file__))
import sys,json,numpy as np,pandas as pd
p=pd.read_csv(sys.argv[1]); p['day']=(p.timestep-1)//288; p['tod']=(p.timestep-1)%288; p['dow']=(4+p.day)%7
cong=p.groupby('location').apply(lambda g:(g.speed<45).mean())
w=p[(p.dow<5)&(p.day!=3)&p.location.isin(cong[cong<0.005].index)]
h=w.groupby(['location',w.tod//12]).flow.mean().unstack()
h=h.div(h.sum(axis=1),axis=0)
am=h[[6,7,8]].sum(axis=1); pm=h[[15,16,17]].sum(axis=1)
print(len(h),'AM/PM ratio pct', np.percentile(am/pm,[10,25,50,75,90]).round(2), 'peak hour share pct', np.percentile(h.max(axis=1),[10,50,90]).round(4))
json.dump(h.round(5).values.tolist(), open(HERE+'/stprof.json','w'))
