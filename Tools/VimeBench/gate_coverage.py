"""Audit the V7 condition on a second set of keys. Never writes any text or predictions."""
import gzip
import json
import sys
from collections import Counter, defaultdict
from pathlib import Path

from analyze import save


def eligible(keys):
    return (2 <= len(keys) <= 4 and keys not in ('zh','ch','sh')
            and all(c in 'bpmfdtnlgkhjqxrzcsyw' for c in keys))


def audit(src):
    groups = defaultdict(Counter)
    with gzip.open(src/'raw.ndjson.gz','rt') as data:
        for line in data:
            row = json.loads(line)
            if row['split'] != 'test':
                continue
            group = groups[row['spelling']]
            group['cases'] += 1
            keys = row['keys']
            # The layout itself is known. No spelling label is used within QWERTY.
            states = [row['spelling'] != 'ninekey' and eligible(keys[:i]) for i in range(1,len(keys)+1)]
            group['keys'] += len(states)
            group['active'] += sum(states)
            group['any'] += any(states)
            group['last'] += states[-1]
    return [dict(layout=k,**v) for k,v in sorted(groups.items())]


if __name__ == '__main__':
    save(Path(sys.argv[2]), audit(Path(sys.argv[1])))
