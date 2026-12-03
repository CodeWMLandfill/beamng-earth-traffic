"""Gravity through-flow on the road network (HPMS F1-3 sections; OSM motorway/trunk/primary at inference).
Each ~50 km zone sends trips to every other zone ~ pop_i*pop_j*f(dist); trips follow shortest-time paths;
a section's feature is the trip volume crossing it."""
import json, glob, numpy as np, pandas as pd, time, sys
from scipy.sparse import csr_matrix
from scipy.sparse.csgraph import dijkstra, connected_components
from scipy.spatial import cKDTree
import numba
sys.path.insert(0,__import__('os').path.dirname(__import__('os').path.abspath(__file__))); from features import xyz
t0=time.time()
G=0.01
rows=[]
for f in sorted(glob.glob('hpms/*.jsonl')):
    for l in open(f):
        r=json.loads(l)
        if 'a' not in r: continue
        try: fs=int(r['f_system']); fac=int(r['facility_type'])
        except: continue
        if fac not in (1,2): continue
        rows.append((r['a'][0],r['a'][1],r['b'][0],r['b'][1],fs,float(r.get('sectionlength') or 0.1),r.get('access_control')=='1'))
E=pd.DataFrame(rows,columns=['ax','ay','bx','by','fs','len','ac'])
print('edges',len(E),time.time()-t0,flush=True)
def cell(x,y): return np.floor(x/G).astype(np.int64)*1000000+np.floor(y/G).astype(np.int64)
ca=cell(E.ax.values,E.ay.values); cb=cell(E.bx.values,E.by.values)
uniq,inv=np.unique(np.r_[ca,cb],return_inverse=True)
na=inv[:len(E)]; nb=inv[len(E):]; N=len(uniq)
spd=np.where(E.ac|(E.fs==1),105.0,75.0)
km=E.len.values*1.609; tt=km/spd*60
m=na!=nb
A=csr_matrix((np.r_[tt[m],tt[m]],(np.r_[na[m],nb[m]],np.r_[nb[m],na[m]])),shape=(N,N))
A.sum_duplicates()
# collapse duplicates by min: rebuild with min weight
coo=A.tocoo()
# connect nearby nodes (gaps between sections/states): link nodes within 1.5 km
ny=(uniq%1000000)*G+G/2; nx=(uniq//1000000)*G+G/2
nx=np.where(uniq<0, ((uniq - (uniq%1000000))//1000000)*G+G/2, nx)
P=xyz(nx,ny); T=cKDTree(P)
pairs=T.query_pairs(1.5,output_type='ndarray')
d=np.linalg.norm(P[pairs[:,0]]-P[pairs[:,1]],axis=1)
wt=d/40*60+0.5
A=csr_matrix((np.r_[tt[m],tt[m],wt,wt],(np.r_[na[m],nb[m],pairs[:,0],pairs[:,1]],np.r_[nb[m],na[m],pairs[:,1],pairs[:,0]])),shape=(N,N))
# keep min of duplicate entries
A=A.tocoo(); df=pd.DataFrame(dict(i=A.row,j=A.col,w=A.data)).groupby(['i','j']).w.min().reset_index()
A=csr_matrix((df.w.values,(df.i.values,df.j.values)),shape=(N,N))
nc,lab=connected_components(A,directed=False)
print('nodes',N,'components',nc,'largest',np.bincount(lab).max(),time.time()-t0,flush=True)
# population to nodes
pops=[]
for fn in ('pop_us.npz','pop_ak.npz','pop_hi.npz'):
    z=np.load(fn); a=z['a']; res=float(z['res'])
    rr,cc=np.nonzero(a>1)
    pops.append(np.c_[float(z['lon0'])+(cc+0.5)*res, float(z['lat1'])-(rr+0.5)*res, a[rr,cc]])
pops=np.vstack(pops)
dd,ii=T.query(xyz(pops[:,0],pops[:,1]),distance_upper_bound=60)
ok=np.isfinite(dd)
npop=np.bincount(ii[ok],weights=pops[ok,2],minlength=N)
# zones: 0.5 deg cells of nodes, centroid = node with most pop
zc=np.floor(nx/0.5).astype(np.int64)*10000+np.floor(ny/0.5).astype(np.int64)
zdf=pd.DataFrame(dict(z=zc,p=npop,n=np.arange(N)))
zp=zdf.groupby('z').p.sum(); zcent=zdf.sort_values('p').groupby('z').n.last()
Z=pd.DataFrame(dict(p=zp,c=zcent)); Z=Z[Z.p>5000]
print('zones',len(Z),Z.p.sum(),time.time()-t0,flush=True)
zn=Z.c.values; zpp=Z.p.values; zx=P[zn]
@numba.njit
def accum(order,pred,w,out):
    f=w.copy()
    for k in range(len(order)-1,-1,-1):
        n=order[k]; p=pred[n]
        if p>=0: f[p]+=f[n]
    for n in range(len(f)): out[n]+=f[n]
    return out
DS=(30.0,120.0,400.0)  # trip length scales, km
flow=np.zeros((len(DS),N))
B=64
for s0 in range(0,len(zn),B):
    src=zn[s0:s0+B]
    dist,pred=dijkstra(A,indices=src,return_predecessors=True,limit=900)
    for k in range(len(src)):
        dk=dist[k]; reach=np.isfinite(dk)
        order=np.argsort(np.where(reach,dk,np.inf))[:reach.sum()]
        de=np.linalg.norm(zx-P[src[k]],axis=1)
        for j,D in enumerate(DS):
            w=np.zeros(N)
            g=zpp[s0+k]*zpp*np.exp(-de/D)/1e9; g[s0+k]=0
            w[zn]=g; w[~reach]=0
            accum(order,pred[k].astype(np.int64),w,flow[j])
    print(s0,time.time()-t0,flush=True)
np.savez_compressed('graphflow.npz',uniq=uniq,flow=flow,G=G,npop=npop)
print('done',time.time()-t0)
