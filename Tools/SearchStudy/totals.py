from collections import defaultdict
import sys

mode = sys.argv[1]
step=6
if mode == 'duplicate':
    print('group N skip unreachable before1 exactAbbr ambiguousLead | default protect exceptEdit exceptReading strongReading (moves correct wrongLead lost1)')
    prefix,columns,step = 3,23,4
elif mode == 'reserve':
    print('group N skip unreachable base5 missing inGen protected | always partial twoPartial twoPartialMixed (added hit5 loss5 saved5)')
    prefix,columns,step = 4,20,4
elif mode == 'trust':
    print('group N skip unreachable before1 exactAbbr ambiguousLead | default fullMargin shortOnly protect (moves correct wrongLead lost1)')
    prefix,columns,step = 3,19,4
elif mode == 'secondary':
    print('group N skip unreachable base5 missing inGen protected | combined task lm close (added hit5 loss5 saved5)')
    prefix,columns,step = 4,20,4
elif mode == 'generation':
    print('group N skip unreachable before1 before5 found unseen protected empty noLead | default ordinary4 extra4 (top1 top5 moved lost1 movedVsDefault lost5VsDefault)')
    prefix, columns = 7,25
elif mode == 'correction':
    print('group N skip unreachable before1 options over24 | all first24 rank24 edit24 (found shown leads top1 lost1 wrongLead)')
    prefix, columns = 3,27
else:
    raise ValueError(mode)
groups=defaultdict(list)
for line in sys.stdin:
    tag,*fields=line.split()
    groups[tag].append(fields)
    groups['all'].append(fields)
for tag, data in groups.items():
    valid=[list(map(int,row)) for row in data if row not in (['skip'],['unreachable'])]
    assert all(len(row)==columns for row in valid)
    totals=list(map(sum,zip(*valid))) if valid else [0]*columns
    print(tag,len(data),data.count(['skip']),data.count(['unreachable']),*totals[:prefix], '|',
          *[','.join(map(str,totals[i:i+step])) for i in range(prefix,columns,step)])
