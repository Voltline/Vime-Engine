"""Summarize numeric replay frames. Rank zero denotes a missing target."""
from pathlib import Path
import math
import re
from statistics import median


def load(name):
    return [
        (tag, *map(float, values))
        for tag, *values in (line.split("\t") for line in Path(name + ".tsv").read_text().splitlines())
    ]


def hits(rows, col):
    return tuple(sum(0 < row[col] <= n for row in rows) for n in (1, 5))


pool = load("pool")
assert [r[1] for r in pool] == list(range(40))
print("整句命中（首选，前五）  原池  扩池  V6  扩池再重排  宽补充  限三条  原八条  五加三")
for group in (pool[:20], pool[20:], pool):
    print(len(group), [hits(group, i) for i in (2, 3, 4, 5, 6, 10, 11, 12)])
    for i in (6, 10, 11, 12):
        print("首选得失", i, sum(r[4] != 1 and r[i] == 1 for r in group),
              sum(r[4] == 1 and r[i] != 1 for r in group))

learning = load("learning")
for tag in ("cut", "word"):
    for accepted in (0, 1):
        rows = [r for r in learning if r[0] == tag and r[2] == accepted]
        assert len(rows) == (6 if tag == "cut" else 8)
        print(tag, accepted, "初始 即时 重载 精确记忆 不同后文前 后",
              [hits(rows, i) for i in range(3, 9)],
              "跨句首选变化", int(sum(r[9] for r in rows)),
              "原第二位后移", sum(r[10] > 2 for r in rows))
for tag in ("native", "preference", "length"):
    rows = [r for r in learning if r[0] == tag and (tag == "length" or r[1] >= 6)]
    print(tag, len(rows), hits(rows, 2), hits(rows, 3))
for accepted in (0, 1):
    rows = [r for r in learning if r[0] == "context" and r[2] == accepted]
    print("V6 学习", accepted, "原句和不同后文各按默认、限三条、宽补充",
          [hits(rows, i) for i in range(3, 9)])

mobile = load("mobile")
for low in (0, 20):
    rows = [r for r in mobile if low <= r[1] < low + 20]
    ends = [r for r in rows if r[3]]
    assert len(ends) == 20
    for group in (rows, ends):
        print("正常" if not low else "变体", len(group), "关纠错 默认 关预测",
              [hits(group, i) for i in range(4, 7)],
              "纠错和预测开关引起的首选变化", [int(sum(r[i] for r in group)) for i in (7, 8)])

motion = load("motion")
for variant in range(5):
    seq = [r for r in motion if r[3] == variant]
    final = list({r[1]: r for r in seq}.values())
    assert len(final) == 40
    print("逐键", variant, len(seq), "保留 跨两位 模型换首选 前缀中断",
          [int(sum(r[i] for r in seq)) for i in range(4, 8)], "末帧", hits(final, 8))

print("计时 低于60ms 峰值RSS(MiB) 转换、模型、总耗时各列中位数与P95(ms) 按时回退估算")
for filename in sorted(Path(".").glob("cost*.tsv")):
    rows = load(filename.stem)
    assert len(rows) == 120
    log = filename.with_suffix(".log").read_text()
    peak = re.search(r"(\d+)\s+maximum resident", log)
    times = [tuple(round(v, 3) for v in (median(t), sorted(t)[math.ceil(.95 * len(t)) - 1]))
             for t in zip(*[r[2:5] for r in rows])]
    projected = [(r[5] if r[4] < 60 else pool[int(r[1])][2],) for r in rows]
    print(filename.stem, sum(r[4] < 60 for r in rows),
          round(int(peak[1]) / 2**20, 2) if peak else None, times, hits(projected, 0))
