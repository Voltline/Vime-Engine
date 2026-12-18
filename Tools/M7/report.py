"""Compare only identical, ready events. Keep missing events visible."""
import json
import math
import sys
from pathlib import Path
from collections import defaultdict


def load(path):
    events = {}
    for line in path.read_text().splitlines():
        row = json.loads(line)
        if not row["rep"]:
            continue
        key = tuple(row[k] for k in ("layout", "id", "step", "rep"))
        if key in events:
            raise ValueError(f"Duplicate {key}")
        events[key] = row
    for layout in ("nine", "full"):
        for i, size in enumerate([5, 5, 4, 8, 5, 18]):
            for rep in range(1, 6):
                for step in range(size + 2):
                    if events[layout, i, step, rep]["label"] != (step in (size - 1, size + 1)):
                        raise ValueError("Incorrect labels")
    if len(events) != 570:
        raise ValueError("Unexpected event count")
    return events


def summarize(mode, events):
    groups = defaultdict(list)
    ready = [r for r in events.values() if r["ready"]]
    for key, row in events.items():
        if row["ready"]:
            groups[key[:-1]].append(row)
    complete = [rows for rows in groups.values() if len(rows) == 5]
    variations = {k: sum(len({r[k] for r in rows}) > 1 for rows in complete)
                  for k in ("raw", "scored", "first", "top", "end")}
    def counts(rows, keys):
        return {k: sum(r[k] for r in rows) for k in keys}
    def p95(values):
        return round(sorted(values)[math.ceil(len(values) * .95) - 1], 2) if values else None
    print(mode, "ready", len(ready), "/", len(events), "complete", len(complete), "vary", variations)
    print("  all ready", counts(ready, ["changes", "miss", "used"]), "lastChangeP95", p95([r["lastMS"] for r in ready]))
    for layout in ("full", "nine"):
        labels = [r for r in ready if r["label"] and r["layout"] == layout]
        print(" ", layout, len(labels), counts(labels, ["recall", "sent", "used"]),
              "top1/5", sum(r["rank"] == 1 for r in labels), sum(0 < r["rank"] <= 5 for r in labels),
              "scoreCallbackP95", p95([r["ms"] for r in labels if r["ms"] >= 0]))


def compare(a, b, left, right):
    pairs = [(l, right[k]) for k, l in left.items() if l["ready"] and right[k]["ready"]]
    labels = [(l, r) for l, r in pairs if l["label"]]
    print(a, b, "paired", len(pairs), "diff", {k: sum(l[k] != r[k] for l, r in pairs)
                                             for k in ("raw", "scored", "top", "end")})
    print("  paired submitted texts", sum(l["n"] for l, r in pairs), sum(r["n"] for l, r in pairs))
    print("  labels", len(labels), "pool diff", sum(l["raw"] != r["raw"] for l, r in labels),
          "first lost", sum(l["rank"] == 1 and r["rank"] != 1 for l, r in labels),
          "up/equal/down", [sum(((l["rank"] or math.inf) > (r["rank"] or math.inf)) -
                                ((l["rank"] or math.inf) < (r["rank"] or math.inf)) == d
                                for l, r in labels) for d in (1, 0, -1)])


if __name__ == "__main__":
    folder = Path(sys.argv[1])
    runs = {m: load(folder / f"{m}.jsonl") for m in (sys.argv[2:] or "ABCD")}
    for m, events in runs.items():
        summarize(m, events)
    for a, b in ("AB", "BC", "CD", "AC", "AD"):
        if a in runs and b in runs:
            compare(a, b, runs[a], runs[b])
    for mode, events in runs.items():
        labels = [row for row in events.values() if row["label"]]
        pending = sum(not row["ready"] or (row["n"] > 0 and row["ms"] < 0) for row in labels)
        print(mode, "unresolved endpoints", pending, "max callback ms",
              max((round(row["ms"], 2) for row in labels if row["ms"] >= 0), default=None))
        if pending:
            raise ValueError("Do not interpret a cancelled endpoint as a completed score")
        for i in range(6):
            for layout in ("full", "nine"):
                rows = [r for r in labels if r["layout"] == layout and r["id"] == i]
                print(mode, i, layout, "ranks", sorted({r["rank"] for r in rows}),
                      "sent", sum(r["sent"] for r in rows), "batch", sorted({r["n"] for r in rows}))
