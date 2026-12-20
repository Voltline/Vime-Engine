"""Aggregate only counts from replay.sh, never candidate strings."""
import sys

mode = sys.argv[1]
data = [line.split() for line in sys.stdin]
if mode == 'segments':
    assert len(data) == 616
    rows = [list(map(int,row[1:])) for row in data if row[1] not in ('skip','unreachable')]
    assert all(len(row) == 22 for row in rows)
    total = list(map(sum, zip(*rows)))
    print('eligible full5 partial2',len(rows),*total[:2])
    print('policy inserted gained lostPartial2 lostFull displacedPrefix')
    for i, policy in enumerate(['base','single','changed','both']):
        print(policy,*total[2+i*5:7+i*5])
else:
    assert mode in ('prefix','budget','batch') and len(data) == 360
    rows = [list(map(int,row[1:])) for row in data if row[1] != 'skip']
    assert all(len(row) == 8 for row in rows)
    changed = [r for r in rows if r[0] > r[1]]
    print('mode N smaller skipped optionsA optionsB tokensA tokensB usA usB changedDecision changedResult')
    print(mode,len(rows),len(changed),sum(r[1]==0 for r in changed),*map(sum,zip(*rows)))
