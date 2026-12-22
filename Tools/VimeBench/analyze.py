"""Replay metrics and paired effects. Standard library only."""
import csv
import json
import math
import random
import statistics
import sys
from pathlib import Path
from policy import simulate, USERS

MODES = ('full','initials','mixed','typo','ninekey','flypy')
VARIANTS = ('V0','V1','V2','V3','V4','V5')
SEEDS = (1,2,3)
mean = statistics.fmean


def load(path, variant, count, layouts=MODES):
    rows = {}
    with path.open() as f:
        for line in f:
            row = json.loads(line)
            key = row['group'], row['context'], row['layout']
            if key in rows or row['variant'] != variant or not row['keys'] or row['chars'] <= 0:
                raise ValueError((path, key))
            for frames in row['keys']:
                times = [x['ms'] for x in frames]
                if times != sorted(times) or any(not math.isfinite(t) or t < 0 for t in times):
                    raise ValueError('Invalid frame timing')
            rows[key] = row
    expected = {(i, c, m) for i in range(count) for c in (0,1) for m in layouts}
    if rows.keys() != expected:
        raise ValueError(f'Incomplete matrix: {len(expected ^ rows.keys())} different keys')
    return rows


def last(row):
    frames = row['keys'][-1]
    return frames[-1]['ids'] if frames else []


def metrics(row):
    final = last(row)
    frames = row['keys'][-1]
    initial = frames[0]['ids'] if frames else []
    flips = moves = late = 0
    for key in row['keys']:
        for a,b in zip(key,key[1:]):
            flips += a['ids'][:1] != b['ids'][:1]
            if a['ids'][:5] != b['ids'][:5]:
                moves += 1
                late += b['ms'] - key[0]['ms'] >= 100
    return dict(top1=int(final[:1]==[0]), top5=int(0 in final[:5]), top20=int(0 in final),
                first=int(initial[:1]==[0]), lead_changes=flips, strip_changes=moves,
                late_changes=late, pending=int(row['pending']), empty=int(not final),
                keys=len(row['keys']), missing_keys=sum(not k for k in row['keys']))


