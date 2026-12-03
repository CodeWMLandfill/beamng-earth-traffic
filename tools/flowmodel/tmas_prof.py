import json, glob, os, numpy as np, pandas as pd, collections
rows=[]
for f in glob.glob('tmas/*.json'):
    st,sid=os.path.basename(f)[:-5].split('_',1)
    h,d=json.load(open(f))
    acc=collections.defaultdict(lambda: dict(v=np.zeros((3,24)),n=np.zeros(3),fs=None,ru=None))
    for r in h:
        try: dow=int(r['day_of_week']); hr=int(r['hours'][:2]); v=float(r['v'])
        except: continue
        dt=2 if dow==1 else 1 if dow==7 else 0
        a=acc[r['direction']]; a['v'][dt,hr]+=v; a['fs']=r.get('fsystem_cd'); a['ru']=r.get('rural_urban')
    for r in d:
        if r['direction'] in acc:
            dow=int(r['day_of_week']); dt=2 if dow==1 else 1 if dow==7 else 0
            acc[r['direction']]['n'][dt]+=int(r['nd'])
    for dr,a in acc.items():
        if (a['n']<[60,10,10]).any(): continue
        day=a['v']/a['n'][:,None]
        tot=day.sum(1)
        if tot[0]<200: continue
        rows.append(dict(state=int(st),sid=sid,dir=dr,fs=a['fs'],urban=a['ru']=='U',wd=tot[0],sat=tot[1]/tot[0],sun=tot[2]/tot[0],
                         aadt_dir=(5*tot[0]+tot[1]+tot[2])/7, **{f'h{k}':day[0,k]/tot[0] for k in range(24)},
                         **{f's{k}':day[1,k]/tot[1] for k in range(24)},**{f'u{k}':day[2,k]/tot[2] for k in range(24)}))
D=pd.DataFrame(rows); D.to_parquet('tmas_prof.parquet'); print(len(D), D.groupby(['fs','urban']).size())
