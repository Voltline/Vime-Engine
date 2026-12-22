"""Compare targets only. Flags contain no candidate text."""
import math, sys
from pathlib import Path
rows={}
for line in Path(sys.argv[1]).read_text().splitlines():
    key,*data=line.split()
    assert len(data)==14 and key not in rows
    rows[key]=list(map(int,data))
for group in ['all','completed']+sorted({k.split('-')[0] for k in rows}):
    batch=[r for k,r in rows.items() if group=='all' or k.split('-')[0]==group or (group=='completed' and not any(r[j] for j in (2,6,10)))]
    if not batch: continue
    print(group,len(batch))
    for i,name in enumerate(('default','pool','tail')):
        j=4*i
        times=sorted(r[j+1] for r in batch)
        gains=sum(not 0<r[0]<=3 and 0<r[j]<=3 for r in batch)
        losses=sum(0<r[0]<=3 and not 0<r[j]<=3 for r in batch)
        print(name,'top1/3',sum(r[j]==1 for r in batch),sum(0<r[j]<=3 for r in batch),
          'gain/loss', gains,losses,'changed lead',sum(r[i+11] for r in batch) if i else 0,
          'pending',sum(r[j+2] for r in batch),'correction lost',sum(r[3] and not r[j+3] for r in batch),
          'p95 ms',round(times[math.ceil(len(times)*.95)-1]/1000,1))
