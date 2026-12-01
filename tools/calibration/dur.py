import sys,numpy as np,pandas as pd
p=pd.read_csv(sys.argv[1]); p['day']=(p.timestep-1)//288; p['dow']=(4+p.day)%7
p=p[(p.dow<5)&(p.day!=3)]
cong=p.groupby('location').apply(lambda g:(g.speed<45).mean())
for gap in [0,3]:
  d=[]
  for s,g in p[p.location.isin(cong[cong>0.01].index)].groupby('location'):
    for day,gd in g.groupby('day'):
      x=(gd.sort_values('timestep').speed.values<45).astype(int)
      if gap:
        # fill short gaps
        i=0
        while i<len(x):
          if x[i]==0:
            j=i
            while j<len(x) and x[j]==0: j+=1
            if i>0 and j<len(x) and j-i<=gap: x[i:j]=1
            i=j
          else: i+=1
      i=0
      while i<len(x):
        if x[i]:
          j=i
          while j<len(x) and x[j]: j+=1
          if j-i>=4: d.append((j-i)*5)
          i=j
        else: i+=1
  print('gap',gap*5,'min: n',len(d),'p25/50/75/90',np.percentile(d,[25,50,75,90]))
