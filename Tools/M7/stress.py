import json
import sys
from pathlib import Path
from math import ceil

folder = Path(sys.argv[1])
def read(name):
    return list(map(json.loads, (folder / (name + ".jsonl")).read_text().splitlines()))

def metrics(rows):
    times = sorted(r["ms"] for r in rows)
    return (sum(r["rank"] == 1 for r in rows), sum(0 < r["rank"] <= 5 for r in rows),
            sum(r["count"] for r in rows), round(times[ceil(.95 * len(rows))-1], 2))

def losses(a, b):
    return tuple(sum(0 < x["rank"] <= k and not 0 < y["rank"] <= k for x,y in zip(a,b)) for k in (1,5))

for name, count in [("cases",64), ("contrast",22), ("words",24), ("weak",64)]:
    runs = [read(name+"-"+mode) for mode in "CDE"]
    for rows in runs:
        if [(r["id"],r["layout"],r["context"]) for r in rows] != [
            (i,l,c) for i in range(count) for l in ("full","nine") for c in (False,True)]:
            raise ValueError(name)
    if any(len({r["pool"] for r in group}) > 1 for group in zip(*runs)):
        raise ValueError("pool drift: "+name)
    for held in [None, True]:
        a,b,c = [[r for r in rows if r["context"] and (held is None or r["holdout"])] for rows in runs]
        print(name, "held" if held else "all", len(a), *map(metrics,(a,b,c)), "loss D/E", losses(a,b), losses(a,c))

for layout in ("full", "nine"):
    runs = [read(f"{layout}-{n}") for n in range(1,6)]
    for run in runs:
        if [(r["rep"],r["step"]) for r in run] != [(i,j) for i in range(3) for j in range(7)]:
            raise ValueError(layout)
    for rep in range(3):
        groups = list(zip(*runs))[7*rep:7*(rep+1)]
        rows = [r for group in groups for r in group if r["ready"]]
        print(layout,rep,"ready/warm/used/miss/changes",len(rows),
              *[sum(r[k] for r in rows) for k in ("warm","used","miss","changes")])
        for i, group in enumerate(groups):
            valid = [r for r in group if r["ready"]]
            diff = [k for k in ("warm","raw","scored","used","first","top","end")
                    if len({r[k] for r in valid}) > 1]
            if diff:
                print("  step",i,diff)
    for first, second in [(0, 1), (1, 2)]:
        pairs = [(r[7*first+i], r[7*second+i]) for r in runs for i in range(7)
                 if r[7*first+i]["ready"] and r[7*second+i]["ready"]]
        print(layout, first, second, "paired", len(pairs), {
            key: sum(x[key] != y[key] for x,y in pairs)
            for key in ("raw","scored","used","first","top","end")})
        for x,y in pairs:
            if x["end"] != y["end"]:
                print("  diff",x["step"],x["warm"],y["warm"],x["n"],y["n"],x["used"],y["used"])

from collections import Counter
for layout in ("full", "nine"):
    runs = [read(f"long/{layout}-{n}") for n in range(1, 6)]
    if any(len(run) != 21 for run in runs):
        raise ValueError("Incomplete 200 ms run")
    rows = [r for run in runs for r in run if r["rep"] == 2 and r["changes"]]
    print(layout, "200 ms", len(rows), Counter(tuple(r["sources"]) for r in rows),
          "vary", [i for i in range(7) if len({run[i+14]["end"] for run in runs}) > 1])
    if rows:
        print("range", min(r["lastMS"] for r in rows), max(r["lastMS"] for r in rows))
