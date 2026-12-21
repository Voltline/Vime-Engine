"""Counterfactual top-1 choices. A history belongs to one reading and one simulated writer."""
from collections import defaultdict
import itertools
import math
import random
import sys


def grams(text):
    return set(zip(text, text[1:]))


def similar(a, b):
    return bool(a and b) and len(a & b) >= .5 * math.sqrt(len(a) * len(b))


def evidence(history, query):
    # Each event: explicitly chosen word, preceding bigrams, disagreed with open ranker.
    recent = history[-4:]
    match = [h for h in recent if similar(query, h[1])]
    local = (len(match) >= 2 and all(h[0] == 0 for h in match[-2:])
             and any(h[2] for h in match[-2:]))
    diverse = (len(recent) == 4 and all(h[0] == 0 and h[1] for h in recent)
               and any(h[2] for h in recent)
               and all(not similar(a[1], b[1]) for a, b in itertools.combinations(recent, 2)))
    return local, diverse


rows = defaultdict(dict)
for path in sys.argv[1:]:
    for line in open(path, encoding="utf8"):
        if line.startswith("skip "):
            raise ValueError(line)
        _, key, side, lead, available, profile, step, base, model, gap, validation, before = line.split()
        rows[key, side, int(profile), validation][int(step)] = (
            int(lead), int(available), int(base), int(model), float(gap), grams(before))
assert len(rows) == 47 * 4
groups = defaultdict(list)
for (key, side, profile, validation), steps in rows.items():
    assert set(steps) == set(range(10))
    history = [(0, steps[i][-1], steps[i][3] != 0) for i in range(4)]
    for step in (4, 5, 6, 7, 8, 9):
        lead, available, base, model, gap, query = steps[step]
        local, diverse = evidence(history, query)
        if query:
            assert not any(evidence(history + [(1, query, True)], query))
        target = int(step == 5)
        if profile == 0 and step in (4, 5, 6, 8, 9):
            label = {4:"same",5:"switch",6:"local",8:"paraphrase",9:"empty"}[step]
        elif profile == 1 and step in (5, 7):
            label = "global" if step == 7 else "global-switch"
        else:
            continue
        def choose(pin):
            return base if not lead or not query or pin else model
        choices = [base, model, choose(local), choose(local or diverse)]
        # Test whether a strongly contextual challenger should override global memory.
        for threshold in (1, 2, 4):
            choices.append(choose(local or (diverse and gap <= threshold)))
        choices.append(choose(local or gap <= (4 if diverse else 2)))
        choices.extend([choose(gap <= 2), choose(gap <= 4), choose(local or gap <= 2)])
        label = ("test-" if validation == "1" else "dev-") + label
        groups[label].append((key, lead, available, [int(c == target) for c in choices]))

print("case n learnedLead otherInPool protected open local both guard1 guard2 guard4 conservative fixed2 fixed4 local2")
for label, items in groups.items():
    print(label, len(items), sum(i[1] for i in items), sum(i[2] for i in items),
          *(sum(col) for col in zip(*(i[3] for i in items))))
    assert len(items) == (32 if label.startswith("test-") else 62)

# Resample whole readings, preserving both directions.
for label in groups:
    rng = random.Random(1729)
    for a, b in [(1, 0), (7, 1), (7, 0), (7, 8)]:
        grouped = defaultdict(int)
        for key, _, _, scores in groups[label]:
            grouped[key] += scores[a] - scores[b]
        values = list(grouped.values())
        boot = sorted(sum(rng.choices(values, k=len(values))) * 50 / len(values) for _ in range(5000))
        print(label, a, b, round(boot[125], 1), round(boot[4874], 1))
