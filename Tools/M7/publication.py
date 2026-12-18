from pathlib import Path
from statistics import median
from collections import Counter
import sys
import json

root = Path(sys.argv[1])
starts = list(map(json.loads, (root / "start.jsonl").read_text().splitlines()))
if Counter((r["strategy"], r["nine"]) for r in starts) != Counter(
        {(s,n):5 for s in ("lazy","load","batch") for n in (False, True)}):
    raise ValueError("Incomplete starts")
for nine in (False, True):
    for strategy in ("lazy", "load", "batch"):
        runs = [r for r in starts if r["nine"] == nine and r["strategy"] == strategy]
        rows = [row for r in runs for row in r["rows"]]
        first = [row for row in rows if row["step"] == 0]
        ms = [r["first"] for r in first if r["first"] >= 0]
        print(nine, strategy, "idle",median(r["idle"] for r in runs),
              "warm",sum(r["warm"] for r in runs),
              "first ready",len(ms),"first ms",round(median(ms),2) if ms else None,
              "first used",sum(r["used"] for r in first),
              "ready/used",sum(r["ready"] for r in rows),sum(r["used"] for r in rows),
              "final hit",sum(r["rows"][-1]["correct"] for r in runs))
pub = list(map(json.loads,(root / "publish.jsonl").read_text().splitlines()))
if [(r["id"], r["nine"],r["typo"]) for r in pub] != [
        (i,n,t) for i in range(1,17) for n in (False, True) for t in (False, True)]:
    raise ValueError("Incomplete publication run")
for nine in (False,True):
    for typo in (False,True):
        rows = [r for r in pub if r["nine"] == nine and r["typo"] == typo]
        print(nine,typo,"changes/lead",sum(len(r["times"])>1 for r in rows),
              sum(r["leadChanged"] for r in rows))
        for k in (1,5):
            hits = [(0 < r["ranks"][0] <= k, 0 < r["ranks"][-1] <= k) for r in rows]
            print(k, "first/final", sum(a for a,b in hits),sum(b for a,b in hits),
                  "gain/loss",hits.count((False,True)),hits.count((True,False)))
for limit in (80, 120, 150, 400):
    def rank_at(row):
        return next((rank for rank,t in reversed(list(zip(row["ranks"],row["times"])))
                     if t <= limit), None)
    ranks = [rank_at(r) for r in pub if r["typo"]]
    print(limit, "ms typo ready/top1/top5", sum(r is not None for r in ranks),
          ranks.count(1), sum(r is not None and 0 < r <= 5 for r in ranks))
