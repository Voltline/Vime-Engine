"""Grouped Mandarin, Cantonese, shape input and Japanese candidate checks."""
import argparse
from collections import defaultdict
import hashlib
import json
from pathlib import Path
import subprocess
from tempfile import TemporaryDirectory

from compare import HERE, parse_frames, score
from matrix import prepare, read


def corpus():
    samples = {}
    for line in (HERE / "quality.tsv").read_text(encoding="utf8").splitlines():
        layout, size, keys, surfaces = line.split("\t")
        name = layout + "-" + keys
        if name in samples or not keys or size not in ("short", "long") or not all(surfaces.split("|")):
            raise ValueError(line)
        samples[name] = dict(id=name, layout=layout, group=size, actions=list(keys), accept=surfaces.split("|"))
    return list(samples.values())


def compact(cases, frames):
    if set(frames) != {case["id"] for case in cases}:
        raise ValueError("legacy capture does not cover the corpus")
    results = {}
    for case in cases:
        name = case["id"]
        if score(case, frames[name]) is None:
            raise ValueError("incomplete reference " + name)
        # A four-key Wubi code can commit before the last frame. Compare
        # what would reach the document if the user chose each candidate.
        committed = ""
        for frame in frames[name]:
            for edit in frame["edits"]:
                if edit == ":delete":
                    committed = committed[:-1]
                elif edit == ":return":
                    raise ValueError("unexpected newline " + name)
                else:
                    committed += edit
        last = frames[name][-1]
        results[name] = [committed + word for word in last["candidates"][:5]]
        if committed and not last["preedit"] and not results[name]:
            results[name] = [committed]
    return results


def metrics(ranks):
    return dict(top1=ranks.count(1), top5=sum(r > 0 for r in ranks),
                mrr5=round(sum(1/r for r in ranks if r) / len(ranks), 4))


def summarize(cases, reference, current):
    ids = {c["id"] for c in cases}
    if set(reference) != ids or set(current) != ids:
        raise ValueError("case and capture IDs differ")
    groups = defaultdict(list)
    changes, misses = {}, {}
    for case in cases:
        name = case["id"]
        def rank(items):
            return next((i for i, text in enumerate(items[:5], 1) if text in case["accept"]), 0)
        old, new = rank(reference[name]), rank(current[name])
        groups[case["layout"] + "/" + case["group"]].append((old, new))
        if (new or 6) > (old or 6):
            changes[name] = dict(before=old, after=new)
        if new != 1:
            misses[name] = dict(target=case["accept"], top=current[name][:5], previous_rank=old, rank=new)
    report = {}
    for group, pairs in sorted(groups.items()):
        before, after = map(metrics, map(list, zip(*pairs)))
        report[group] = dict(count=len(pairs), legacy=before, native=after)
    regression = [k for k, v in report.items() if any(v["native"][m] < v["legacy"][m] for m in ("top1", "top5"))]
    return dict(groups=report, regressed_groups=regression, rank_drops=changes, review=misses)


def main():
    p = argparse.ArgumentParser(description=__doc__)
    commands = p.add_mutually_exclusive_group(required=True)
    commands.add_argument("--cases", action="store_true")
    commands.add_argument("--combined", action="store_true", help="include the original matrix cases")
    commands.add_argument("--compact", type=Path)
    commands.add_argument("--native", type=Path, nargs=2, metavar=("REPLAY", "DICTIONARY"))
    p.add_argument("--check", action="store_true", help="fail if any group loses top-one or top-five hits")
    args = p.parse_args()
    cases = corpus()
    if args.combined:
        original = json.loads((HERE / "cases.json").read_text())
        cases = original + [dict(c, id="expanded-" + c["id"]) for c in cases]
    if args.cases or args.combined:
        print(json.dumps(cases, ensure_ascii=False))
        return
    if args.compact:
        captured = compact(cases, json.loads(args.compact.read_text()))
        print(json.dumps(captured, ensure_ascii=False, sort_keys=True, indent=1))
        return
    baseline = json.loads((HERE / "quality-reference.json").read_text())
    replay, pack = args.native
    with TemporaryDirectory() as directory:
        steps, trace = (Path(directory) / name for name in ("actions.tsv", "trace.txt"))
        steps.write_text(prepare(cases), encoding="utf8")
        with trace.open("wb") as f:
            subprocess.run([replay, pack, "--batch", steps], check=True, stdout=f, timeout=120)
        states, _, _, _, _ = read(cases, trace, "base")
        current = compact(cases, {c["id"]: parse_frames(states[c["id"]], c) for c in cases})
    report = summarize(cases, baseline, current)
    with pack.open("rb") as f:
        digest = hashlib.sha256()
        for chunk in iter(lambda: f.read(1 << 20), b""):
            digest.update(chunk)
    report.update(cases=len(cases), steps=sum(len(c["actions"]) for c in cases), sha256=digest.hexdigest())
    print(json.dumps(report, ensure_ascii=False, indent=2))
    if args.check and report["regressed_groups"]:
        raise SystemExit(1)


if __name__ == "__main__":
    main()
