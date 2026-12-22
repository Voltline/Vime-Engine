"""Exploratory same-target replication; each word has one vote across all runs."""
import random
import sys
from pathlib import Path
from analyze import load, last, interval, save
from statistics import median
from checks import count


def main(out):
    n = count('cases.txt')
    records = []
    rng = random.Random(904)
    samples = [rng.choices(range(n),k=n) for _ in range(5000)]
    for top in (1,5):
        diffs = [0.0]*n
        for rep in range(4):
            a,b = (load(out/'initials'/f'{v}-{rep}.jsonl',v,n,('initials',)) for v in ('V1','V3'))
            def hit(r):
                return int(0 in last(r)[:top])
            delta = {k:hit(b[k])-hit(a[k]) for k in a}
            for k in a:
                diffs[k[0]] += delta[k]/8
            def ms(rows):
                return median(r['keys'][-1][0]['ms'] for r in rows.values() if r['keys'][-1])
            records.append(dict(base_median_ms=ms(a),wide_median_ms=ms(b),top=top,rep=rep,base=sum(map(hit,a.values())),wide=sum(map(hit,b.values())),
                                gain=sum(d>0 for d in delta.values()),loss=sum(d<0 for d in delta.values()),
                                empty=sum(not last(r) for r in (*a.values(),*b.values()))))
        print('Top',top,'paired effect (pp) and 95% CI:',*[round(100*x,3) for x in interval(diffs,samples)])
    (out/'analysis').mkdir(exist_ok=True)
    save(out/'analysis/initials.csv',records)


if __name__=='__main__':
    main(Path(sys.argv[1]))
