from run import run, original, augment
from cases import holdout
original = original + list(holdout())
base = run(original,'base')[1]
extra = run(original,'force')[1]
augment(base,extra)
for row,a,b in zip(original,base,extra):
    def words(pool):
        return list(dict.fromkeys(x[2:] for x in pool if x[0]!='P'))[:8]
    print(row[0],row[2],row[3],*words(a),'|',*words(b))
