"""Compare two M4 latency CSV files with identical event sequences."""
import csv
import math
import sys
from collections import defaultdict


def read(path):
    with open(path, newline="", encoding="utf-8") as source:
        rows = [row for row in csv.DictReader(source) if int(row["round"]) > 0]
    if not rows:
        raise ValueError(f"No warm samples in {path}")
    return rows


def key(row):
    return tuple(row[k] for k in ("round", "trace", "operation", "step"))


def percentile(values, p):
    return sorted(values)[math.ceil(len(values) * p / 100) - 1]


def compare(shared, native):
    left, right = read(shared), read(native)
    if list(map(key, left)) != list(map(key, right)):
        raise ValueError("Event sequences differ")
    groups = defaultdict(list)
    for a, b in zip(left, right):
        groups[a["trace"], a["operation"]].append((a, b))
    print("trace,op,engine,n,empty,paired,sync_p95_us,current_p50_us,current_p95_us,"
          "current_p99_us,current_max_us,read_p95_us,paired_current_p95_us,"
          "changed_steps,overruns")
    for (trace, op), pairs in groups.items():
        for side, engine in enumerate(("shared", "native")):
            rows = [pair[side] for pair in pairs]
            both = [pair[side] for pair in pairs if all(int(row["count"]) for row in pair)]
            current = [float(r["current_us"]) for r in rows]
            metrics = [percentile([float(r["sync_us"]) for r in rows], 95),
                       *(percentile(current, p) for p in (50, 95, 99, 100)),
                       percentile([float(r["read_us"]) for r in rows], 95),
                       percentile([float(r["current_us"]) for r in both], 95) if both else math.nan]
            print(trace, op, engine, len(rows), sum(int(r["count"]) == 0 for r in rows),
                  len(both), *(round(v, 2) for v in metrics),
                  sum(int(r.get("changes", 0)) > 0 for r in rows),
                  sum(float(r.get("overrun_us", 0)) > 0 for r in rows), sep=",")


if __name__ == "__main__":
    compare(*sys.argv[1:])
