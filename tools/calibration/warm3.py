import os
HERE=os.path.dirname(os.path.abspath(__file__))
# Statistical warm-up check (demand noise on): slow-cell share at each hour, full-history runs vs warm-ups,
# averaged over corridors and seeds.
import sys, json, random, numpy as np; sys.path.insert(0,HERE); from harness import rt
stp=json.load(open(HERE+'/stprof.json')); dpl=json.load(open(HERE+'/dpl.json'))['dpl']
lua=rt(); g=lua.globals(); H=g.H
rng=random.Random(int(sys.argv[2]) if len(sys.argv)>2 else 9); N=int(sys.argv[1]) if len(sys.argv)>1 else 24
hours=[7,8,9,12,15,16,17,18,19,20,22]
warms=['0.25','1.5','4','8','auto']
full=np.zeros(len(hours)); W={w:np.zeros(len(hours)) for w in warms}; vF=np.zeros(len(hours)); vW={w:np.zeros(len(hours)) for w in warms}
for n in range(N):
    o=dict(km=rng.uniform(15,25), lanes=rng.choice([2,3,3,4]), gap=rng.uniform(1500,3500), share=rng.uniform(0.04,0.14), dailyPerLane=min(30000,rng.choice(dpl)))
    o['split']=o['share']; o['profile']=lua.table_from({'weekday':lua.table_from(rng.choice(stp))})
    cor=H.corridor(lua.table_from(o))
    ref={round(r.h): r for r in H.run(cor,0,48,1,'weekday',rng.randrange(1,10**6)).values()}
    for j,h in enumerate(hours):
        r=ref[24+h]; full[j]+=r.slow/r.n; vF[j]+=r.veh
        for w in warms:
            sd=rng.randrange(1,10**6)
            s=H.warmModel(cor,h,sd) if w=='auto' else H.warmRun(cor,h,float(w),sd)
            W[w][j]+=s.slow/s.n; vW[w][j]+=s.veh
json.dump(dict(full=full.tolist(),W={k:v.tolist() for k,v in W.items()},vF=vF.tolist(),vW={k:v.tolist() for k,v in vW.items()},N=N),open(HERE+'/w3_%s.json'%sys.argv[2],'w'))
print('hour        ', ' '.join('%5d'%h for h in hours))
print('full history', ' '.join('%5.1f'%(100*x/N) for x in full), ' (% cells slow)')
for w in warms:
    print('warm %-7s'%w, ' '.join('%5.1f'%(100*x/N) for x in W[w]), ' cars vs full: %+.1f%% worst hour %+.1f%%'%(100*(vW[w].sum()/vF.sum()-1), 100*min(vW[w]/vF-1, key=abs) if False else 100*max(vW[w]/vF-1, key=abs)))
