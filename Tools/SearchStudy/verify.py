"""Validate an aggregate run from the study fixtures, never individual suggestions."""
import sys
from pathlib import Path

lines = Path(sys.argv[1]).read_text().splitlines()
assert 'input/pool 248 8cba3dec99aadfca46402dcfd2cc26ccca1f69b1342d34e00bbea46cf7e4fccb' in lines
records = {tuple(x[:2]):list(map(int,x[2:13])) for x in (s.split() for s in lines)
           if x[0] in {'base','wide','late','early','diverse','beam64','force'}}
assert len(records)==56
assert records['force','mixed'][1] > records['base','mixed'][1]
assert records['wide','nine'][2] > records['base','nine'][2]
assert records['beam64','short'][3] > records['base','short'][3]
assert records['early','mixed'][7] and records['late','mixed'][7]
db = {tuple(x[1:4]):x[-3:] for x in (s.split() for s in lines) if x[0]=='db' and x[1]!='hot'}
assert len(db)==16
for shape in ['0','1']:
    plain = db[shape,'10000','base']
    shallow = db[shape,'10000','depth']
    assert plain[:2]==['32','32'] and shallow[0]=='32' and int(shallow[1])<32
print('Reference fingerprint, search variants and synthetic learning controls passed.')
