import numpy as np, time, sys, concurrent.futures as cf
import pyarrow.fs as pfs, pyarrow.parquet as pq
R=0.05   # degrees; coarsen later
H,W=int(180/R),int(360/R)
fs=pfs.S3FileSystem(anonymous=True, region='us-west-2')
base='overturemaps-us-west-2/release/2026-11-18.0/theme=buildings/type=building/'
files=[f.path for f in fs.get_file_info(pfs.FileSelector(base)) if f.path.endswith('.parquet')]
t=time.time()
def one(f):
    a=np.zeros((H,W),np.float32)
    pf=pq.ParquetFile(f,filesystem=fs)
    for rg in range(pf.num_row_groups):
        tb=pf.read_row_group(rg,columns=['bbox']); b=tb['bbox'].combine_chunks()
        x=b.field('xmin').to_numpy(); y=b.field('ymin').to_numpy()
        r=np.clip(((90-y)/R).astype(int),0,H-1); c=np.clip(((x+180)/R).astype(int),0,W-1)
        np.add.at(a,(r,c),1)
    return a
tot=np.zeros((H,W),np.float32); n=0
with cf.ThreadPoolExecutor(6) as ex:
    for a in ex.map(one,files):
        tot+=a; n+=1
        if n%16==0: print(n,tot.sum(),time.time()-t,flush=True); np.save('world_bld_partial.npy',tot)
np.save('world_bld_005.npy',tot); print('done',tot.sum(),time.time()-t)
