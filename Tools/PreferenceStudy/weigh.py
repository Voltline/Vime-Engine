"""Weigh the frozen-menu results by public frequency, in taps per use.

Usage: python3 weigh.py <dir with Study.swift output and weights.tsv> [--markdown out.md]

Alternation model. For a reading with words A and B, a user whose habit is
A wants B on each use with probability p = f_B / (f_B + k * f_A), where f
is the compiled pinyin table's phrase weight (Weights.cpp) and k how much
more than the public the user prefers A. Rime learns every commit, so the
status quo leads with whatever was committed last: it costs taps only when
the wanted word differs from the last one. The last commit is A with
probability 1 - p and B with p (independent uses).

A policy's cost for each (last, wanted) pair comes from the frozen menu
learned on `last` (the direction whose learned word is `last`):
  wanted = last, clear context -> that direction's 原词合理 case
  wanted != last              -> that direction's 普通换义 (or 全局偏好后换义) case
  wanted = last, unclear      -> its naming cases, a share r of all uses
Extra taps the policy causes for a wanted-equals-last word are weighted by
`harm`. Taps: 0 first, 1 among the next four, 2 further or absent.
Nothing is tuned; k, r and harm are swept.
"""
from collections import defaultdict
import math
import random
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).parent))
import study  # noqa: E402

POLICIES = study.POLICIES
THRESHOLD = 0.75          # the dev-selected embedding threshold from study.py
K_GRID = [1, 5, 20, 50]
HARMS = [1.0, 1.5, 2.0]
BOOT = 5000
VISIBLE = 4


def taps(place):
    if place == 0:
        return 0
    return 1 if 0 < place <= VISIBLE else 2


def protects(case, policy):
    if policy == "现状":
        return True
    if policy == "直接放开":
        return False
    if policy == "保守组":
        return case.local() or case.gap <= (4 if case.diverse() else 2)
    if policy == "R-二元组":
        return case.pinned("bigram", 0)
    return case.pinned("embed", THRESHOLD)


def cost(case, policy):
    shown = case.row["basePlace"] if case.keep_base(protects(case, policy)) else case.row["openPlace"]
    return taps(shown[case.target])


WEIGHTS = {}


def load_weights(directory):
    rows = [line.split("\t") for line in (Path(directory) / "weights.tsv").read_text(encoding="utf8").splitlines()]
    floor = min(float(w) for _, _, w in rows if w != "nan")
    missing = []
    for keys, word, weight in rows:
        WEIGHTS[keys, word] = floor if weight == "nan" else float(weight)
        if weight == "nan":
            missing.append(word)
    return missing


class Direction:
    """One frozen menu: `word` learned four times."""

    def __init__(self, by_profile):
        row = by_profile[0][0]
        self.split, self.keys, self.word, self.other = row["split"], row["keys"], row["word"], row["other"]
        self.group = (self.split, self.keys)
        self.cases = {}
        for profile, steps in by_profile.items():
            history = [steps[i] for i in range(4)]
            make = lambda step, target: study.Case(steps[step], history, str(step), target)
            self.cases[profile] = dict(same=make(4, 0), switch=make(5, 1),
                                       unclear=[make(s, 0) for s in ([6, 8] if profile == 0 else [6, 7, 8])])

    def delta(self, profile, policy, kind, harm):
        def one(case):
            d = cost(case, policy) - cost(case, "现状")
            return d * harm if d > 0 and case.target == 0 else d
        cases = self.cases[profile][kind]
        return sum(map(one, cases)) / len(cases) if isinstance(cases, list) else one(cases)

    def status(self, profile, kind):
        return cost(self.cases[profile][kind], "现状")


