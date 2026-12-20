"""Cross-check aggregate reports. No candidate text or database needed."""
from pathlib import Path

def read(name, count, width):
    rows = {}
    for line in (Path(__file__).parent/'reference'/f'{name}.txt').read_text().splitlines()[1:]:
        left, right = line.split('|')
        tag, *values = left.split()
        assert tag not in rows
        row = list(map(int,values))
        for group in right.split():
            metrics = list(map(int,group.split(',')))
            assert len(metrics)==width
            row.extend(metrics)
        rows[tag] = row
    classes = [row for tag,row in rows.items() if tag not in ('all','study','check')]
    total = list(map(sum,zip(*classes)))
    assert total[0]==count
    if 'all' in rows:
        assert total==rows['all']
    else:
        assert total==[a+b for a,b in zip(rows['study'],rows['check'])]
    return rows

admission=read('admission',320,5)
for row in admission.values():
    assert row[1]>=row[2]>=row[4]
    assert row[13+3*5+2]==0 and row[13+5*5+2]==0
read('generation',360,6)
read('competition',360,6)
read('trust',520,4)
read('edits',216,4)
for name,count in [('duplicate',376),('blind',218),('probe',154),('verified',748),('pauses',160)]:
    for row in read(name,count,4).values():
        for start in range(6,len(row),4):
            moves,correct,wrong,lost=row[start:start+4]
            assert row[3]+moves-wrong-lost==correct
for name,count in [('reserve',616),('secondary',520)]:
    for row in read(name,count,4).values():
        assert row[0]==sum(row[1:5])
        for start in range(7,len(row),4):
            inserted,hits,lost,gained=row[start:start+4]
            assert row[3]+gained-lost==hits and inserted>=lost+gained
individual=[read(name,count,4)['all'] for name,count in [('duplicate',376),('blind',218),('probe',154)]]
assert list(map(sum,zip(*individual)))==read('verified',748,4)['all']
pauses=read('pauses',160,4)
assert pauses['pause0']==pauses['pause4'] and pauses['pause1']==pauses['pause3']
print('Paired checks passed for all twelve reports.')
