import json
import sys
from pathlib import Path

folder = Path(sys.argv[1])
runs = [[json.loads(line) for line in (folder / f"{mode}.jsonl").read_text().splitlines()]
        for mode in "ACD"]
keys = [(i, layout, ctx) for i in range(64) for layout in ("full", "nine") for ctx in (False, True)]
for rows in runs:
    if [(r["id"], r["layout"], r["context"]) for r in rows] != keys:
        raise ValueError("Incomplete run")
for pair in range(0, len(keys), 2):
    if len({(r["pool"], r["raw"], r["holdout"]) for rows in runs for r in rows[pair:pair+2]}) != 1:
        raise ValueError(f"Different candidate pool at {keys[pair]}")

def stats(label, indices):
    def hit(r, k):
        return 0 < r["rank"] <= k
    def metric(rows):
        subset = [rows[i] for i in indices]
        return tuple(sum(hit(r, k) for r in subset) for k in (1, 5)) + (
            sum(r["sent"] for r in subset), sum(r["count"] for r in subset))
    def flips(a, b, k):
        return sum(hit(runs[a][i], k) and not hit(runs[b][i], k) for i in indices)
    print(label, len(indices), "raw", sum(runs[0][i]["raw"] > 0 for i in indices),
          *map(metric, runs), "C->D top1/top5 lost", flips(1, 2, 1), flips(1, 2, 5))

print("N, raw hits, A C D (top1, top5, target submitted, total submitted)")
for split in ("all", "dev", "held"):
    for ctx in (False, True):
        indices = [i for i, r in enumerate(runs[0]) if r["context"] == ctx and
                   (split == "all" or r["holdout"] == (split == "held"))]
        stats((split, ctx), indices)
        stats("raw9-16", [i for i in indices if 9 <= runs[0][i]["raw"] <= 16])
        if split == "all":
            for layout in ("full", "nine"):
                stats(layout, [i for i in indices if runs[0][i]["layout"] == layout])
