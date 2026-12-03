import pyarrow.parquet as pq, pyarrow.fs as pfs, pyarrow.compute as pc, numpy as np, time, os, sys
fs=pfs.S3FileSystem(anonymous=True, region='us-west-2')
base='overturemaps-us-west-2/release/2026-11-18.0/theme=places/type=place/'
files=[f.path for f in fs.get_file_info(pfs.FileSelector(base)) if f.path.endswith('.parquet')]
print(len(files),flush=True)
res=32/3600; out={}
t=time.time()
for f in files:
    pf=pq.ParquetFile(f,filesystem=fs)
    for rg in range(pf.num_row_groups):
        st=pf.metadata.row_group(rg)
        # skip row groups outside bbox using column stats of bbox.xmin / ymin
        keep=True
        for ci in range(st.num_columns):
            c=st.column(ci)
            if c.path_in_schema in ('bbox.xmin','bbox.ymin') and c.statistics is not None and c.statistics.has_min_max:
                lo,hi=c.statistics.min,c.statistics.max
                if c.path_in_schema=='bbox.xmin' and (hi<-170 or lo>-60): keep=False
                if c.path_in_schema=='bbox.ymin' and (hi<18 or lo>72): keep=False
        if not keep: continue
        tb=pf.read_row_group(rg,columns=['bbox','confidence'])
        x=tb['bbox'].combine_chunks().field('xmin').to_numpy(); y=tb['bbox'].combine_chunks().field('ymin').to_numpy()
        cf=tb['confidence'].to_numpy(zero_copy_only=False)
        k=(x>-170)&(x<-60)&(y>18)&(y<72)&(cf>0.5)
        cx=np.floor(x[k]/res).astype(np.int64); cy=np.floor(y[k]/res).astype(np.int64)
        key=cx*100000+cy
        u,n=np.unique(key,return_counts=True)
        for a,b in zip(u,n): out[a]=out.get(a,0)+b
    print(f,len(out),time.time()-t,flush=True)
k=np.array(list(out.keys())); n=np.array(list(out.values()))
cy=np.mod(k,100000); cx=(k-cy)//100000
np.savez_compressed('places_us.npz',cx=cx,cy=cy,n=n,res=res)
print('done',n.sum())
