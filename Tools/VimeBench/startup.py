"""Paired cold-start diagnostic, time measured from the final key."""
import sys
from pathlib import Path
from analyze import load, save


def main(out):
    rows = []
    for i in range(4):
        for v in ('V1','V7'):
            for (repeat,context,_),row in load(out/f'{v}-{i}.jsonl',v,2,('initials',)).items():
                frames = row['keys'][-1]
                for cutoff in (150,450):
                    ids = next((f['ids'] for f in reversed(frames) if f['ms']<=cutoff), [])
                    rows.append(dict(rep=i,variant=v,repeat=repeat,context=context,ms=cutoff,
                                     first_ms=frames[0]['ms'] if frames else '',
                                     empty=int(not ids),rank=ids.index(0)+1 if 0 in ids else 0))
    save(out/'startup.csv',rows)


if __name__=='__main__':
    main(Path(sys.argv[1]))
