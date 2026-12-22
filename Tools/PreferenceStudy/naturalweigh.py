"""The policies on natural contexts: Tatoeba sentences replayed by Study.swift.

Usage: python3 naturalweigh.py <study.sh output dir, with natural-*.ndjson and counts.tsv> [--markdown out.md]

Every occurrence of a study word in Tatoeba's Chinese sentences (natural.py,
at most 30 per word) is typed with the text before it in its sentence as
context, on the frozen menu learned on either word. Nothing here is
written for the study, so how often context settles the meaning is
measured rather than assumed.

Taps per use follow weigh.py's alternation model with the words' Tatoeba
counts as the user's mix: Rime leads with the last commit, which is each
word with its share; the wanted word is drawn the same way, with its
context drawn from that word's natural contexts.
"""
from collections import defaultdict
import json
import random
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).parent))
import study  # noqa: E402
import weigh  # noqa: E402
from weigh import POLICIES, HARMS, cost, protects  # noqa: E402

BOOT = 5000


def load(directory):
    history = defaultdict(dict)
    rows = []
    for path in sorted(Path(directory).glob("natural-*.ndjson")):
        for line in path.read_text(encoding="utf8").splitlines():
            row = json.loads(line)
            key = (row["split"], row["keys"], row["side"], row["profile"])
            if row["kind"] == "history":
                history[key][row["step"]] = row
            elif row["kind"] == "natural":
                rows.append(row)
    cases = defaultdict(list)       # (keys, profile, learned word, wanted word) -> cases
    for row in rows:
        key = (row["split"], row["keys"], row["side"], row["profile"])
        target = 0 if row["wanted"] == row["word"] else 1
        case = study.Case(row, [history[key][i] for i in range(4)], "natural", target)
        cases[row["keys"], row["profile"], row["word"], row["wanted"]].append(case)
    counts = {}
    for line in (Path(directory) / "counts.tsv").read_text(encoding="utf8").splitlines():
        keys, word, n = line.split("\t")
        counts[keys, word] = int(n)
    return cases, counts


COST = {}


def cached(case, policy):
    key = (id(case), policy)
    if key not in COST:
        COST[key] = cost(case, policy)
    return COST[key]


def top_code(case, policy):
    return case.base if policy == "现状" or case.keep_base(protects(case, policy)) else case.open


class Reading:
    def __init__(self, keys, words, cases, counts):
        self.keys, self.words = keys, words
        self.cases = cases
        total = sum(counts[keys, w] for w in words)
        self.share = {w: counts[keys, w] / total for w in words}
        self.uses = total
        self.split = next(c.row["split"] for v in cases.values() for c in v)

    def delta(self, profile, policy, harm, learned, wanted):
        cases = self.cases.get((profile, learned, wanted), [])
        if not cases:
            return 0.0
        total = 0.0
        for c in cases:
            d = cached(c, policy) - cached(c, "现状")
            total += d * harm if d > 0 and wanted == learned else d
        return total / len(cases)

    def taps(self, profile, policy, harm=1.0):
        """Extra taps per use relative to the status quo."""
        return sum(self.share[a] * self.share[b] * self.delta(profile, policy, harm, a, b)
                   for a in self.words for b in self.words)

    def status(self, profile):
        out = 0.0
        for a in self.words:
            for b in self.words:
                cases = self.cases.get((profile, a, b), [])
                if cases:
                    out += self.share[a] * self.share[b] * sum(cached(c, "现状") for c in cases) / len(cases)
        return out


def interval(readings, value):
    values = [value(r) for r in readings]   # once: each value replays many cases
    rng = random.Random(1729)
    point = sum(values) / len(values)
    stats = []
    for _ in range(BOOT):
        pick = rng.choices(values, k=len(values))
        stats.append(sum(pick) / len(pick))
    stats.sort()
    return point, stats[int(.025 * BOOT)], stats[int(.975 * BOOT) - 1]


