import os
HERE=os.path.dirname(os.path.abspath(__file__))
import sys,json,random,numpy as np; sys.path.insert(0,HERE); from harness import rt
real=json.load(open(HERE+'/real.json')); dpl=json.load(open(HERE+'/dpl.json'))['dpl']
lua=rt(); H=lua.globals().H
rng=random.Random(3); slow=np.zeros(24); cnt=np.zeros(24)
P=lua.table_from({k:lua.table_from(real['profile_free'][k]) for k in ['weekday','saturday','sunday']})
for n in range(40):
    dt=rng.choice(['saturday','sunday'])
    o=dict(km=rng.uniform(15,25), lanes=rng.choice([2,3,3,4]), gap=rng.uniform(1500,3500), share=rng.uniform(0.04,0.14), dailyPerLane=rng.choice(dpl))
    o['split']=o['share']; o['profile']=P
    rows=list(H.day(H.corridor(lua.table_from(o)), rng.randrange(1,10**6), dt).values())
    for t,r in enumerate(rows): slow[t*24//len(rows)]+=r.count('1'); cnt[t*24//len(rows)]+=len(r)
print('sim weekend ', ' '.join('%4.1f'%(100*x) for x in slow/cnt), ' all %.2f'%(100*slow.sum()/cnt.sum()))
print('real weekend', ' '.join('%4.1f'%(100*x) for x in real['slow_hour_we']), ' all %.2f'%(100*np.mean(real['slow_hour_we'])))
