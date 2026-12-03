"""HPMS sections -> one row per count segment with OSM-derivable + location features."""
import json, glob, re, numpy as np, pandas as pd, sys
from scipy.spatial import cKDTree
R_EARTH=6371.0
def xyz(lon,lat):
    lo=np.radians(lon); la=np.radians(lat)
    return np.c_[np.cos(la)*np.cos(lo),np.cos(la)*np.sin(lo),np.sin(la)]*R_EARTH
def chord(km): return 2*R_EARTH*np.sin(km/(2*R_EARTH))

def num(s, k):
    return pd.to_numeric(s.get(k), errors='coerce') if k in s else np.nan

def load_hpms(files):
    rows=[]
    for f in files:
        for l in open(f):
            r=json.loads(l)
            if 'm' not in r: continue
            rows.append(r)
    d=pd.DataFrame(rows)
    for k in ['stateid','f_system','facility_type','access_control','through_lanes','dir_through_lanes','speed_limit','urban_id','aadt','aadt_single_unit','aadt_combination','k_factor','dir_factor','route_signing','route_number','nhs','sectionlength','county_id']:
        d[k]=pd.to_numeric(d.get(k),errors='coerce')
    d['lon']=d.m.str[0].astype(float); d['lat']=d.m.str[1].astype(float)
    ax=d.a.str[0].astype(float); ay=d.a.str[1].astype(float); bx=d.b.str[0].astype(float); by=d.b.str[1].astype(float)
    d['hdg']=np.arctan2((by-ay),(bx-ax)*np.cos(np.radians(d.lat)))
    d=d.drop(columns=['a','b','m'])
    return d

# ---------------------------------------------------------------- population grids
class Pop:
    def __init__(self, files):
        self.g=[]
        for f in files:
            z=np.load(f); a=z['a'].astype(np.float64)
            S=np.zeros((a.shape[0]+1,a.shape[1]+1)); S[1:,1:]=a.cumsum(0).cumsum(1)
            self.g.append(dict(a=a,S=S,lon0=float(z['lon0']),lat1=float(z['lat1']),res=float(z['res'])))
    def _grid(self, lon, lat):
        for g in self.g:
            H,W=g['a'].shape
            if g['lon0']<=lon<g['lon0']+W*g['res'] and g['lat1']-H*g['res']<lat<=g['lat1']: return g
        return None
    def box(self, lon, lat, rkm):
        """people within a square of half-width rkm around each point (vectorised over arrays of same grid)"""
        out=np.full(len(lon),np.nan)
        for g in self.g:
            H,W=g['a'].shape; res=g['res']
            m=(lon>=g['lon0'])&(lon<g['lon0']+W*res)&(lat<=g['lat1'])&(lat>g['lat1']-H*res)
            if not m.any(): continue
            r=(g['lat1']-lat[m])/res; c=(lon[m]-g['lon0'])/res
            hr=rkm/(111.32*res); hc=hr/np.cos(np.radians(lat[m]))
            r0=np.clip(np.round(r-hr),0,H).astype(int); r1=np.clip(np.round(r+hr),0,H).astype(int)
            c0=np.clip(np.round(c-hc),0,W).astype(int); c1=np.clip(np.round(c+hc),0,W).astype(int)
            S=g['S']; v=S[r1,c1]-S[r0,c1]-S[r1,c0]+S[r0,c0]
            # scale for clipped/rounded area
            area_true=(2*hr)*(2*hc); area=np.maximum((r1-r0)*(c1-c0),1)
            out[m]=v*np.minimum(area_true/area,4)
        return out
    def cells(self, min_density, min_pop_box=None, box_km=25):
        """centres of cells with density >= min_density people/km2 (optionally with box pop >= min_pop_box)"""
        L=[]
        for g in self.g:
            a=g['a']; H,W=a.shape; res=g['res']
            rr,cc=np.nonzero(a>0)
            lat=g['lat1']-(rr+0.5)*res; lon=g['lon0']+(cc+0.5)*res
            area=(res*111.32)**2*np.cos(np.radians(lat))
            k=a[rr,cc]/area>=min_density
            lon,lat=lon[k],lat[k]
            if min_pop_box:
                pb=self.box(lon,lat,box_km); k=pb>=min_pop_box; lon,lat=lon[k],lat[k]
            L.append(np.c_[lon,lat])
        return np.vstack(L)

