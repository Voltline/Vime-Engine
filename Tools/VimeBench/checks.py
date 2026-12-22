"""Independent follow-ups to the six variants, with explicit paired keys."""
from pathlib import Path
import sys
from analyze import load, last, metrics, populations, save, summary, summarize_acts


def count(name):
    return sum(line.strip() and not line.startswith('#') or False
               for line in Path(__file__).with_name(name).read_text().splitlines())


def main(out):
    checks = out / "checks"
    analysis = out / "analysis"
    analysis.mkdir(exist_ok=True)
    n = count('cases.txt')
    base = load(out/'traces/V1.jsonl','V1',n)
    rep = load(checks/'repeat.jsonl','V1',n)
    long = load(checks/'long.jsonl','V1',n)
    records = []
    for scope,keys in populations(base):
        deltas = []
        for k in keys:
            frames = long[k]['keys'][-1]
            early = [f for f in frames if f['ms']<=150]
            before = early[-1]['ids'] if early else []
            after = last(long[k])
            deltas.append(dict(
                repeat_top1=(last(base[k])[:1]==[0]) != (last(rep[k])[:1]==[0]),
                repeat_top5=(0 in last(base[k])[:5]) != (0 in last(rep[k])[:5]),
                had_early=bool(before),
                later_first=not before and bool(after),
                lead_changed=bool(before) and before[:1]!=after[:1],
                strip_changed=bool(before) and before[:5]!=after[:5],
                top1_gain=before[:1]!=[0] and after[:1]==[0],
                top1_loss=before[:1]==[0] and after[:1]!=[0],
                top5_gain=0 not in before[:5] and 0 in after[:5],
                top5_loss=0 in before[:5] and 0 not in after[:5]))
        records.append(dict(scope=scope,n=len(keys),**{f:sum(d[f] for d in deltas) for f in deltas[0]}))
    save(analysis/'stability.csv',records)
    phrases = []
    for v in ['V0','V1']:
        rows = load(checks/f'phrase-{v}.jsonl',v,count('phrases.txt'))
        obs = {k:metrics(r) for k,r in rows.items()}
        acts = {k:summarize_acts(r,rows[k[0],k[1],'full'],'phrase') for k,r in rows.items()}
        for scope,keys in populations(rows):
            prof = summary(acts,keys)
            label = {'seen':'related','new':'general'}.get(scope,scope)
            phrases.append(dict(variant=v,scope=label,n=len(keys),**summary(obs,keys),
                                phrase_cost=prof['cost'],completed=prof['completed']))
    save(analysis/'phrases.csv',phrases)


if __name__=='__main__':
    main(Path(sys.argv[1]))
