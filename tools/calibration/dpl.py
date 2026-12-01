import os
HERE=os.path.dirname(os.path.abspath(__file__))
import sys,json,numpy as np,pandas as pd
p=pd.read_csv(sys.argv[1]); MPH=1.609344
p['day']=(p.timestep-1)//288; p['dow']=(4+p.day)%7
p['q']=p.flow*12; p['v']=p.speed*MPH; p['k']=p.q/p.v.clip(lower=1)
lanes=(p.k/(p.occupy.clip(lower=1e-3)/0.0064)).groupby(p.location).median().round().clip(1,6)
w=p[(p.dow<5)&(p.day!=3)]
d=(w.groupby(['location','day']).flow.sum()/w.location.map(lanes).groupby([w.location,w.day]).first()).groupby(level=0).mean()
json.dump(dict(dpl=d.round(0).tolist(), lanes=lanes.tolist()),open(HERE+'/dpl.json','w'))
print(np.percentile(d,[10,25,50,75,90]).round(0))
