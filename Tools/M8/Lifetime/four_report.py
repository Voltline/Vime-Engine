"""Paired four-arm scoring. All inputs numeric. Unit of resampling is a whole phrase."""
from pathlib import Path
from statistics import mean, median
from collections import defaultdict
from random import Random
import sys
from math import ceil

root=Path(sys.argv[1])
def load(name):
    return [list(map(int,s.split())) for s in (root/name).read_text().splitlines()[1:]]
data=load("results.txt")
assert len(data)==2000
cases=[data[i:i+5] for i in range(0,len(data),5)]
for idx,g in enumerate(cases):
    assert all(len(r)==15 and r[0]==idx//5 and r[1]==idx%5 and r[4]==i and r[2]!=r[3] for i,r in enumerate(g))
    assert not g[0][8] and not g[4][8]
def hit(r,k=5): return int(0<r[5]<=k)
def rank(r): return r[5] or 999
def summary(gs):
    for i in range(5):
        b=[g[0] for g in gs]
        rows=[g[i] for g in gs]
        wins=sum(hit(r) and not hit(a) for a,r in zip(b,rows))
        losses=sum(hit(a) and not hit(r) for a,r in zip(b,rows))
        up=sum(rank(r)<rank(a) for a,r in zip(b,rows))
        down=sum(rank(r)>rank(a) for a,r in zip(b,rows))
        print(i,len(rows),*[sum(hit(r,k) for r in rows) for k in (1,3,5)],wins,losses,up,down,
              *[sum(r[k] for r in rows) for k in (6,7,8,9,10)])
print('arm n T1 T3 T5 wins5 losses5 earlier later leadChange listChange budget extra pending')
summary(cases)
clean=[g for g in cases if not any(r[10] for r in g)]
print('complete')
summary(clean)
for f in range(5):
    print('form',f)
    summary([g for g in cases if g[0][1]==f])
for p in range(3):
    print('profile',p)
    summary([g for g in cases if g[0][2]%3==p])

def ci(values):
    rng=Random(164)
    arr=sorted(sum(rng.choices(values,k=len(values)))/len(values) for _ in range(10000))
    return tuple(round(a,4) for a in (mean(values),arr[249],arr[9749]))
def paired(values):
    blocks=defaultdict(list)
    for g,v in zip(cases,values): blocks[g[0][0]].append(v)
    return ci([mean(b) for b in blocks.values()])
print('paired T5 percentage points, 95% phrase intervals')
for i,j in [(1,0),(2,0),(3,0),(2,1),(2,3)]:
    print(i,j,paired([100*(hit(g[i])-hit(g[j])) for g in cases]))
print('T5 discordances: item form off public own donor control')
for g in cases:
    if len(set(hit(r) for r in g))>1: print(*g[0][:2],*[r[5] for r in g])

# Freeze each menu pair. For every owner replace the sampled donor by each of
# the eleven equally long histories, excluding the owner. No extra independent trials.
def gate(g,u): return (g[1][14]>>u)&1
print('scheduled mismatches, target rank mismatches vs frozen')
for i in [2,3]:
    print(i,sum(g[i][8]!=gate(g,g[0][i]) for g in cases),
          sum(g[i][5]!=g[gate(g,g[0][i])][5] for g in cases))
def others(g):
    return sum(gate(g,u) for u in range(12) if u!=g[0][2])/11
def own(g): return gate(g,g[0][2])
def inc(g): return hit(g[1])-hit(g[0])
print('frozen policy: n budget net5 total5 listChanges')
for label,fn in [('own',own),('others',others)]:
    print(label,len(cases),round(sum(map(fn,cases)),3),round(sum(fn(g)*inc(g) for g in cases),3),
          round(sum(hit(g[0])+fn(g)*inc(g) for g in cases),3),round(sum(fn(g)*g[1][7] for g in cases),3))
print('own vs mean other pp',paired([100*(own(g)-others(g))*inc(g) for g in cases]))
# Negative control: randomly use the same number of expansions as the owner
# either across the whole eligible pool or separately inside each test form.
for stratify in [False,True]:
    buckets=defaultdict(list)
    for g in cases:
        if g[1][8]: buckets[g[0][1] if stratify else 0].append(g)
    rng=Random(203)
    samples=[]
    for _ in range(10000):
        samples.append(sum(sum(inc(g) for g in rng.sample(b,sum(map(own,b)))) for b in buckets.values()))
    samples.sort()
    print('equal budget',stratify,round(mean(samples),4),samples[249],samples[9749])

def q95(nums):return sorted(nums)[ceil(.95*len(nums))-1]
print('cost complete cases arm cpuMedian cpu95 firstMedian first95 observedMedian observed95 us')
for i in range(5):
    pairs=[]
    for k in [11,12,13]:
        vals=[g[i][k] for g in clean]
        pairs.extend([median(vals),q95(vals)])
    print(i,*pairs)
print('paired median CPU difference us')
for i,j in [(1,0),(2,1),(2,3),(4,0)]:
    print(i,j,median(g[i][11]-g[j][11] for g in clean))
cost=(root/'cost.txt').read_text().splitlines()
print(cost[0])
assert len(cost)==49
for mode in range(4):
    rows=[list(map(int,s.split()[1:])) for s in cost[1:] if int(s.split()[2])==mode]
    print('fixedPool',mode,'medianNs',median(r[2] for r in rows),'active/calls/check',*rows[0][3:])
# Integrate over all compatible user assignments rather than relying only on one draw.
# rates are the same fixed synthetic profiles as the session test, not fitted to hits.
rates=[[85,8,7],[15,70,15],[15,15,70]]
def exposure(g):
    f=g[0][1]
    counts=[rates[j%3][f] if f<3 else 1 for j in range(12)]
    return sum(c*gate(g,j) for j,c in enumerate(counts))/sum(counts)
def wrong(g):
    return (bin(g[1][14]).count("1")-exposure(g))/11
def prob(g,k):
    return hit(g[1],k)-hit(g[0],k)
print("integrated owner assignment: group policy budget diff5 net3 net5")
for f in [-1,0,1,2,3,4]:
    gs=[g for g in cases if f<0 or g[0][1]==f]
    for label,fn in [('own',exposure),('wrong',wrong)]:
        print(f,label,*[round(sum(fn(g)*fn2(g) for g in gs),3) for fn2 in
              [lambda g:1,lambda g:g[1][7],lambda g:prob(g,3),inc]])
print('integrated T5 pp own minus other',paired([100*(exposure(g)-wrong(g))*inc(g) for g in cases]))
print('integrated T5 pp own minus public',paired([100*(exposure(g)-g[1][8])*inc(g) for g in cases]))
print('T1 & T3 & T5 loss and moves: arm earlier1 later1 earlier3 later3 earlier5 later5 changedWithoutRank firstTimeout')
for i in range(5):
    print(i,*[sum(hit(g[i],k)-hit(g[0],k)==d for g in cases) for k in [1,3,5] for d in [1,-1]],
          sum(g[i][7] and g[i][5]==g[0][5] for g in cases),sum(g[i][10] for g in cases))
print("rank changes: id form owner donor rank0 rank1 rank2 rank3 rank4")
for g in cases:
    if len(set(r[5] for r in g))>1:print(*g[0][:4],*[r[5] for r in g])
# How much change is shared versus unique among live arms, conditional on the
# original first five changing (not a measure of within-composition flicker).
print("public-shared logic: arm sharedChanged publicOnly armOnly uniqueT5Win uniqueT5Loss")
for i in [2,3]:
    print(i,sum(g[i][7] and g[1][7] for g in cases),
          sum(g[1][7] and not g[i][7] for g in cases),
          sum(g[i][7] and not g[1][7] for g in cases),
          sum(hit(g[i]) and not hit(g[1]) for g in cases),
          sum(hit(g[1]) and not hit(g[i]) for g in cases))
print("arms and eligible mix: test n budget listChanges net5")
for forms in [{0,1,2},{3,4}]:
    gs=[g for g in cases if g[0][1] in forms]
    for i in [1,2,3]:
        print(i,len(gs),sum(g[i][8] for g in gs),sum(g[i][7] for g in gs),
              sum(hit(g[i])-hit(g[0]) for g in gs))
