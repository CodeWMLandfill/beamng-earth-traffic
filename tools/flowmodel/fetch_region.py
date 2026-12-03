import sys, json, glob, time
sys.path.insert(0,__import__('os').path.join(__import__('os').path.dirname(__import__('os').path.abspath(__file__)),'..'))
from usdata import flowmodel
name=sys.argv[1]; lon0,lat0,lon1,lat1=map(float,sys.argv[2].split(','))
t=time.time()
m=4.0
bb=(round(lon0-m/0.55,2),round(lat0-m,2),round(lon1+m/0.55,2),round(lat1+m,2))
g=flowmodel.fetch_population(bb,'cache'); print(name,'pop',g.a.shape,g.a.sum(),time.time()-t,flush=True)
pb=(round(lon0-0.5,2),round(lat0-0.4,2),round(lon1+0.5,2),round(lat1+0.4,2))
p=flowmodel.fetch_places(pb,'cache'); print(name,'places',p.a.sum(),time.time()-t,flush=True)
json.dump(dict(pop=bb,places=pb),open(f'cache/{name}_bb.json','w'))
