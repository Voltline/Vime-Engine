"""Post-hoc paired audit of M9 external wide scores. Outputs counts only."""
import csv
import gzip
import json
import math
import sys
from collections import defaultdict


def hit(wide, width, penalty, k):
    scores = wide['lm'][:width]
    order = sorted(range(len(scores)), key=lambda i: penalty * i - scores[i])
    return wide['target'] in order[:k]


def main(path):
    groups = defaultdict(list)
    ids = set()
    clusters = defaultdict(set)
    with gzip.open(path, 'rt', encoding='utf8') as stream:
        for line in stream:
            row = json.loads(line)
            if row['id'] in ids:
                raise ValueError('duplicate input')
            ids.add(row['id'])
            clusters[row['split']].add(row['cluster'])
            last = row['perkey'][-1]
            if row['unit'] == 'word' and row['split'] == 'test' and 'wide' in last:
                wide = last['wide']
                if not all(map(math.isfinite, wide['lm'])):
                    raise ValueError('invalid scores')
                groups[row['spelling']].append(wide)
    if clusters['dev'] & clusters['test'] or len(ids) != 7200:
        raise ValueError('unexpected evaluation split')
    out = csv.writer(sys.stdout, lineterminator='\n')
    out.writerow('layout,n,top,width_a,cost_a,width_b,cost_b,hits_a,hits_b,gains,losses'.split(','))
    for layout, group in sorted(groups.items()):
        for k in (1, 5):
            for a, b in [((8, 1), (16, 1)), ((8, 1), (8, .5)),
                         ((8, .5), (16, .5)), ((8, 0), (16, 0))]:
                left = [hit(w, *a, k) for w in group]
                right = [hit(w, *b, k) for w in group]
                wins = sum(y and not x for x, y in zip(left, right))
                losses = sum(x and not y for x, y in zip(left, right))
                out.writerow([layout, len(group), k, *a, *b, sum(left), sum(right), wins, losses])


if __name__ == '__main__':
    main(sys.argv[1])
