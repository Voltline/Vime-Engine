"""Evaluate the predeclared criteria on paired rows, without pooling profiles."""
from collections import defaultdict
from pathlib import Path
import sys

cases = [(0, 4, "same"), (0, 5, "switch"), (0, 6, "similar"),
         (0, 8, "paraphrase"), (1, 7, "global"), (1, 5, "global-switch"),
         (0, 9, "empty"), (1, 9, "global-empty")]
passed = [True, True]
for split, name in (("fresh", "fresh.txt"), ("old", "pairs.txt")):
    keys = [line.split()[0] for line in Path(__file__).with_name(name).read_text().splitlines()]
    rows = defaultdict(dict)
    missing = set()
    for side in range(2):
        path = Path(sys.argv[1]) / f"{split}-{side}.tsv"
        for line in path.read_text().splitlines():
            tag, key, direction, *fields = line.split()
            assert int(direction) == side and key in keys
            item = key, side
            if tag == "skip":
                missing.add(item)
                continue
            assert tag == "trial"
            profile, step, *answers, count, learned, available = map(int, fields)
            assert len(answers) == 5 and (profile, step) not in rows[item]
            rows[item][profile, step] = (answers, count, learned, available)
    assert len(rows) + len(missing) == 2 * len(set(keys)) and not missing.intersection(rows)
    assert all(len(v) == 12 for v in rows.values())
    print(split, len(rows), "skipped", sorted(missing))
    print("case base open calibrated fixed adaptive | eligible retained(open ref fixed adaptive) need | insufficient")
    for profile, step, label in cases:
        data = [v[profile, step] for v in rows.values()]
        correct = [[int(a == (step == 5)) for a in r[0]] for r in data]
        if step == 5:
            eligible = [c for c in correct if not c[0] and c[1]]
        else:
            eligible = [c for c in correct if c[0]]
        assert eligible
        retained = [sum(col) for col in zip(*eligible)]
        need = (len(eligible) * {5: 90, 9: 100}.get(step, 95) + 99) // 100
        for i in range(2):
            passed[i] &= retained[i + 3] >= need
        print(label, *map(sum, zip(*correct)), "|", len(eligible), *retained[1:], need, "|",
              sum(lead and a[1] != 0 and n < 2 and step != 9 for a, n, lead, _ in data))
    print("learned lead, other in pool", *[sum(v[0, 5][i] for v in rows.values()) for i in (2, 3)])
print("fixed, adaptive pass", *passed)
