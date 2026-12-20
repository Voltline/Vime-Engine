import collections
import sys

groups = collections.defaultdict(list)
for line in sys.stdin:
    name, *values = line.split()
    values = list(map(int,values))
    assert len(values)==42
    groups[name].append(values)
    groups['check' if name.startswith('test') else 'study'].append(values)
print('group N pool eligible reorder scored raw top1 top5 try extra new2 full slots | cap4 cap8 swap1 pin1 swap2 pin2 (top1 top5 moved lost1 lost5)')
for name,rows in groups.items():
    counts = list(map(sum,zip(*rows)))
    print(name,len(rows),*counts[:12],'|', *[','.join(map(str,counts[i:i+5])) for i in range(12,42,5)])
