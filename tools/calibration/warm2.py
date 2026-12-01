import os
HERE=os.path.dirname(os.path.abspath(__file__))
import sys, json, random, numpy as np; sys.path.insert(0,HERE); from harness import rt
stp=json.load(open(HERE+'/stprof.json')); dpl=json.load(open(HERE+'/dpl.json'))['dpl']
lua=rt(); g=lua.globals(); H=g.H; g.config.v.demandPoisson=False
for k,v in (json.loads(sys.argv[1]) if len(sys.argv)>1 else {}).items(): g.config.v[k]=v
rng=random.Random(5); N=int(sys.argv[2]) if len(sys.argv)>2 else 24
hours=[h/2 for h in range(48)]
warms=[float(x) for x in sys.argv[3].split(',')] if len(sys.argv)>3 else [0.25,0.5,1,1.5,2,3,4,6,8]
warms=warms+['3am','auto']
ok={w:0 for w in warms}; tot=0; worst={w:0 for w in warms}; bad={w:[] for w in warms}; cost={w:[] for w in warms}
for n in range(N):
    o=dict(km=rng.uniform(15,25), lanes=rng.choice([2,3,3,4]), gap=rng.uniform(1500,3500), share=rng.uniform(0.04,0.14), dailyPerLane=rng.choice(dpl))
    o['split']=o['share']; o['profile']=lua.table_from({'weekday':lua.table_from(rng.choice(stp))})
    cor=H.corridor(lua.table_from(o)); seed=rng.randrange(1,10**6)
    ref={round(r.h*2)/2: r for r in H.ref(cor, seed, 0.5).values()}
    for h in hours:
        r=ref[24+h]; tot+=1
        for w in warms:
            wh = ((h-3)%24 or 24) if w in ('3am','auto') else w
            if w=='3am' and wh<0.5: wh+=24  # just after 3am: warm a full day (never happens with 0.5 floor)
            s=H.warmModel(cor, h, seed) if w=='auto' else H.warmRun(cor, h, wh, seed)
            n_=r.n; mism=sum(1 for i in range(1,n_+1) if abs(s.v[i]-r.v[i])>15)
            vt_s=s.veh; vt_r=r.veh
            err=abs(vt_s-vt_r)/max(vt_r,50)
            good = err<0.05 and mism<=max(1,0.02*n_)
            ok[w]+=good; worst[w]=max(worst[w],err); cost[w].append(s.ms)
            if not good: bad[w].append(h)
for w in warms:
    bh=np.histogram(bad[w],bins=np.arange(0,24.01,2))[0].tolist()
    print(f'warm {w!s:>5}: converged {100*ok[w]/tot:5.1f}%  worst veh err {100*worst[w]:5.0f}%  cost ms med {np.median(cost[w]):5.1f} max {max(cost[w]):5.1f}  misses by 2h bin {bh}')