class User:
    """A user whose habit is `habit.word`; `partner` is the menu learned on the other word."""

    def __init__(self, habit, partner):
        self.habit, self.partner = habit, partner
        self.group = habit.group
        self.split = habit.split
        self.public = 1 / (1 + math.exp(WEIGHTS[habit.keys, habit.word] - WEIGHTS[habit.keys, habit.other]))

    def p(self, k):
        return self.public / (self.public + k * (1 - self.public))

    def parts(self, profile, policy, k, harm):
        """Extra taps per use relative to the status quo: (clear contexts, unclear contexts)."""
        p = self.p(k)
        a, b = self.habit, self.partner
        clear = ((1 - p) * ((1 - p) * a.delta(profile, policy, "same", harm) + p * a.delta(profile, policy, "switch", harm))
                 + p * ((1 - p) * b.delta(profile, policy, "switch", harm) + p * b.delta(profile, policy, "same", harm)))
        unclear = (1 - p) * a.delta(profile, policy, "unclear", harm) + p * b.delta(profile, policy, "unclear", harm)
        return clear, unclear

    def net(self, profile, policy, k, harm, r):
        clear, unclear = self.parts(profile, policy, k, harm)
        return (1 - r) * clear + r * unclear

    def status_taps(self, profile, k):
        """The status quo's own taps per use in clear contexts: each alternation costs a switch."""
        p = self.p(k)
        return (1 - p) * p * self.habit.status(profile, "switch") + p * (1 - p) * self.partner.status(profile, "switch")


def load(directory):
    steps = defaultdict(lambda: defaultdict(dict))
    for row in study.load(directory):
        if row["kind"] == "menu":
            steps[row["split"], row["keys"], row["side"]][row["profile"]][row["step"]] = row
    directions = {key: Direction(by_profile) for key, by_profile in steps.items()}
    return [User(d, directions[split, keys, 1 - side]) for (split, keys, side), d in directions.items()]


def interval(users, value):
    groups = defaultdict(list)
    for u in users:
        groups[u.group].append(value(u))
    keys = sorted(groups)
    rng = random.Random(1729)
    point = sum(sum(v) for v in groups.values()) / len(users)
    stats = []
    for _ in range(BOOT):
        pick = rng.choices(keys, k=len(keys))
        stats.append(sum(sum(groups[k]) for k in pick) / sum(len(groups[k]) for k in pick))
    stats.sort()
    return point, stats[int(.025 * BOOT)], stats[int(.975 * BOOT) - 1]


def break_even_r(users, profile, policy, harm, k):
    a = sum(u.parts(profile, policy, k, harm)[0] for u in users)
    b = sum(u.parts(profile, policy, k, harm)[1] for u in users)
    if a >= 0:
        return "0（不省）"
    if b <= 0:
        return "1（总省）"
    return f"{a / (a - b):.2f}"


def break_even_k(users, profile, policy, harm, r, low=1.0, high=1000.0):
    net = lambda k: sum(u.net(profile, policy, k, harm, r) for u in users)
    if net(low) >= 0:
        return "k=1 已不省"
    if net(high) < 0:
        return "> 1000"
    for _ in range(60):
        mid = (low * high) ** .5
        low, high = (mid, high) if net(mid) < 0 else (low, mid)
    return f"{high:.0f}"


