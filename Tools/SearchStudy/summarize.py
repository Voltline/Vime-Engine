import sys
from collections import defaultdict
rows=defaultdict(list)
for line in sys.stdin:
    tag,*fields=line.split()
    rows[tag].append([] if fields==['skip'] else list(map(int,fields)))
if 'Pool' in sys.argv:
    print('group N skip changed pool8 extra8 top1 extra1 top5 extra5 loss1 loss5 moved fixed5 fixedLoss5')
else:
    print('group N skip literal pool8 best8 editAll edit24 lead correct gated gatedCorrect lost gatedLost show rivalShow')
for tag,data in rows.items():
    print(tag,len(data),data.count([]),*map(sum,zip(*filter(bool,data))))