REF_RX=re.compile(r'(\d+)')
def build(d, pop, ramps=None):
    lon=d.lon.values; lat=d.lat.values
    f=pd.DataFrame(index=d.index)
    fac=d.facility_type
    lt=d.through_lanes
    f['lanes_dir']=np.where(d.dir_through_lanes.notna(), d.dir_through_lanes, np.where(fac==2, lt/2, lt))
    f['lanes_dir']=f.lanes_dir.where(f.lanes_dir>0)
    f['access_full']=(d.access_control==1).astype(float).where(d.access_control.notna())
    sig=d.route_signing
    rid=d.route_id.fillna('').astype(str)
    isI=(sig==1)|rid.str.contains(r'(?:^|[~\s_-])I[~\s_-]*0*\d',regex=True)
    f['ref_type']=np.select([isI,sig==2,sig==3],[0,1,2],3)  # 0 interstate/national motorway,1 US/national road,2 state,3 other/none
    rn=d.route_number
    f['ref_num']=rn
    f['ref_digits']=np.floor(np.log10(rn.clip(lower=1)))+1
    f['ref_major']=((f.ref_type==0)&(rn<100)&(rn%5==0)).astype(float)
    f['ref_spur']=((f.ref_type==0)&(rn>=100)).astype(float)
    for r in (1,3,10,30,100,300):
        f[f'pop{r}']=np.log1p(pop.box(lon,lat,r))
    # corridor: population boxes ahead/behind along heading
    for D,rb in ((40,20),(120,40)):
        dx=D*np.cos(d.hdg.values)/(111.32*np.cos(np.radians(lat))); dy=D*np.sin(d.hdg.values)/111.32
        p1=pop.box(lon+dx,lat+dy,rb); p2=pop.box(lon-dx,lat-dy,rb)
        f[f'corr{D}_min']=np.log1p(np.minimum(p1,p2)); f[f'corr{D}_sum']=np.log1p(np.nan_to_num(p1)+np.nan_to_num(p2))
    P=xyz(lon,lat)
    for name,dens,box in (('core',3000,None),('metro',3000,1.0e6),('bigmetro',3000,4.0e6)):
        c=pop.cells(dens, box)
        t=cKDTree(xyz(c[:,0],c[:,1])); dist,_=t.query(P)
        f[f'd_{name}']=np.log1p(dist)
    return f

def network(d, mainmask, ramps, pop):
    """motorway-network context (OSM: motorway/trunk carriageways + motorway_link), as km of road in boxes"""
    f=pd.DataFrame(index=d.index)
    M=d[mainmask & (d.access_control==1)]
    for name,L in (('fwy',M),('ramp',ramps)):
        grids=[]
        for g in pop.g:
            H,W=g['a'].shape; res=g['res']
            a=np.zeros((H,W))
            r=((g['lat1']-L.lat.values)/res).astype(int); c=((L.lon.values-g['lon0'])/res).astype(int)
            k=(r>=0)&(r<H)&(c>=0)&(c<W)
            np.add.at(a,(r[k],c[k]),L.sectionlength.values[k]*1.609)
            S=np.zeros((H+1,W+1)); S[1:,1:]=a.cumsum(0).cumsum(1)
            grids.append(dict(a=a,S=S,lon0=g['lon0'],lat1=g['lat1'],res=res))
        P=Pop.__new__(Pop); P.g=grids
        for r in ((1.5,5) if name=='ramp' else (3,15,50)):
            f[f'{name}_km{r}']=np.log1p(P.box(d.lon.values,d.lat.values,r))
    P=xyz(d.lon.values,d.lat.values)
    tM=cKDTree(xyz(M.lon.values,M.lat.values))
    rid=d.route_id.values; Mrid=M.route_id.values
    out=np.zeros(len(d))
    for s in range(0,len(d),200000):
        idx=tM.query_ball_point(P[s:s+200000], chord(2.0))
        out[s:s+200000]=[len(set(Mrid[i])-{rid[s+k]}) for k,i in enumerate(idx)]
    f['routes2']=out
    return f
