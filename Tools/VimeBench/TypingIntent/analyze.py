"""Pair by user and resample users within each touch family and typing habit."""
import csv
import random
import sys
from collections import defaultdict
from pathlib import Path


def summarize(mode, scope, groups, reference, draws):
    actual, other = groups["fixed"], groups[reference]
    if actual.keys() != other.keys():
        raise ValueError("Unpaired users")
    taps = [0] * 288
    delta = [0] * 288
    for user, (n, good, bad, _) in actual.items():
        count, fixed, broken, _ = other[user]
        if n != count:
            raise ValueError("Unpaired taps")
        taps[user] = n
        delta[user] = good - bad - fixed + broken
    total = sum(taps)
    dist = sorted(1000 * sum(map(delta.__getitem__, sample)) / sum(map(taps.__getitem__, sample))
                  for sample in draws)
    rates = [sum(v[j] for v in group.values()) * 1000 / total
             for group in (other, actual) for j in (1, 2)]
    worst = min(1000 * delta[i] / taps[i] for i in actual)
    values = [*rates, 1000 * sum(delta) / total, dist[49], dist[1949], worst]
    return [mode, scope, reference, total, *(round(v, 2) for v in values),
            sum(v < 0 for v in delta), sum(v[3] for v in actual.values())]


def analyze(root, mode, writer):
    groups = defaultdict(lambda: defaultdict(lambda: defaultdict(lambda: [0] * 4)))
    strata = defaultdict(set)
    with (root / mode / "taps.csv").open() as source:
        for row in csv.DictReader(source):
            user = int(row["user"])
            strata[row["family"], row["habit"]].add(user)
            for scope in ["all"] + [f"{k}-{row[k]}" for k in ("kind", "family", "habit", "phase")]:
                counts = groups[scope][row["rule"]][user]
                for i, field in enumerate(("n", "fixed", "broken", "centre")):
                    counts[i] += int(row[field])
    if len(strata) != 36 or any(len(u) != 8 for u in strata.values()):
        raise ValueError("Incomplete synthetic cohort")
    rng = random.Random(9131)
    draws = [[i for users in strata.values() for i in rng.choices(sorted(users), k=8)]
             for _ in range(2000)]
    for scope, group in groups.items():
        refs = ("existing", "off", "weight", "inside", "after") if scope == "all" else ("existing",)
        for reference in refs:
            writer.writerow(summarize(mode, scope, group, reference, draws))


if __name__ == "__main__":
    writer = csv.writer(sys.stdout, lineterminator="\n")
    writer.writerow("mode,scope,reference,taps,old_fixed,old_broken,fixed,broken,net_change,low,high,worst,worse_users,centre_errors".split(","))
    for mode in ("english", "noenglish"):
        analyze(Path(sys.argv[1]), mode, writer)
