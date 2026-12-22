"""External M9 diagnostic. Trigger at each new rank, use gold only for accounting."""
import csv
import gzip
import json
import math
from collections import Counter, defaultdict
from pathlib import Path
import sys
from analyze import save


def confidence(key, temperature):
    slots = key.get('slots', [])
    if len(slots) < 2 or key.get('mixedLead'):
        return None
    values = []
    sentence = 0
    ordinary = int(any(s[2]=='s' for s in slots))
    for text,lm,kind,kept,personal in slots:
        if kind == 's':
            cost = .1 * sentence - 2 * kept
            sentence += 1
        elif kind == 'i':
            cost = 2
        else:
            cost = ordinary
            ordinary += 1
        values.append((text, (lm + personal - cost)/temperature))
    if 'stitched' in key:
        values.append((key['lead'],(key['stitched']+1)/temperature))
    high = max(score for _,score in values)
    den = sum(math.exp(score-high) for _,score in values)
    return next((math.exp(score-high)/den for text,score in values if text == key['lead']),None)


def hints(src):
    fits = json.loads((src/'calibrators.json').read_text())['ranking']['fits']
    totals = defaultdict(Counter)
    with gzip.open(src/'raw.ndjson.gz','rt') as data:
        for line in data:
            row = json.loads(line)
            if row['split'] != 'test':
                continue
            layout = row['spelling']
            for method,temp in [('raw',1),('calibrated',fits[layout]['raw_T'])]:
                t = totals[layout,method]
                t['cases'] += 1
                visible = False
                for key in row['perkey']:
                    if not key['new']:
                        continue
                    p = confidence(key,temp)
                    hint = p is not None and p < .5
                    t['starts'] += int(hint and not visible)
                    visible = hint
                if visible:
                    t['at_end'] += 1
                    shown = row['first']
                    if shown[:1] == [row['target']]:
                        t['correct_lead'] += 1
                    elif row['target'] in shown[1:5]:
                        t['reachable'] += 1
                    else:
                        t['not_visible'] += 1
    fields = 'cases starts at_end correct_lead reachable not_visible'.split()
    return [dict(layout=k[0],method=k[1],**{f:t[f] for f in fields}) for k,t in sorted(totals.items())]


def calendar(path):
    totals = defaultdict(Counter)
    with path.open() as f:
        for r in csv.DictReader(f):
            if r['festival'] in ('春节','元旦','元宵','冬至'):
                group = 'original'
            elif r['festival'] in ('中秋','端午','七夕','除夕','清明','腊八','立秋','大雪'):
                group = 'additional'
            else:
                continue
            if r['axis'] not in ('festival_in_window','homophone_normal_in_window','off_season'):
                continue
            t = totals[group,r['axis']]
            t['n'] += 1
            base = r['base_top1']
            pick = r['med_cap10_pick']
            guarded = pick if r['real_rime_place'].isdigit() and int(r['real_rime_place']) > 0 else base
            for name,v in [('base',base),('boost',pick),('guard',guarded)]:
                t[name] += int(v == r['gold'])
    return [dict(group=a[0],axis=a[1],**t) for a,t in sorted(totals.items())]


if __name__ == '__main__':
    root,out = map(Path,sys.argv[1:])
    save(out/'interaction.csv',hints(root/'Claude/results'))
    save(out/'time.csv',calendar(root/'Gemini/rows_m9.csv'))
