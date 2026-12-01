import os
HERE=os.path.dirname(os.path.abspath(__file__))
import sys,json,random,numpy as np; sys.path.insert(0,HERE); from harness import rt
stp=json.load(open(HERE+'/stprof.json')); dpl=json.load(open(HERE+'/dpl.json'))['dpl']
lua=rt(); H=lua.globals().H
rng=random.Random(1); D={'merge':[], 'other':[]}; nspan=[]
for n in range(30):
    o=dict(km=rng.uniform(15,25), lanes=rng.choice([2,3,3,4]), gap=rng.uniform(1500,3500), share=rng.uniform(0.04,0.14), dailyPerLane=rng.choice(dpl))
    o['split']=o['share']; o['profile']=lua.table_from({'weekday':lua.table_from(rng.choice(stp))})
    cor=H.corridor(lua.table_from(o)); cw=cor.cways.a
    merges={cw.ramps[j].cell for j in range(1,len(cw.ramps)+1) if cw.ramps[j].kind=='on'}
    M=np.array([[c=='1' for c in r] for r in H.day(cor, rng.randrange(1,10**6)).values()])
    for i in range(M.shape[1]):
        col=M[:,i]; t=0
        while t<len(col):
            if col[t]:
                u=t
                while u<len(col) and col[u]: u+=1
                if u-t>=4:
                    D['merge' if (i+1) in merges else 'other'].append((u-t)*5)
                    # how many neighbouring cells slow at the episode start (jam length in cells)
                    nspan.append(M[t, max(0,i-5):i+6].sum())
                t=u
            else: t+=1
for k,v in D.items(): print(k, len(v), np.percentile(v,[25,50,75]) if v else '')
nspan=np.array(nspan); print('episodes whose jam spans <=2 cells at start: %.0f%%'%(100*(nspan<=2).mean()))
