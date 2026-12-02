import os
HERE=os.path.dirname(os.path.abspath(__file__))
import sys,json,random,numpy as np; sys.path.insert(0,HERE); from harness import rt
stp=json.load(open(HERE+'/stprof.json')); dpl=json.load(open(HERE+'/dpl.json'))['dpl']
lua=rt(); g=lua.globals(); H=g.H
rng=random.Random(21)
for n in range(12):
    o=dict(km=rng.uniform(15,25), lanes=rng.choice([2,3,3,4]), gap=rng.uniform(1500,3500), share=rng.uniform(0.04,0.14), dailyPerLane=min(30000,rng.choice(dpl)))
    o['split']=o['share']; o['profile']=lua.table_from({'weekday':lua.table_from(rng.choice(stp))})
    cor=H.corridor(lua.table_from(o)); sd=rng.randrange(1,10**6)
    r={round(x.h): x for x in H.run(cor,0,48,1,'weekday',sd).values()}
    print(n, 'full: 3am d1 slow %d veh %d rq %d | 3am d2 slow %d veh %d rq %d up %d | 18h d1 %d d2 %d'%(r[3].slow,r[3].veh,r[3].rampQ,r[27].slow,r[27].veh,r[27].rampQ,r[27].upQ,r[18].slow,r[42].slow))
