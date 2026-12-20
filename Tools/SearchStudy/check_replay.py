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

def reference(name):
    return (Path(__file__).parent/'reference'/f'{name}.txt').read_text().splitlines()[1:]

for name in ['budget','prefix','batch']:
    tag,*nums = reference(name)[0].split()
    n,smaller,skipped,a,b,x,y,ta,tb,diff,result = map(int,nums)
    assert tag == name and n == 354 and 0 <= skipped <= smaller <= n
    assert a >= b and min(ta,tb,x,y)>0 and diff == 0
    if name == 'batch':
        assert smaller == skipped > 0 and result == 0 and x > y

support = reference('support')
assert [line.rsplit(' | ',1)[0] for line in support] == reference('joint')
for line in support:
    for triple in line.rsplit(' | ',1)[1].split():
        moved,gained,missed = map(int,triple.split(','))
        assert moved == gained + missed
for line in reference('segments')[1:]:
    inserted,gained,lost,full,prefix = map(int,line.split()[1:])
    assert inserted >= max(gained,prefix) and prefix >= lost and full == 0
for line in reference('userdb'):
    assert line.split()[4:6] == ['0.0','0.0']
print('Segment, corroboration, user dictionary and scoring checks passed.')
