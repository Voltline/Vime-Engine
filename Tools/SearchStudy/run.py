"""python3 run.py BUILD_DIR RimeData.bundle. No user-directory argument."""
import hashlib
import statistics
import subprocess
import sys
import tempfile
from pathlib import Path
from cases import cases, phrases, associations

out, bundle = map(Path,sys.argv[1:])
work = Path(tempfile.mkdtemp(dir=out))
original = list(cases())
prior = ''.join('prior '+line+' 1.0\n' for line in associations.splitlines())
def run(data, policy, db=()):
    path = work/str(len(list(work.iterdir())))
    if db:
        path.with_suffix('.tsv').write_text(''.join(f'{w}\t{k}\t{v}\n' for w,k,v in db))
    lines = prior+''.join(f'vime_{"t9" if tag=="nine" else "pinyin"} {key} {goal} {left}\n'
                          for tag,key,goal,left in data)
    binary = 'vanilla' if policy=='vanilla' else 'probe'
    subprocess.run([out/binary,bundle,path,'seed',str(len(db))],check=True)
    p = subprocess.run([out/binary,bundle,path,policy,str(len(db))],input=lines,
                       capture_output=True,text=True,check=True)
    *rows, rss = p.stdout.splitlines()
    assert len(rows)==len(data)
    metrics, pools = [],[]
    for row in rows:
        head,*pool = row.split('\t')
        metrics.append(list(map(float,head.split())))
        pools.append(pool)
    assert all(m[2]<=m[1]<=m[0] for m in metrics)
    return metrics,pools,int(rss)/1048576

def hit(row, pool, k=60):
    return any(x[0]!='P' and x[2:]==row[2] for x in pool[:k])
def median(xs):
    return round(statistics.median(xs),2)
def p95(xs):
    return round(sorted(xs)[(95*len(xs)-1)//100],2)

def augment(base,pools):
    for a,b in zip(base,pools):
        seen={x[2:] for x in a if x[0]!='P'}
        extra=[x for x in b if x[0]=='S' and x[2:] not in seen][:8]
        b[:]=(a[:5]+extra+a[5:])[:60]

if __name__ == "__main__":
    for file in ['vime_pinyin.table.bin','vime_pinyin.schema.yaml','vime_t9.schema.yaml','vime_t9.prism.bin','vime_pinyin.prism.bin']:
        print(file,hashlib.sha256((bundle/file).read_bytes()).hexdigest())
    _,base,_ = run(original,'vanilla')
    print('input/pool',len(base),hashlib.sha256(repr((original,base)).encode()).hexdigest())
    print('policy group N poet reachable returned top1 top5 pool changed win loss distinct-full p50 p95')
    for mode in ['base','wide','late','early','diverse','beam64','force']:
        m,pools,_ = run(original,mode)
        if mode=='base':
            assert pools==base==run(original,mode)[1]
        if mode=='diverse':
            # Reserve a slot for each unseen first character before repeating it.
            for pool in pools:
                seen=set()
                unique,rest=[],[]
                for x in pool:
                    (unique if x[0]!='P' and x[2:3] not in seen else rest).append(x)
                    seen.add(x[2:3])
                if pool and pool[0][0]!='P':
                    pool[:]=unique+rest
        if mode=='force':
            # Preserve the first five and take up to eight supplementary sentences.
            augment(base,pools)
        for tag in dict.fromkeys(x[0] for x in original):
            idx=[i for i,x in enumerate(original) if x[0]==tag]
            times=[m[i][-1] for i in idx]
            print(mode,tag,len(idx),*[int(sum(m[i][j] for i in idx)) for j in range(3)],
                  *[sum(hit(original[i],pools[i],k) for i in idx) for k in [1,5,60]],
                  sum(pools[i][:1]!=base[i][:1] for i in idx),
                  *[sum(hit(original[i],a[i],5) and not hit(original[i],b[i],5) for i in idx)
                    for a,b in [(pools,base),(base,pools)]],
                  sum(len({x[2:] for x in pools[i] if x[0]!='P'}) for i in idx),median(times),p95(times))
    print('db hot N mode start_ms rss_MiB p50_us p95_us exact suffix ordinary5')
    for hot in (False,True):
        for n in (0,500,2000,10000):
            db=phrases(n,hot)
            sample=phrases(32,hot)
            rows=[('exact',k.replace(' ',''),w,'我') for w,k,_ in sample]
            rows += [('suffix',key+'le',w+'了',l) for _,key,w,l in rows[:]]
            rows += [r for r in original if r[0]=='full']
            stats={p:[] for p in ['base','depth']}
            for order in [list(stats),list(reversed(stats)),list(stats)]:
                for policy in order:
                    m,pools,rss=run(rows,policy,db)
                    times=[x[-1] for x in m]
                    stats[policy].append([m[0][3],rss,median(times),p95(times),
                        *[sum(hit(r,p,5) for r,p in zip(rows,pools) if r[0]==tag)
                          for tag in ['exact','suffix','full']]])
            for policy,vals in stats.items():
                print('db',int(hot),n,policy,*map(median,zip(*vals)),flush=True)
