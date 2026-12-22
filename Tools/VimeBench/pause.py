"""Recheck M9.4 against recorded cold generation calls. No input text is exported."""
from collections import Counter, defaultdict
import gzip
import json
from pathlib import Path
import random
import sys

from analyze import save
from interaction import confidence


def regime(keys, digits, syllables, prefixes):
    if digits:
        return 'ninekey'
    ends = {0}
    for end in range(1, len(keys)+1):
        if any(i in ends and keys[i:end] in syllables for i in range(max(0,end-6), end)):
            ends.add(end)
    if len(keys) in ends:
        return 'full'
    if any(keys[i:] in prefixes for i in ends):
        return 'full_partial'
    if any(keys[i:i+n] in syllables for i in range(len(keys)) for n in range(2,7)):
        return 'mixed'
    return 'initials'


def audit(root):
    syllables = set((root/'Claude/syllables.txt').read_text().split())
    prefixes = {s[:i] for s in syllables for i in range(1,len(s))}
    temps = json.loads((root/'Gemini-M94/m94_summary.json').read_text())['calibrators_dev']['causal']
    totals = defaultdict(Counter)
    paired = defaultdict(lambda: defaultdict(lambda: [0,0]))
    with gzip.open(root/'Claude/results/raw.ndjson.gz','rt') as stream:
        for line in stream:
            row = json.loads(line)
            if row['split'] != 'test' or not row['perkey'][-1].get('gen'):
                continue
            last = row['perkey'][-1]
            tag = regime(row['keys'], row['spelling']=='ninekey', syllables, prefixes)
            key = dict(last)
            key['slots'] = next((k.get('slots',[]) for k in reversed(row['perkey']) if k['new']),[])
            if 'stitched' in key and any(slot[0]==key['lead'] for slot in key['slots']):
                del key['stitched']
            p = confidence(key,temps[tag]['T'])
            narrow = p is not None and p < .375 and tag != 'full_partial'
            policies = {'all':True, 'scored':p is not None, 'below35':p is not None and p < .35,
                        'below375_skip_partial':narrow, 'fallback':narrow or p is None}
            before = last['lead']==row['target']
            # Disjoint, previously unused test rows lack token measurements.
            # Settled menus also include corrections: an opportunity estimate only.
            observed = {'lead': next(iter(row['settled']), None)}
            probes = [('additional',observed)]
            if 'g' in last:
                probes = [('warm',last['g']),('cold',row['genLast']),('overlap',observed)]
            for source,call in probes:
                generated = ((call or {}).get('lead') or last['lead']) == row['target']
                for policy,allow in policies.items():
                    delta = int(generated) - int(before) if allow else 0
                    for group in ['all',row['spelling']]:
                        index = source,group,policy
                        t = totals[index]
                        t['n'] += 1
                        t['eligible'] += int(call is not None)
                        t['runs'] += int(call is not None and allow)
                        t['tokens'] += call.get('tok',0) if call and allow else 0
                        t['wins'] += int(delta>0)
                        t['losses'] += int(delta<0)
                        t['net'] += delta
                        if group == 'all':
                            pair = paired[index][row['cluster']]
                            pair[0] += 1
                            pair[1] += delta - (int(generated)-int(before))
    for index,t in sorted(totals.items()):
        source,group,policy = index
        lo = hi = ''
        if group == 'all':
            clusters = list(paired[index].values())
            rng = random.Random(941)
            diff = []
            for _ in range(2000):
                n,d = zip(*rng.choices(clusters,k=len(clusters)))
                diff.append(100*sum(d)/sum(n))
            diff.sort()
            lo,hi = diff[49],diff[1949]
        if source in ('additional','overlap'):
            t['tokens'] = ''
        yield dict(source=source,group=group,policy=policy,**t,vs_all_low_pp=lo,vs_all_high_pp=hi)


if __name__ == '__main__':
    save(Path(sys.argv[2]),list(audit(Path(sys.argv[1]))))
