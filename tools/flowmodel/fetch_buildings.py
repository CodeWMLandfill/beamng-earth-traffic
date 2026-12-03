import sys, time, numpy as np
sys.path.insert(0,__import__('os').path.join(__import__('os').path.dirname(__import__('os').path.abspath(__file__)),'..'))
from usdata import flowmodel
import pyarrow.fs as pfs, pyarrow.parquet as pq
name=sys.argv[1]; bb=tuple(map(float,sys.argv[2].split(',')))
fs=pfs.S3FileSystem(anonymous=True, region='us-west-2')
base='overturemaps-us-west-2/release/2026-11-18.0/theme=buildings/type=building/'
files=[f.path for f in fs.get_file_info(pfs.FileSelector(base)) if f.path.endswith('.parquet')]
g=flowmodel.Grid.empty(bb); t=time.time(); n=0
for fi,f in enumerate(files):
    pf=pq.ParquetFile(f,filesystem=fs)
    for rg in range(pf.num_row_groups):
        md=pf.metadata.row_group(rg); keep=True
        for ci in range(md.num_columns):
            c=md.column(ci); st=c.statistics
            if st is None or not st.has_min_max: continue
            if c.path_in_schema=='bbox.xmin' and (st.max<bb[0] or st.min>bb[2]): keep=False
            if c.path_in_schema=='bbox.ymin' and (st.max<bb[1] or st.min>bb[3]): keep=False
        if not keep: continue
        tb=pf.read_row_group(rg,columns=['bbox']); b=tb['bbox'].combine_chunks()
        x=b.field('xmin').to_numpy(); y=b.field('ymin').to_numpy()
        k=(x>=bb[0])&(x<bb[2])&(y>=bb[1])&(y<bb[3]); n+=k.sum()
        g.add_points(x[k],y[k],np.ones(int(k.sum())))
    if fi%32==0: print(fi,n,time.time()-t,flush=True)
np.savez_compressed(f'cache/bld_{name}.npz',a=g.a.astype(np.float32),lon0=g.lon0,lat1=g.lat1)
print('done',n,time.time()-t)
