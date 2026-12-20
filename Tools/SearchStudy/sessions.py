"""Compare two matched, synthetic session traces without exposing candidates."""
from collections import defaultdict
from pathlib import Path
import sys

def read(path):
    rows = []
    for line in Path(path).read_text().splitlines():
        kind, *flags = line.split()
        values = list(map(int, flags))
        assert len(values) == 9 and values[7] == 1, 'Input did not settle'
        rows.append((kind, values))
    return rows

before, after = map(read, sys.argv[1:])
assert len(before) == len(after) > 0
groups = defaultdict(list)
for (name, old), (other, new) in zip(before, after):
    assert name == other
    for key in ('all', name):
        groups[key].append((old, new))
        if not old[6] and not new[6]:
            groups[key+'-settled'].append((old, new))

print('group N | before and after (initial1 final1 final5 typoLead lostInitial generated pending rawOK changes) | win1 loss1 win5 loss5')
for name, pairs in groups.items():
    totals = [list(map(sum,zip(*side))) for side in zip(*pairs)]
    delta = [sum(a[j]==x and b[j]!=x for a,b in pairs) for j in (1,2) for x in (0,1)]
    print(name,len(pairs),'|',*(','.join(map(str,t)) for t in totals),'|',*delta)
