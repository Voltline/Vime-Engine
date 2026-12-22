"""Report paired changes; never treat repeated model scores as new targets."""
import random
import sys
from pathlib import Path
from statistics import median
from collections import defaultdict

root = Path(sys.argv[1])
def read(file):
    return [line.split() for line in (root / file).read_text().splitlines()]
events = read("events.txt")
def total(rows, col):
    return sum(int(r[col]) for r in rows)
def ratio(rows, a,b):
    return round(100*total(rows,a)/max(1,total(rows,b)),2)
def groups(tag,k=3):
    out=defaultdict(list)
    for row in events:
        if row[0]==tag:
            out[(row[1],int(row[k]))].append(row)
    return out
def med(rows,i):
    return median(int(r[i]) for r in rows)

assert len(events)==2334
print("cache: mode throughDay hits eligible hit% hot% entries trial lost")
for k,g in groups("capacity").items():
    assert len(g)==5
    print(*k,total(g,4),total(g,5),ratio(g,4,5),ratio(g,6,7),med(g,8),med(g,9),total(g,10))
print("spell: profile day Aon Mon Atrigger% Mtrigger% medianBytes")
for k,g in groups("spell").items():
    assert len(g)==36
    if k[0]=="2" or k[1] in (1,30,90,180,365):
        print(*k,total(g,6),total(g,7),ratio(g,9,8),ratio(g,11,10),med(g,12))
print("correct: size phase literalUp wrongDown literal correction literal% correction% armed")
for size in [2,8,24]:
    for phase in [0,1]:
        rows=[r for r in events if r[0]=="correct" and int(r[1])==size and int(int(r[3])>180)==phase]
        print(size,phase,*(total(rows,i) for i in range(4,8)),ratio(rows,4,6),ratio(rows,5,7),total(rows,8))
drift=read("drift.txt")
assert len(drift)==2954
print("days old new W L clearLoss0 clearLoss1 pp CI95 positiveSeeds positiveItems negativeItems")
for d in (0,1,3,7,14,30):
    rows=[r for r in drift if r[0]=="drift" and int(r[1])==d]
    items=[r for r in drift if r[0]=="item" and int(r[1])==d]
    assert len(rows)==12 and len(items)==480
    old,w,l,a,b=[total(rows,i) for i in range(3,8)]
    delta=[sum(int(r[4]) for r in items if int(r[3])==i) for i in range(40)]
    assert sum(delta)==w-l
    rng=random.Random(770)
    sims=sorted(sum(rng.choices(delta,k=40))/144 for _ in range(10000))
    print(d,old,old+w-l,w,l,a,b,round((w-l)/144,3),round(sims[249],3),round(sims[9749],3),
          sum(int(r[4])>int(r[5]) for r in rows),sum(n>0 for n in delta),sum(n<0 for n in delta))
if '--partial' in sys.argv: sys.exit()
resources=sum([read(f"pooled{i}.txt") for i in range(3)],[])
assert len(resources)==144
print("mask day file form main trial q50us q99us update50us update99us flushMs reopenMs maxRSSMiB")
for m in range(8):
    for day in (1,7,30,90,180,365):
        g=[r for r in resources if int(r[1])==m and int(r[2])==day]
        assert len(g)==3
        print(m,day,*[round(med(g,i)/scale,3) for i,scale in zip(range(3,14),[1]*4+[1000]*4+[1e6]*2+[1048576])])
rows=read("matrix.txt")[1:]
assert len(rows)==1800 and all(len(r)==11 and all(x.isdigit() for x in r) for r in rows)
print("mask n T1 T3 T5 diff1 diff5 expand supplement defer cache timeout W1 L1 W5 L5")
base=rows[::9]
def hit(r,k): return 0<int(r[3])<=k
for m in range(9):
    g=rows[m::9]
    assert all(int(r[2])==m and r[:2]==b[:2] for r,b in zip(g,base))
    print(m,len(g),*[sum(hit(r,k) for r in g) for k in (1,3,5)],*[total(g,i) for i in range(4,11)],
          *[sum((hit(r,k)-hit(b,k))==s for r,b in zip(g,base)) for k in (1,5) for s in (1,-1)])
print("form mask T1 T5 budget extra defer hit")
for f in range(5):
    for m in (0,1,2,7,8):
        g=[r for r in rows[m::9] if int(r[1])==f]
        print(f,m,sum(hit(r,1) for r in g),sum(hit(r,5) for r in g),*[total(g,i) for i in range(6,10)])
print("paced mask day peakMiB")
for mask in (0,1,2,7):
    g=read(f"paced{mask}.txt")
    assert len(g)==6
    for r in g: print(mask,r[2],round(int(r[13])/1048576,3))
edges=read('edges2.txt')
assert len([r for r in edges if r[0]=='pressure'])==8
for r in edges:
    if r[0]=='pressure':
        assert r[4]==r[5] and r[6]==r[7] and r[8]==r[9]
print("max consecutive differences after an erroneous event", max(int(r[3]) for r in edges if r[0]=='unstable'))
