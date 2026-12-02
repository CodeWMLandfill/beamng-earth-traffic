import os
HERE=os.path.dirname(os.path.abspath(__file__))
import sys,os,json,random,numpy as np; sys.path.insert(0,HERE); from harness import rt
stp=json.load(open(HERE+'/stprof.json')); dpl=json.load(open(HERE+'/dpl.json'))['dpl']
lua=rt(); g=lua.globals(); H=g.H
for k,v in (json.loads(sys.argv[1]) if len(sys.argv)>1 else {}).items(): g.config.v[k]=v
rng=random.Random(1); K=[];Q=[];V=[]
for n in range(20):
    o=dict(km=rng.uniform(15,25), lanes=rng.choice([2,3,3,4]), gap=rng.uniform(1500,3500), share=rng.uniform(0.04,0.14), dailyPerLane=min(30000,rng.choice(dpl)))
    o['split']=o['share']; o['profile']=lua.table_from({'weekday':lua.table_from(rng.choice(stp))})
    k,q,v=H.queueStates(H.corridor(lua.table_from(o)), rng.randrange(1,10**6))
    K+=list(k.values()); Q+=list(q.values()); V+=list(v.values())
print('sim queue: k/lane', np.percentile(K,[25,50,75]).round(1), 'q/lane', np.percentile(Q,[25,50,75]).round(0), 'v', np.percentile(V,[25,50,75]).round(0), 'n', len(K))
