"""Report only the rows on which sentence correction would lead on its own."""
import sys
from collections import defaultdict

groups = defaultdict(list)
for line in sys.stdin:
    tag,*data = line.split()
    for key in ['all',tag]:
        groups[key].append(data)
assert len(groups['all']) == 748
width = max(map(len,groups['all']))
assert width in (12,21)
print('group N noLead unreachable | generated kept currentCorrect correctionCorrect | margin1.5 margin4 (moved correct wrongMove lost)' + (' | rank1 rank3 rank8 (moved gained missed)' if width == 21 else ''))
for tag,rows in groups.items():
    valid = [list(map(int,row)) for row in rows if row not in (['noLead'],['unreachable'])]
    assert all(len(row)==width for row in valid)
    totals = list(map(sum,zip(*valid))) if valid else [0]*width
    print(tag,len(rows),rows.count(['noLead']),rows.count(['unreachable']),'|',*totals[:4],'|',
          *[','.join(map(str,totals[i:i+4])) for i in (4,8)],
          *(['|']+[','.join(map(str,totals[i:i+3])) for i in (12,15,18)] if width == 21 else []))
