from pathlib import Path
import random
rng = random.Random(802)
for i,line in enumerate(Path(__file__).with_name('holdout.tsv').read_text().splitlines()):
    target,*units=line.split()
    assert len(target)==len(units)
    keep=set(rng.sample(range(len(units)),1+i%3))
    mixed=''.join(s if j in keep else s[0] for j,s in enumerate(units))
    print(f'mixed-{i}',mixed,target)
    full=''.join(units)
    if i%4==0:print(f'full-{i}',full,target)
    if i%4==1:print(f'short-{i}',''.join(s[0] for s in units),target)
    if i%4==2:
        pos=len(full)//2
        print(f'edit-{i}',full[:pos]+full[pos+1:],target)
