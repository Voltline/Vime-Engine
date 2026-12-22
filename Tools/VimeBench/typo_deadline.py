"""Separate a late correction from a persistent rank loss in the M9 transfer set."""
import json
import os
from pathlib import Path
import subprocess
import sys

from analyze import load, save

source = Path(__file__).with_name("transfer.txt")
root = Path(sys.argv[1]).resolve()
variants = ("V1", "V7")


def replay():
    env = dict(os.environ, BENCH_LAYOUT="typo", BENCH_KEY_MS="40")
    env.pop("BENCH_REVERSE", None)
    for name in ("typo", "deadline", "settled"):
        (root / name).mkdir()
    word, = (line for line in source.read_text().splitlines() if line.startswith("练习 lian xi "))
    item = root / "deadline/item.txt"
    item.write_text((word + "\n") * 10)

    def run(name, variant, cases, ms, **extra):
        with (root / name / f"{variant}.jsonl").open("ab") as out:
            subprocess.run([root / "replay", variant, cases], stdout=out, check=True,
                           env=dict(env, BENCH_FINAL_MS=str(ms), **extra))

    for variant in reversed(variants):
        run("typo", variant, source, 150, BENCH_REVERSE="1")
    for variant in ("V1", "V7", "V7", "V1"):
        run("deadline", variant, item, 450)
    for variant in variants:
        run("settled", variant, source, 450)


def summarize():
    records = []
    for variant in variants:
        def add(group, rows, ms):
            visible = [next((f["ids"] for f in reversed(r["keys"][-1]) if f["ms"] <= ms), [])
                       for r in rows]
            records.append(dict(variant=variant, group=group, ms=ms, n=len(visible),
                                top1=sum(ids[:1] == [0] for ids in visible),
                                top5=sum(0 in ids[:5] for ids in visible)))

        for name, ms in (("typo", 150), ("settled", 450)):
            data = load(root / name / f"{variant}.jsonl", variant, 48, ("typo",))
            add("typo-reverse" if name == "typo" else name, data.values(), ms)
        lines = (root / "deadline" / f"{variant}.jsonl").read_text().splitlines()
        if len(lines) != 40:
            raise ValueError("Expected two runs of 10 words with two prompts")
        for context in (0, 1):
            rows = [r for r in map(json.loads, lines) if r["context"] == context]
            if len(rows) != 20 or any(r["variant"] != variant or r["layout"] != "typo" for r in rows):
                raise ValueError("Incomplete or mixed repeat traces")
            for ms in (150, 450):
                add(f"repeat-{context}", rows, ms)
    save(root / "temporal-typo.csv", records)


if __name__ == "__main__":
    if "--analyze-only" not in sys.argv:
        replay()
    summarize()
