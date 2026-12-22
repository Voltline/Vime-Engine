"""Paired bootstrap by word; prompts are not independent observations."""
import random
import statistics
import sys
from pathlib import Path
from analyze import load, metrics, interval, save
from checks import count


def main(out, serial=False, gate=False):
    layouts = ('initials', 'mixed', 'full', 'typo')
    if serial:
        layouts = layouts[:1] if gate else layouts[:2]
    n = count('transfer.txt')
    draws = random.Random(901)
    samples = [draws.choices(range(n), k=n) for _ in range(3000)]
    records = []
    variants = ('V1','V6') if serial else ('V1','V4','V3','V6')
    if gate:
        variants = ("V1","V7")
    for variant in variants:
        raw = load(out/f'{variant}.jsonl', variant, n, layouts)
        rows = {k:metrics(r) for k,r in raw.items()}
        if variant == 'V1':
            base = rows
        for layout in layouts:
            keys = [(i,c,layout) for i in range(n) for c in (0,1)]
            frames = [f[0]['ms'] for k in keys for f in raw[k]['keys'] if f]
            record = dict(variant=variant,layout=layout,n=len(keys),
                          first_p95_ms=statistics.quantiles(frames,n=100)[94])
            for name in ('top1','top5','top20','lead_changes','late_changes','pending','missing_keys'):
                record[name] = sum(rows[k][name] for k in keys)
                if name in ('top1','top5'):
                    delta = [rows[k][name]-base[k][name] for k in keys]
                    record[name+'_wins'] = delta.count(1)
                    record[name+'_losses'] = delta.count(-1)
                    effect = interval([(a+b)/2 for a,b in zip(delta[::2],delta[1::2])],samples)
                    for label,value in zip(('pp','low','high'),effect):
                        record[name+'_'+label] = value*100
            records.append(record)
    save(out/'transfer.csv',records)


if __name__ == '__main__':
    main(Path(sys.argv[1]), '--serial' in sys.argv, "--gate" in sys.argv)
