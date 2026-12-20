"""Paired process means, resampling complete process pairs, not individual keys."""
import sys, random, math
from collections import defaultdict
from statistics import mean, median
from pathlib import Path

root = Path(sys.argv[1])
done = [line.split() for line in (root/'progress').read_text().splitlines()]
assert len(set(map(tuple,done))) == len(done)
metrics = defaultdict(list)
counts = defaultdict(lambda: [0]*15)
def quant(xs,q):
    return sorted(xs)[math.ceil(q*len(xs))-1]

def read(mode,i,variant):
    stem = root/f'{mode}-{i}-{variant}'
    lines = [line.split() for line in stem.with_suffix('.log').read_text().splitlines()]
    stderr = stem.with_suffix('.err').read_text().splitlines()
    rss, = [int(s.split()[0])/1048576 for s in stderr if 'maximum resident' in s]
    result = {'RSS':rss}
    if mode == 'menus':
        for group in ('empty','positive','mixed'):
            v = [float(row[1]) for row in lines if row[0]==group]
            assert len(v)==3
            result[group]=median(v)
        return result,[row for row in lines if row[0] in ('menus','digest')]
    if mode == 'micro':
        for group in ('pinyin','nine','continuations','rank','personal'):
            v = [float(row[1]) for row in lines if row[0]==group]
            assert len(v)==4
            result[group]=median(v)
        return result,lines[-1]
    assert all(len(row)==14 for row in lines)
    for name,rows in [('all',lines)]+[(name,[r for r in lines if name in r[1:4]]) for name in ('full','nine','delete','type')]:
        if not rows: continue
        times = [float(r[5]) for r in rows]
        result[name+'-mean']=mean(times)
        result[name+'-p95']=quant(times,.95)
        if name=='all':
            result['p50']=median(times)
            result['p99']=quant(times,.99)
            result['sync']=mean(float(r[4]) for r in rows)
            result['over16']=sum(x>16.667 for x in times)
    return result,lines

for mode,i in done:
    a,x=read(mode,i,'base')
    b,y=read(mode,i,'change')
    for k in a:
        metrics[mode,k].append((a[k],b[k]))
        if mode in ('micro','on'):
            metrics[mode+('-initial' if int(i)<16 else '-confirm'),k].append((a[k],b[k]))
    if mode=='menus':
        assert x==y and len(x)==4
        continue
    if mode=='micro':
        assert x==y and x[0]=='digest'
        continue
    assert len(x)==len(y)
    for r,s in zip(x,y):
        assert r[:4]==s[:4] and r[8]==s[8]
        c=counts[mode]
        c[0]+=1
        c[1]+=r[6]!=s[6]
        c[2]+=r[7]!=s[7]
        if r[8]=='1':
            c[3]+=1
            c[4]+=r[6]!=s[6]
            for j,row in enumerate([r,s]):
                for k,v in enumerate([row[9]=='1',0<int(row[9])<=5,int(row[10]),int(row[11]),int(row[13])]):
                    c[5+2*k+j]+=v
print('mode keys top5_diff menu_diff finals final5_diff top1_AB top5_AB changes_AB pending_AB correction_AB')
for m,c in sorted(counts.items()):print(m,*c)
print('mode metric pairs base change reduction_pct low95 high95 faster_pairs median_paired_pct')
rng=random.Random(20261220)
for (m,k),pairs in sorted(metrics.items()):
    n=len(pairs)
    a,b=map(mean,zip(*pairs))
    def improvement(batch):
        x,y=map(sum,zip(*batch))
        return 100*(1-y/x) if x else float('nan')
    bounds = [float('nan')]*2
    if n>=8 and min(x for x,y in pairs)>0:
        boot=sorted(improvement(rng.choices(pairs,k=n)) for _ in range(10000))
        bounds=[boot[249],boot[9749]]
    print(m,k,n,round(a,6),round(b,6),*[round(x,2) for x in (improvement(pairs),*bounds)],sum(x>y for x,y in pairs),round(median([100*(1-y/x) for x,y in pairs if x] or [float("nan")]),2))