def main():
    cases, counts = load(sys.argv[1])
    by_keys = defaultdict(dict)
    words = defaultdict(set)
    for (keys, profile, learned, wanted), v in cases.items():
        by_keys[keys][profile, learned, wanted] = v
        words[keys].add(learned)
    readings = [Reading(k, sorted(words[k]), v, counts) for k, v in sorted(by_keys.items())]
    out = ["# 自然语境（Tatoeba）下的学习词策略（由 naturalweigh.py 生成）\n",
           "语境取自 Tatoeba（https://tatoeba.org ，CC BY 2.0 FR）的中文句子，样例后附句子编号。\n"]
    n = sum(len(v) for v in cases.values()) // 4
    both = sum(all(r.share[w] > 0 for w in r.words) for r in readings)
    out.append(f"{len(readings)} 个读音、{n} 个自然语境（每个语境在两种历史、两份冻结菜单上各回放一次）；"
               f"两词在 Tatoeba 都出现的读音 {both} 个。\n")

    out.append("## 首选对错\n")
    out.append("“保留”：想要的就是学过的词；“换义”：想要另一个词。数字为首选是想要的词的比例。\n")
    out.append("| 历史 | 场景 | n | " + " | ".join(POLICIES) + " |")
    out.append("|---|---|---:|" + "---:|" * len(POLICIES))
    for profile, name in ((0, "局部"), (1, "全局")):
        for kind in ("保留", "换义"):
            pool = [c for (keys, p, a, b), v in cases.items() if p == profile and (a == b) == (kind == "保留") for c in v]
            cells = [f"{100 * sum(top_code(c, pol) == c.target for c in pool) / len(pool):.1f}%" for pol in POLICIES]
            out.append(f"| {name} | {kind} | {len(pool)} | " + " | ".join(cells) + " |")

    out.append("\n## 每 100 次使用相对现状多点的次数（负数为省）\n")
    out.append("按读音等权（每个读音代表一位用户的用词比例），区间为按读音的自助法 95%。\n")
    out.append("| 历史 | 策略 | 误伤 ×1 | 误伤 ×1.5 | 误伤 ×2 |")
    out.append("|---|---|---|---|---|")
    for profile, name in ((0, "局部"), (1, "全局")):
        status = sum(r.status(profile) for r in readings) / len(readings)
        out.append(f"| {name} | 现状本身的点击 | {100 * status:.2f} | | |")
        for policy in POLICIES[1:]:
            cells = []
            for harm in HARMS:
                p, lo, hi = interval(readings, lambda r: 100 * r.taps(profile, policy, harm))
                cells.append(f"{p:+.2f} [{lo:+.2f}, {hi:+.2f}]")
            out.append(f"| {name} | {policy} | " + " | ".join(cells) + " |")

    weigh.load_weights(sys.argv[1])
    users = weigh.load(sys.argv[1])
    out.append("\n## 加上语境说不清的使用\n")
    out.append("Tatoeba 里没有给相册取名这类个人用途。把上表当作语境清楚的部分，再按比例 r 混入前面的命名类场景"
               "（weigh.py 的“语境不明”部分，k = 1），净效果转亏时的 r：\n")
    out.append("| 历史 | 策略 | 误伤 ×1 | 误伤 ×1.5 | 误伤 ×2 |")
    out.append("|---|---|---:|---:|---:|")
    for profile, name in ((0, "局部"), (1, "全局")):
        for policy in POLICIES[1:]:
            cells = []
            for harm in HARMS:
                a = sum(r.taps(profile, policy, harm) for r in readings) / len(readings)
                b = sum(u.parts(profile, policy, 1, harm)[1] for u in users) / len(users)
                cells.append("1（总省）" if b <= 0 else f"{a / (a - b):.2f}")
            out.append(f"| {name} | {policy} | " + " | ".join(cells) + " |")

    out.append("\n## 只看两词都常见的读音（较少用的词份额 ≥ 10%，误伤 ×1.5）\n")
    mixed = [r for r in readings if min(r.share.values()) >= .1]
    out.append(f"{len(mixed)} 个读音：{'、'.join('/'.join(r.words) for r in mixed)}。\n")
    out.append("| 历史 | " + " | ".join(POLICIES[1:]) + " |")
    out.append("|---|" + "---|" * (len(POLICIES) - 1))
    for profile, name in ((0, "局部"), (1, "全局")):
        cells = []
        for policy in POLICIES[1:]:
            p, lo, hi = interval(mixed, lambda r: 100 * r.taps(profile, policy, 1.5))
            cells.append(f"{p:+.2f} [{lo:+.2f}, {hi:+.2f}]")
        out.append(f"| {name} | " + " | ".join(cells) + " |")

    out.append("\n## 按集合拆分（局部，误伤 ×1.5）\n")
    out.append("| 集合 | n | " + " | ".join(POLICIES[1:]) + " |")
    out.append("|---|---:|" + "---|" * (len(POLICIES) - 1))
    for split in ("dev", "test", "fresh"):
        subset = [r for r in readings if r.split == split]
        cells = []
        for policy in POLICIES[1:]:
            p, lo, hi = interval(subset, lambda r: 100 * r.taps(0, policy, 1.5))
            cells.append(f"{p:+.2f} [{lo:+.2f}, {hi:+.2f}]")
        out.append(f"| {split} | {len(subset)} | " + " | ".join(cells) + " |")

    out.append("\n## 样例（局部历史）\n")
    for policy in ("保守组", "直接放开"):
        harmed = [c for (keys, p, a, b), v in cases.items() if p == 0 and a == b for c in v
                  if c.base == 0 and top_code(c, policy) != 0]
        saved = [c for (keys, p, a, b), v in cases.items() if p == 0 and a != b for c in v
                 if c.base != 1 and top_code(c, policy) == 1]
        rng = random.Random(7)
        out.append(f"\n{policy}：误伤 {len(harmed)} 例，挽回 {len(saved)} 例。\n")
        for label, pool in (("误伤", harmed), ("挽回", saved)):
            for c in rng.sample(pool, min(4, len(pool))):
                r = c.row
                want = r["word"] if c.target == 0 else r["other"]
                shown = r["openTop"] if top_code(c, policy) == c.open else r["baseTop"]
                out.append(f"- {label}：“{r['before']}▯” 想要 {want}，学过 {r['word']}，首选 {shown}（#{r['sentence']}）")

    text = "\n".join(out) + "\n"
    if "--markdown" in sys.argv:
        Path(sys.argv[sys.argv.index("--markdown") + 1]).write_text(text, encoding="utf8")
    print(text)


if __name__ == "__main__":
    main()
