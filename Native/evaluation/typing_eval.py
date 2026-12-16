"""Generate and replay full-pinyin typing paths without exporting candidate text."""
import argparse
from collections import defaultdict
from dataclasses import dataclass
import hashlib
import json
from pathlib import Path
import re
import subprocess
import tempfile

CORPUS = Path(__file__).with_name("typing.tsv")
# Native host options(VIME_ZH): hold prefix, initials, mixed English, spelling.
OPTIONS = 16384 | 4 | 2 | 1
ROWS = ("qwertyuiop", "asdfghjkl", "zxcvbnm")
POS = {c: (x + inset, y) for y, (row, inset) in enumerate(zip(ROWS, (0, .5, 1.4)))
       for x, c in enumerate(row)}


@dataclass(frozen=True)
class Trial:
    name: str
    group: str
    target: str
    keys: str
    actions: tuple


def variants(key):
    for i, char in enumerate(key):
        left, right = key[:i], key[i + 1:]
        yield "drop", left + right
        yield "repeat", left + char * 2 + right
        if right and right[0] != char:
            yield "swap", left + right[0] + char + right[1:]
        x, y = POS[char]
        for other, (u, v) in POS.items():
            if other != char and (x-u)**2 + (y-v)**2 <= 1.25**2:
                yield "row" if y == v else "diagonal", left + other + right


def trials(split, source=CORPUS):
    seen = set()
    for line in source.read_text(encoding="utf8").splitlines():
        part, target, spelling = line.split("\t")
        syllables = spelling.split(" ")
        keys = "".join(syllables)
        if (part not in ("dev", "holdout") or keys in seen or len(syllables) != len(target)
                or any(not re.fullmatch("[a-z]+", s) for s in syllables)):
            raise ValueError(line)
        seen.add(keys)
        if part != split:
            continue
        def trial(group, typed, actions=None):
            return Trial(f"{keys}/{group}/{typed}", group, target, typed, tuple(actions or typed))
        yield trial("clean", keys)
        yield trial("repair", keys, [*keys, ":back", keys[-1]])
        yield trial("initials", "".join(s[0] for s in syllables))
        yield trial("mixed", syllables[0] + "".join(s[0] for s in syllables[1:]))
        # One error in each syllable in turn. Deduplicate repeated-letter deletions.
        offset = 0
        emitted = set()
        for s in syllables:
            for group, replacement in variants(s):
                typed = keys[:offset] + replacement + keys[offset + len(s):]
                if typed not in emitted:
                    yield trial(group, typed)
                    emitted.add(typed)
            offset += len(s)


def rank(frame, target, length):
    return next((i for i, (word, consumed) in enumerate(frame, 1)
                 if word == target and consumed == length), 0)


def measure(trial, frames):
    if len(frames) != len(trial.actions):
        raise ValueError("incomplete frames " + trial.name)
    final = rank(frames[-1], trial.target, len(trial.keys))
    # Among frames that have a correct leading prefix, count losses on the next key.
    good = [bool(f) and trial.target.startswith(f[0][0]) for f in frames]
    return dict(rank=final, steps=len(frames), opportunities=sum(good[:-1]),
                losses=sum(a and not b for a, b in zip(good, good[1:])))


def capture(cases, stream):
    results = {}
    for i, case in enumerate(cases):
        if stream.readline().rstrip() != f"@case {i}":
            raise ValueError("missing case " + case.name)
        frames = []
        for action in (f":options={OPTIONS}", *case.actions):
            line = stream.readline()
            if not line.startswith(action + "\tcommit=\tpreedit="):
                raise ValueError("unexpected action or commit " + case.name)
            if not stream.readline().startswith("  caret=") or not stream.readline().startswith("  syllables="):
                raise ValueError("missing frame " + case.name)
            rows = []
            while True:
                line = stream.peek_line()
                if not line.startswith("  ["):
                    break
                stream.readline()
                if len(rows) < 20:
                    item = re.fullmatch(r"  \[(\d+)\] (.+) / (.+)  keys=(\d+) cost=(\d+)\n", line)
                    if not item or int(item[1]) != len(rows):
                        raise ValueError("invalid candidate " + case.name)
                    rows.append((item[2], int(item[4])))
            frames.append(rows)
        results[case.name] = measure(case, frames[1:])
    if stream.readline():
        raise ValueError("unexpected trailing output")
    return results


class Lines:
    def __init__(self, stream):
        self.stream = stream
        self.line = None

    def peek_line(self):
        if self.line is None:
            self.line = self.stream.readline()
        return self.line

    def readline(self):
        line = self.peek_line()
        self.line = None
        return line


def replay(executable, pack, cases):
    with tempfile.TemporaryDirectory() as folder:
        batch = Path(folder) / "inputs"
        batch.write_text("".join(f"zh\t:options={OPTIONS}\t" + "\t".join(c.actions) + "\n"
                                 for c in cases), encoding="utf8")
        with subprocess.Popen([executable, pack, "--batch", batch], stdout=subprocess.PIPE,
                              encoding="utf8") as process:
            results = capture(cases, Lines(process.stdout))
            if process.wait():
                raise RuntimeError("replay failed")
            return results


def summarize(cases, results, baseline=None):
    groups = defaultdict(list)
    for case in cases:
        groups[case.group].append(results[case.name])
    summary = {}
    for group, rows in groups.items():
        stats = dict(count=len(rows), steps=sum(r["steps"] for r in rows),
                     prefix_losses=sum(r["losses"] for r in rows),
                     prefix_checks=sum(r["opportunities"] for r in rows))
        for k in (1, 5, 20):
            stats[f"top{k}"] = sum(0 < r["rank"] <= k for r in rows)
            if baseline is not None:
                pairs = [(baseline[c.name]["rank"], results[c.name]["rank"])
                         for c in cases if c.group == group]
                stats[f"gain{k}"] = sum(not (0 < a <= k) and 0 < b <= k for a, b in pairs)
                stats[f"loss{k}"] = sum(0 < a <= k and not (0 < b <= k) for a, b in pairs)
        summary[group] = stats
    return summary


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("replay", type=Path)
    parser.add_argument("pack", type=Path)
    parser.add_argument("--split", choices=["dev", "holdout"], default="dev")
    parser.add_argument("--baseline", type=Path)
    parser.add_argument("--output", type=Path, required=True)
    args = parser.parse_args()
    cases = list(trials(args.split))
    metadata = dict(split=args.split, options=OPTIONS,
                    dictionary=hashlib.sha256(args.pack.read_bytes()).hexdigest(),
                    corpus=hashlib.sha256(CORPUS.read_bytes()).hexdigest())
    before = None
    if args.baseline:
        data = json.loads(args.baseline.read_text())
        before = data["results"]
        if data["metadata"] != metadata or set(before) != {c.name for c in cases}:
            parser.error("baseline must use the same dictionary, split, options and cases")
    results = replay(args.replay.resolve(), args.pack, cases)
    report = summarize(cases, results, before)
    args.output.write_text(json.dumps(dict(metadata=metadata, summary=report, results=results),
                                     sort_keys=True, indent=2) + "\n")
    print(json.dumps(report, indent=2))


if __name__ == "__main__":
    main()
