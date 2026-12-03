import json, urllib.parse, urllib.request, time, sys, os, concurrent.futures as cf
API='https://data.transportation.gov/resource/kv7k-jsg5.json'
def q(sel,where,group):
    url=API+'?'+urllib.parse.urlencode({'$select':sel,'$where':where,'$group':group,'$limit':50000})
    for i in range(6):
        try:
            with urllib.request.urlopen(url,timeout=600) as r: return json.load(r)
        except Exception as e:
            print('retry',e,file=sys.stderr,flush=True); time.sleep(15*(i+1))
    return None
st=json.load(open('tmas_stations.json'))
todo=sorted({(r['state_cd'],r['station_id']) for r in st if r.get('fsystem_cd') in ('1','2','3')})
print(len(todo),flush=True)
def one(k):
    s,sid=k; out=f'tmas/{s}_{sid}.json'
    if os.path.exists(out): return
    w=f"state_cd='{s}' AND station_id='{sid}'"
    h=q('direction,fsystem_cd,rural_urban,month,day_of_week,hours,sum(veh_count) as v',w,'direction,fsystem_cd,rural_urban,month,day_of_week,hours')
    d=q('direction,month,day_of_week,count(distinct day) as nd',w,'direction,month,day_of_week')
    if h is None or d is None: return
    json.dump([h,d],open(out,'w'))
n=0
with cf.ThreadPoolExecutor(4) as ex:
    for _ in ex.map(one,todo):
        n+=1
        if n%200==0: print(n,flush=True)