def interval(values, samples):
    est = mean(values)
    draws = sorted(sum(values[i] for i in ids)/len(ids) for ids in samples)
    return est, draws[len(draws)//40], draws[len(draws)*39//40-1]


def save(path, records):
    with path.open('w', newline='') as f:
        w = csv.DictWriter(f, fieldnames=records[0].keys(),lineterminator='\n')
        w.writeheader()
        for rec in records:
            w.writerow({k:round(v,6) if isinstance(v,float) else v for k,v in rec.items()})


def populations(rows):
    yield 'all',list(rows)
    for i in (0,1):
        yield ('seen','new')[i], [k for k in rows if k[1]==i]
    for layout in MODES:
        yield layout, [k for k in rows if k[2]==layout]


def summary(table, keys):
    return {k:mean(table[i][k] for i in keys) for k in table[keys[0]]}


def summarize_acts(row, full, user):
    acts = [simulate(row,full,user,s) for s in SEEDS]
    out = {key:mean(getattr(a,key) for a in acts) for key in vars(acts[0])}
    for label,look in [('cost',.25), ('cheap',.045), ('slow',.45)]:
        out[label] = mean((sum(a.parts())+look*a.looks)/row['chars'] for a in acts)
    out['kspc'] = sum(out[k] for k in ('keys','taps','spaces','deletes','pages')) / row['chars']
    out['completed'] = 1 - out['unresolved'] - out['unnoticed']
    out['selection_actions'] = out['taps'] + out['spaces'] + out['pages']
    return out


def diagnose(baseline, mode):
    """Nested injected failures at the decision point only; no feedback into typing."""
    result = {}
    for key,row in baseline.items():
        frames = row['keys'][-1]
        if not frames:
            result[key] = row
            continue
        original = frames[-1]
        ids = original['ids'][:]
        r = random.Random(str(key))
        draw = r.random()
        if mode.startswith('top') and len(ids)>1 and ids[0]==0 and draw<float(mode[3:])/100:
            ids[:2] = ids[:2][::-1]
        elif mode=='drop10' and draw<.1:
            ids = [v for v in ids if v!=0]
        elif mode=='jitter':
            ids = [v for _,v in sorted((i+r.gauss(0,1.5),v) for i,v in enumerate(ids))]
        # Non-target lengths are anonymized. Retain the original length as a proxy.
        frame = dict(original, ids=ids)
        result[key] = dict(row, keys=row['keys'][:-1]+[frames+[frame]])
    return result


def main(directory):
    count = sum(bool(line.strip()) and not line.startswith('#') for line in
                Path(__file__).with_name('cases.txt').read_text().splitlines())
    inputs = {v:load(directory/(v+'.jsonl'), v, count) for v in VARIANTS}
    repeat = directory.parent/'checks/repeat.jsonl'
    if repeat.exists():
        inputs['repeat'] = load(repeat,'V1',count)
    long_run = directory.parent/'checks/long.jsonl'
    if long_run.exists():
        long = load(long_run,'V1',count)
        inputs['long'] = long
        inputs['cut150'] = {k:dict(r, keys=r['keys'][:-1] + [[f for f in r['keys'][-1] if f['ms'] <= 150]])
                            for k,r in long.items()}
        # Same-run slice. The pending bit at 450 ms cannot be reused at 150 ms.
    for m in ('top5','top15','drop10','jitter'):
        inputs[m] = diagnose(inputs['V1'],m)
    for rows in inputs.values():
        if any((r['chars'],len(r['keys'])) != (inputs['V1'][k]['chars'],len(inputs['V1'][k]['keys']))
               for k,r in rows.items()):
            raise ValueError('Mismatched key counts across variants')
    target = directory.parent/'analysis'
    target.mkdir(exist_ok=True)
    engine, paired, policy = [], [], []
    rng = random.Random(902)
    samples = [rng.choices(range(count),k=count) for _ in range(5000)]
    tables = {}
    for v,rows in inputs.items():
        obs = {k:metrics(r) for k,r in rows.items()}
        tables[v] = {'engine':obs}
        for pop,keys in populations(rows):
            frame_times = sorted(rows[k]['keys'][-1][0]['ms'] for k in keys if rows[k]['keys'][-1])
            pct = lambda p: frame_times[math.ceil(p*len(frame_times))-1] if frame_times else None
            first = [last(rows[k])[:1]==[0] for k in keys]
            base = [last(inputs['cut150' if v=='long' else 'V1'][k])[:1]==[0] for k in keys]
            measured = summary(obs,keys)
            if v=='cut150':
                measured['pending'] = None
            engine.append(dict(variant=v,scope=pop,n=len(keys),**measured,
                               wins=sum(a and not b for a,b in zip(first,base)),
                               losses=sum(b and not a for a,b in zip(first,base)),
                               first_p50=pct(.50),first_p95=pct(.95)))
        for user in USERS:
            table = {k:summarize_acts(row,rows[k[0],k[1],'full'],user) for k,row in rows.items()}
            tables[v][user] = table
            for pop,keys in populations(rows):
                selections = sum(table[k]['selection_actions'] for k in keys)
                chars = sum(rows[k]['chars'] for k in keys)
                policy.append(dict(variant=v,user=user,scope=pop,kyss=chars/selections if selections else None,
                                   **summary(table,keys)))
    for v,users in tables.items():
        if v=='V1':
            continue
        for name,table in users.items():
            reference = 'cut150' if v == 'long' else 'V1'
            ref = tables[reference][name]
            fields = ['top1','top5','lead_changes'] if name=='engine' else ['cost']
            for field in fields:
                diff = [0.]*count
                for k in table:
                    diff[k[0]] += (table[k][field]-ref[k][field])/(2*len(MODES))
                delta,lo,hi = interval(diff,samples)
                paired.append(dict(variant=v,reference=reference,user=name,field=field,delta=delta,low=lo,high=hi))
    save(target/'engine.csv',engine)
    save(target/'policies.csv',policy)
    save(target/'paired.csv',paired)


if __name__ == '__main__':
    main(Path(sys.argv[1]))
