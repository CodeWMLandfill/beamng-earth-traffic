import json, sys, urllib.parse, urllib.request, os, time, concurrent.futures as cf
API='https://data.transportation.gov/resource/42um-tgh5.json'
SEL='stateid,county_id,f_system,facility_type,access_control,through_lanes,dir_through_lanes,speed_limit,urban_id,aadt,aadt_single_unit,aadt_combination,k_factor,dir_factor,route_signing,route_number,route_id,nhs,sectionlength,begin_point,end_point,year_record,line'
def get(url):
    for i in range(6):
        try:
            with urllib.request.urlopen(url, timeout=600) as r: return json.load(r)
        except Exception as e:
            print('retry',url[:80],e,file=sys.stderr); time.sleep(10*(i+1))
    raise RuntimeError(url)
def state(s):
    out=f'hpms/{s}.jsonl'
    if os.path.exists(out): return s,'cached'
    rows=[];off=0;P=50000
    while True:
        q=urllib.parse.urlencode({'$select':SEL,'$where':f'stateid={s} and f_system in(1,2,3)','$limit':P,'$offset':off,'$order':':id'})
        d=get(API+'?'+q); 
        for r in d:
            ln=r.pop('line',None)
            if ln:
                c=ln['coordinates']
                if ln['type']=='MultiLineString': c=[p for l in c for p in l]
                r['a']=c[0]; r['b']=c[-1]; r['m']=c[len(c)//2]
            rows.append(r)
        if len(d)<P: break
        off+=P
    with open(out+'.tmp','w') as f:
        for r in rows: f.write(json.dumps(r)+'\n')
    os.rename(out+'.tmp',out); return s,len(rows)
S=[1,2,4,5,6,8,9,10,11,12,13,15,16,17,18,19,20,21,22,23,24,25,26,27,28,29,30,31,32,33,34,35,36,37,38,39,40,41,42,44,45,46,47,48,49,50,51,53,54,55,56]
with cf.ThreadPoolExecutor(4) as ex:
    for r in ex.map(state,S): print(r,flush=True)
