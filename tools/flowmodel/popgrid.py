import rasterio, numpy as np, sys, time, re, concurrent.futures as cf
# usage: popgrid.py name lon0,lat0,lon1,lat1   -> pop_<name>.npz, 32 arcsec cells holding people per cell
name=sys.argv[1]; b=tuple(map(float,sys.argv[2].split(',')))
F=32; res=F/3600.0
BASE='https://dataforgood-fb-data.s3.amazonaws.com/hrsl-cogs/hrsl_general/'
vrt=open('hrsl.vrt').read()
srcs=sorted(set(re.findall(r'relativeToVRT="1">([^<]+)<',vrt)))
W=int(round((b[2]-b[0])/res)); H=int(round((b[3]-b[1])/res))
out=np.zeros((H,W),np.float32)
def one(s):
    with rasterio.open('/vsicurl/'+BASE+s) as d:
        bb=d.bounds
        if bb.right<b[0] or bb.left>b[2] or bb.top<b[1] or bb.bottom>b[3]: return None
        a=np.nan_to_num(d.read(1,out_shape=(d.height//F,d.width//F))).astype(np.float32)
        return s,bb,a
with rasterio.Env(GDAL_DISABLE_READDIR_ON_OPEN='EMPTY_DIR'):
  with cf.ThreadPoolExecutor(6) as ex:
    for r in ex.map(one,srcs):
        if r is None: continue
        s,bb,a=r
        h,w=a.shape
        # cell centres of a
        lons=bb.left+(np.arange(w)+0.5)*(bb.right-bb.left)/w
        lats=bb.top-(np.arange(h)+0.5)*(bb.top-bb.bottom)/h
        ci=((lons-b[0])/res).astype(int); ri=((b[3]-lats)/res).astype(int)
        okc=(ci>=0)&(ci<W); okr=(ri>=0)&(ri<H)
        if not okc.any() or not okr.any(): continue
        sub=a[np.ix_(okr,okc)]
        np.add.at(out,(ri[okr][:,None],ci[okc][None,:]),sub)
        print(s,a.sum(),flush=True)
print(name,out.shape,out.sum())
np.savez_compressed(f'pop_{name}.npz',a=out,lon0=b[0],lat1=b[3],res=res)
