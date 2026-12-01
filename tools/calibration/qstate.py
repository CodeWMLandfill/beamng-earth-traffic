import sys,numpy as np,pandas as pd
p=pd.read_csv(sys.argv[1]); MPH=1.609344
p['q']=p.flow*12; p['v']=p.speed*MPH; p['k']=p.q/p.v.clip(lower=1)
lanes=(p.k/(p.occupy.clip(lower=1e-3)/0.0064)).groupby(p.location).median().round().clip(1,6)
p['kl']=p.k/p.location.map(lanes); p['ql']=p.q/p.location.map(lanes)
c=p[p.speed<45]
print('real queue (speed<45mph): k/lane p25/50/75', np.percentile(c.kl,[25,50,75]).round(1), 'q/lane', np.percentile(c.ql,[25,50,75]).round(0), 'v', np.percentile(c.v,[25,50,75]).round(0))