def main():
    missing = load_weights(sys.argv[1])
    users = load(sys.argv[1])
    out = ["# 公共词频加权与点击代价（由 weigh.py 生成）\n"]
    if missing:
        out.append(f"不在主词表、按最低权重计：{'、'.join(missing)}。\n")

    ps = sorted(u.public for u in users)
    out.append("## 公共先验\n")
    out.append(f"{len(users)} 个学习方向（每个方向看作习惯用学习词的用户）。另一词的公共份额 p："
               f"中位 {ps[len(ps) // 2]:.3f}；p > 0.5（习惯用的是较少用的词）{sum(p > .5 for p in ps)} 个；"
               f"p < 0.05 有 {sum(p < .05 for p in ps)} 个。\n")

    out.append("## 想要的词排在第几位\n")
    out.append("| 位置 | 现状·换义时另一词 | 放开·保留场景时学习词 |")
    out.append("|---|---:|---:|")
    switch, keep = defaultdict(int), defaultdict(int)
    for u in users:
        for cases in u.habit.cases.values():
            switch[cases["switch"].row["basePlace"][1]] += 1
            for c in [cases["same"]] + cases["unclear"]:
                keep[c.row["openPlace"][0]] += 1
    for place in sorted(set(switch) | set(keep), key=lambda x: (x < 0, x)):
        out.append(f"| {'不在菜单' if place < 0 else f'第 {place + 1} 位'} | {switch[place]} | {keep[place]} |")

    out.append("\n## 现状本身的代价\n")
    out.append("现状每换一次词义多点一次。语境清楚时，每 100 次使用现状要多点的次数（k = " +
               " / ".join(map(str, K_GRID)) + "）：")
    for profile, name in ((0, "局部"), (1, "全局")):
        cells = [f"{100 * sum(u.status_taps(profile, k) for u in users) / len(users):.1f}" for k in K_GRID]
        out.append(f"- {name}：" + " / ".join(cells))

    out.append("\n## 盈亏平衡：语境不明的使用占多少时转亏\n")
    out.append("r 是语境不足以判别、用户要上次那个词的使用所占比例（用命名类场景代表）。表中为净效果由省转亏时的 r，越大越稳。\n")
    for profile, title in ((0, "局部命名用户"), (1, "全局用户")):
        out.append(f"\n### {title}\n")
        out.append("| 策略 | k | 误伤 ×1 | 误伤 ×1.5 | 误伤 ×2 |")
        out.append("|---|---:|---:|---:|---:|")
        for policy in POLICIES[1:]:
            for k in K_GRID:
                out.append(f"| {policy} | {k} | " + " | ".join(
                    break_even_r(users, profile, policy, harm, k) for harm in HARMS) + " |")

    out.append("\n## 盈亏平衡的 k（误伤 ×1.5）\n")
    out.append("| 用户 | 策略 | r = 0 | r = 0.1 | r = 0.25 |")
    out.append("|---|---|---:|---:|---:|")
    for profile, name in ((0, "局部"), (1, "全局")):
        for policy in POLICIES[1:]:
            out.append(f"| {name} | {policy} | " + " | ".join(
                break_even_k(users, profile, policy, 1.5, r) for r in (0, .1, .25)) + " |")

    out.append("\n## 净效果与区间（每 100 次使用相对现状多点的次数，负数为省；误伤 ×1.5，r = 0.1）\n")
    out.append("| 用户 | 策略 | " + " | ".join(f"k = {k}" for k in K_GRID) + " |")
    out.append("|---|---|" + "---|" * len(K_GRID))
    for profile, name in ((0, "局部"), (1, "全局")):
        for policy in POLICIES[1:]:
            cells = []
            for k in K_GRID:
                point, low, high = interval(users, lambda u: 100 * u.net(profile, policy, k, 1.5, .1))
                cells.append(f"{point:+.2f} [{low:+.2f}, {high:+.2f}]")
            out.append(f"| {name} | {policy} | " + " | ".join(cells) + " |")

    out.append("\n## 按集合拆分（局部，k = 1，误伤 ×1.5，r = 0.1）\n")
    out.append("| 集合 | n | " + " | ".join(POLICIES[1:]) + " |")
    out.append("|---|---:|" + "---|" * (len(POLICIES) - 1))
    for split in ("dev", "test", "fresh"):
        subset = [u for u in users if u.split == split]
        cells = []
        for policy in POLICIES[1:]:
            point, low, high = interval(subset, lambda u: 100 * u.net(0, policy, 1, 1.5, .1))
            cells.append(f"{point:+.2f} [{low:+.2f}, {high:+.2f}]")
        out.append(f"| {split} | {len(subset)} | " + " | ".join(cells) + " |")

    text = "\n".join(out) + "\n"
    if "--markdown" in sys.argv:
        Path(sys.argv[sys.argv.index("--markdown") + 1]).write_text(text, encoding="utf8")
    print(text)


if __name__ == "__main__":
    main()
