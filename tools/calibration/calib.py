import os
HERE=os.path.dirname(os.path.abspath(__file__))
import sys, json, random, numpy as np; sys.path.insert(0,HERE); from harness import rt
real=json.load(open(HERE+'/real.json')); stp=json.load(open(HERE+'/stprof.json')); dpl=json.load(open(HERE+'/dpl.json'))['dpl']
def run(over, N=60, seed=1, profile='pems', quiet=False, dplmax=1e9):
    lua=rt(); g=lua.globals(); H=g.H
    for k,v in over.items(): g.config.v[k]=v
    rng=random.Random(seed); slow=np.zeros(24); cnt=np.zeros(24); durs=[]; starts=[]; congcorr=0
    prof=real['profile_free']['weekday'] if profile=='pems' else None
    for n in range(N):
        o=dict(km=rng.uniform(15,25), lanes=rng.choice([2,3,3,4]), gap=rng.uniform(1500,3500), share=rng.uniform(0.04,0.14),
               dailyPerLane=min(dplmax, rng.choice(dpl)))
        o['split']=o['share']
        if profile=='station': o['profile']=lua.table_from({'weekday':lua.table_from(rng.choice(stp))})
        elif profile=='default': pass
        elif prof: o['profile']=lua.table_from({'weekday':lua.table_from(prof)})
        cor=H.corridor(lua.table_from(o))
        rows=list(H.day(cor, rng.randrange(1,10**6)).values())
        M=np.array([[c=='1' for c in r] for r in rows])  # 288 x n
        for t in range(M.shape[0]): slow[t*24//M.shape[0]]+=M[t].sum(); cnt[t*24//M.shape[0]]+=M.shape[1]
        if M.any(): congcorr+=1
        for i in range(M.shape[1]):
            col=M[:,i]; t=0
            while t<len(col):
                if col[t]:
                    u=t
                    while u<len(col) and col[u]: u+=1
                    if u-t>=4: durs.append((u-t)*5); starts.append(t/12)
                    t=u
                else: t+=1
    sh=slow/cnt
    res=dict(slow=sh.round(4).tolist(), share_all=float(slow.sum()/cnt.sum()), corridors_with_jam=congcorr/N,
             dur=np.percentile(durs,[25,50,75,90]).tolist() if durs else None, n_eps=len(durs),
             start_hist=np.histogram(starts,bins=np.arange(0,24.01,1))[0].tolist())
    return res
def score(r):
    t=np.array(real['slow_hour_wd']); s=np.array(r['slow'])
    return float(np.sqrt(np.mean((s-t)**2)))
if __name__=='__main__':
    over=json.loads(sys.argv[1]) if len(sys.argv)>1 else {}
    prof=sys.argv[2] if len(sys.argv)>2 else 'pems'
    dm=float(sys.argv[3]) if len(sys.argv)>3 else 1e9
    r=run(over, profile=prof, dplmax=dm); r['rmse']=score(r)
    t=real['slow_hour_wd']
    print(json.dumps(over), prof, 'rmse %.4f'%r['rmse'], 'all %.3f (real %.3f)'%(r['share_all'], np.mean(t)), 'jam corridors', r['corridors_with_jam'])
    print(' sim ', ' '.join('%4.1f'%(100*x) for x in r['slow']))
    print(' real', ' '.join('%4.1f'%(100*x) for x in t))
    print(' dur p25/50/75/90', r['dur'], 'real', real['episodes']['dur'], 'n', r['n_eps'])
