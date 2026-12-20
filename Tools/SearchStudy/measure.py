"""Paired Release runs with synthetic databases and fresh user directories."""
import statistics
import subprocess
import sys
import tempfile
from pathlib import Path
from cases import cases, holdout, phrases

bundle = Path(sys.argv[1])
bins = [Path(b) for b in sys.argv[2:] if b != '--db-only']
scratch = tempfile.TemporaryDirectory(prefix="vime-synthetic-")
work = Path(scratch.name)
def sample(binary,rows,db):
    folder = work/str(len(list(work.iterdir())))
    if db:
        folder.with_suffix('.tsv').write_text(''.join(f'{w}\t{k}\t{v}\n' for w,k,v in db))
    subprocess.run([binary,bundle,folder,'seed',str(len(db))],check=True)
    lines = ''.join(f'vime_{"t9" if tag=="nine" else "pinyin"} {key} {goal} {left}\n'
                    for tag,key,goal,left in rows)
    raw=subprocess.check_output([binary,bundle,folder,'base',str(len(db))],input=lines,text=True)
    *data,rss=raw.splitlines()
    assert len(rows)==len(data)
    pools=[]
    times=[]
    for row in data:
        meta,*pool=row.split('\t')
        pools.append(pool)
        times.append(float(meta.split()[-1]))
    return pools,[float(data[0].split()[3]),int(rss)/1048576,statistics.median(times),
                  sorted(times)[int(.95*len(times))],sum(times)/1000]

print('set N db binary head_changes pool_changes first_ms peak_MiB p50_us p95_us total_ms')
def measure(tag,rows,db=()):
    samples={b:[] for b in bins}
    base=None
    for order in [bins,bins[::-1],bins[::-1],bins]:
        for b in order:
            pools,times=sample(b,rows,db)
            if base is None:
                base=pools
            changes=[sum(a[:1]!=c[:1] for a,c in zip(base,pools)),sum(a!=c for a,c in zip(base,pools))]
            assert b!=bins[0] or changes==[0,0]
            samples[b].append(changes+times)
    for b,rows0 in samples.items():
        print(tag,len(rows),len(db),b.name,*[round(statistics.median(v),2) for v in zip(*rows0)],flush=True)

rows=list(cases())+list(holdout())
if "--db-only" not in sys.argv:
    for name,tag in [('pinyin','long'),('nine','nine')]:
        inputs=[r for r in rows if r[0]==tag]
        measure(name,[(kind,key[:i],goal,left) for kind,key,goal,left in inputs for i in range(1,len(key)+1)])
    measure('menu',rows)
if len(bins)==2:
    for n in (500,10000,30000):
        for hot in (False,True):
            db=phrases(n,hot)
            learned=[('exact',k.replace(' ',''),w,'我') for w,k,_ in db[:32]]
            measure('hot' if hot else 'spread',learned+[(t,k+'le',w+'了',l) for t,k,w,l in learned]+
                    [r for r in rows if r[0]=='full'],db)
