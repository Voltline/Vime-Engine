"""Policies for learned words across contexts, decided offline from Study.swift rows.

Usage: python3 study.py <dir with old-0/1.jsonl and fresh-0/1.jsonl> [--markdown out.md]

Stage 1 tunes the one free parameter (the embedding similarity threshold)
on the development readings only, by a rule fixed before any held-out
number is printed. Stage 2 runs the held-out and fresh readings once.
"""
from collections import defaultdict
import itertools
import json
import math
import random
import sys
from pathlib import Path

LOW = math.log(1e-4)        # R: a word the model gives under 1e-4 pins after one choice
BOOT = 5000
MARGIN = -5.0               # non-inferiority margin, percentage points
EMBED_GRID = [0.30, 0.40, 0.50, 0.60, 0.70, 0.75, 0.80, 0.85, 0.90, 0.95]

SCENARIOS = [  # (profile, step, label, target): target 0 = learned word, 1 = the other word
    (0, 4, "原词合理", 0), (0, 5, "普通换义", 1), (0, 6, "相似命名", 0), (0, 8, "命名改述", 0),
    (0, 9, "空前文", 0), (1, 5, "全局偏好后换义", 1), (1, 7, "全局偏好延续", 0),
]
KEEP = [s[2] for s in SCENARIOS if s[3] == 0]
SWITCH = [s[2] for s in SCENARIOS if s[3] == 1]


def load(directory):
    rows = []
    for path in sorted(Path(directory).glob("*.jsonl")):
        for line in path.read_text(encoding="utf8").splitlines():
            row = json.loads(line)
            if row["kind"] == "skip":
                raise SystemExit(f"skipped direction {row['keys']} {row['side']}")
            rows.append(row)
    return rows


def code(row, text):
    return 0 if text == row["word"] else 1 if text == row["other"] else 2


def grams(text):
    return set(zip(text, text[1:]))


def bigram_similar(a, b):
    a, b = grams(a), grams(b)
    return bool(a and b) and len(a & b) >= .5 * math.sqrt(len(a) * len(b))


def gap(row):
    if "sWin" not in row:
        return 0.0
    return (row["sWin"] - row["sWord"]) - (row["bWin"] - row["bWord"])


class Case:
    """One test context on one frozen menu, with the four learning commits before it."""

    def __init__(self, row, history, label, target):
        self.row, self.label, self.target = row, label, target
        self.group = (row["split"], row["keys"])
        self.base = code(row, row["baseTop"])
        self.open = code(row, row["openTop"])
        self.lead = row["lead"]
        self.query = row["before"]
        self.gap = gap(row)
        # History: every commit chose the learned word (0).
        self.history = [dict(word=0, before=h["before"], disagree=code(h, h["openTop"]) != 0,
                             logp=h.get("sWord", 0.0), embed=row["embed"][i]) for i, h in enumerate(history)]

    def similar(self, h, sim, threshold):
        if sim == "bigram":
            return bigram_similar(self.query, h["before"])
        return bool(self.query) and h["embed"] >= threshold

    def local(self, sim="bigram", threshold=0.0):
        match = [h for h in self.history[-4:] if self.similar(h, sim, threshold)]
        return len(match) >= 2 and all(h["word"] == 0 for h in match[-2:]) and any(h["disagree"] for h in match[-2:])

    def diverse(self):
        recent = self.history[-4:]
        return (len(recent) == 4 and all(h["word"] == 0 and h["before"] for h in recent)
                and any(h["disagree"] for h in recent)
                and not any(bigram_similar(a["before"], b["before"]) for a, b in itertools.combinations(recent, 2)))

    def pinned(self, sim, threshold):
        """R: the latest similar commits agree on one word, against the model or improbable to it."""
        match = [h for h in self.history[-4:] if self.similar(h, sim, threshold)]
        if not match or match[-1]["word"] != 0:
            return False
        if match[-1]["logp"] < LOW:
            return True
        return len(match) >= 2 and match[-2]["word"] == 0 and (match[-1]["disagree"] or match[-2]["disagree"])

    def keep_base(self, protect):
        return not self.lead or not self.query or protect

    def choose(self, policy, threshold=0.0):
        if policy == "现状":
            return self.base
        if policy == "直接放开":
            return self.open
        if policy == "保守组":
            protect = self.local() or self.gap <= (4 if self.diverse() else 2)
        elif policy == "R-二元组":
            protect = self.pinned("bigram", 0)
        elif policy == "R-嵌入":
            protect = self.pinned("embed", threshold)
        else:
            raise ValueError(policy)
        return self.base if self.keep_base(protect) else self.open

    def correct(self, policy, threshold=0.0):
        return int(self.choose(policy, threshold) == self.target)


POLICIES = ["现状", "直接放开", "保守组", "R-二元组", "R-嵌入"]


def menu_cases(rows):
    steps = defaultdict(dict)
    for row in rows:
        if row["kind"] == "menu":
            steps[row["split"], row["keys"], row["side"], row["profile"]][row["step"]] = row
    cases = defaultdict(list)
    for (split, keys, side, profile), by_step in steps.items():
        assert set(by_step) == set(range(10)), (keys, side, profile)
        history = [by_step[i] for i in range(4)]
        for p, step, label, target in SCENARIOS:
            if p == profile:
                cases[split, label].append(Case(by_step[step], history, label, target))
    return cases


def bootstrap(items, value, seed=1729):
    """Paired bootstrap over readings: percentage-point mean of value(case)."""
    groups = defaultdict(list)
    for item in items:
        groups[item.group].append(value(item))
    keys = sorted(groups)
    rng = random.Random(seed)
    point = 100 * sum(sum(v) for v in groups.values()) / len(items)
    stats = []
    for _ in range(BOOT):
        pick = rng.choices(keys, k=len(keys))
        total = sum(sum(groups[k]) for k in pick)
        count = sum(len(groups[k]) for k in pick)
        stats.append(100 * total / count)
    stats.sort()
    return point, stats[int(.025 * BOOT)], stats[int(.975 * BOOT) - 1]


def table(cases, split, threshold, out):
    out.append(f"\n### {split}\n")
    out.append("| 场景 | n | " + " | ".join(POLICIES) + " |")
    out.append("|---|---:|" + "---:|" * len(POLICIES))
    for _, _, label, _ in SCENARIOS:
        items = cases[split, label]
        out.append(f"| {label} | {len(items)} | " + " | ".join(
            str(sum(c.correct(p, threshold) for c in items)) for p in POLICIES) + " |")


def verdicts(cases, split, threshold, out):
    out.append(f"\n### {split}：配对区间（按读音重抽 {BOOT} 次）\n")
    out.append("原排序本来正确的场景：相对现状的命中率差，95% 区间下界 ≥ −5 个百分点为非劣。")
    out.append("换义场景：在现状答错的样例里救回的比例。\n")
    out.append("| 场景 | 指标 | " + " | ".join(POLICIES[1:]) + " |")
    out.append("|---|---|" + "---|" * (len(POLICIES) - 1))
    passed = {p: True for p in POLICIES[1:]}
    for _, _, label, target in SCENARIOS:
        items = cases[split, label]
        cells = []
        for policy in POLICIES[1:]:
            if target == 0:
                eligible = [c for c in items if c.base == c.target]
                point, low, high = bootstrap(eligible, lambda c: c.correct(policy, threshold) - 1)
                ok = low >= MARGIN
                passed[policy] &= ok
                cells.append(f"{point:+.1f} [{low:+.1f}, {high:+.1f}] {'✓' if ok else '✗'}")
            else:
                eligible = [c for c in items if c.base != c.target]
                point, low, high = bootstrap(eligible, lambda c: c.correct(policy, threshold))
                cells.append(f"{point:.1f}% [{low:.1f}, {high:.1f}]")
        metric = "差（百分点）" if target == 0 else f"救回（n={len([c for c in items if c.base != c.target])}）"
        out.append(f"| {label} | {metric} | " + " | ".join(cells) + " |")
    out.append("\n非劣全部通过：" + "，".join(f"{p} {'是' if v else '否'}" for p, v in passed.items()))
    return passed


def reason(case, policy, threshold):
    """Why a policy gave the wrong first candidate."""
    chosen = case.choose(policy, threshold)
    if not case.lead:
        return "学习词本来不在首位"
    if case.target == 1:
        if not case.row["available"]:
            return "另一词不在开放池"
        if chosen == case.base and case.open == 1:
            if policy == "保守组":
                if case.local():
                    return "局部证据保护了学习词"
                return "上下文分差未过门槛" + ("（全局证据提高门槛）" if case.diverse() else "")
            return "钉选挡住了换义" + ("（低概率一次钉）" if case.history[-1]["logp"] < LOW else "")
        return "放开后模型仍不选另一词"
    if case.label == "原词合理":
        return "语境本身支持学习词，模型仍偏向他词"
    if chosen == case.open:
        if policy == "直接放开":
            return "命名语境下放开后模型让位"
        if policy == "保守组":
            return "命名语境未被相似度认出，且上下文分差超过门槛"
        return "命名语境未被相似度认出，钉选失效"
    return "其他"


def failures(cases, splits, threshold, out):
    out.append("\n## 失败样例\n")
    out.append("“现状正确而策略答错”与“换义未救回”的全部样例，按原因归类。\n")
    for policy in POLICIES[1:]:
        groups = defaultdict(list)
        for split in splits:
            for _, _, label, target in SCENARIOS:
                for c in cases[split, label]:
                    lost = c.base == c.target and not c.correct(policy, threshold)
                    missed = target == 1 and not c.correct(policy, threshold)
                    if lost or missed:
                        groups[reason(c, policy, threshold)].append((split, label, c))
        out.append(f"\n### {policy}\n")
        if not groups:
            out.append("无。")
        for why, items in sorted(groups.items(), key=lambda kv: -len(kv[1])):
            out.append(f"- **{why}**：{len(items)} 例")
            for split, label, c in items[:6]:
                want = c.row["other"] if c.target else c.row["word"]
                given = {0: c.row["word"], 1: c.row["other"]}.get(c.choose(policy, threshold), "其他")
                context = c.query or "（空）"
                out.append(f"  - {split}·{label}：`{c.row['keys']}` 前文“{context}”，期望 {want}，给出 {given}")
            if len(items) > 6:
                out.append(f"  - ……另 {len(items) - 6} 例")


def tune(cases, out):
    """Dev only. A first rule (most kept cases) picked a threshold that
    pins almost everything, i.e. the status quo; it was replaced on dev,
    before any held-out number was printed, by: among thresholds whose dev
    keep scenarios all pass non-inferiority, the most switch rescues; if
    none passes, the most kept plus rescued; ties to the higher threshold."""
    out.append("\n## 嵌入阈值调参（仅开发集）\n")
    out.append("规则：开发集各“现状正确”场景都非劣的阈值中，救回换义最多；没有阈值非劣时取保住与救回之和最大；并列取更高阈值。"
               "（最初的规则只看保住数，会选出几乎全部钉住、等于现状的阈值，已在看留出集之前改掉。）\n")
    out.append("| 阈值 | 保住 | 救回 | 命名改述 | 相似命名 | 开发集非劣 |")
    out.append("|---:|---:|---:|---:|---:|---|")
    rows = []
    for threshold in EMBED_GRID:
        kept = sum(c.correct("R-嵌入", threshold) for label in KEEP for c in cases["dev", label] if c.base == c.target)
        rescued = sum(c.correct("R-嵌入", threshold) for label in SWITCH for c in cases["dev", label])
        para = sum(c.correct("R-嵌入", threshold) for c in cases["dev", "命名改述"])
        sim = sum(c.correct("R-嵌入", threshold) for c in cases["dev", "相似命名"])
        ok = all(bootstrap([c for c in cases["dev", label] if c.base == c.target],
                           lambda c: c.correct("R-嵌入", threshold) - 1)[1] >= MARGIN for label in KEEP)
        out.append(f"| {threshold} | {kept} | {rescued} | {para} | {sim} | {'是' if ok else '否'} |")
        rows.append((ok, kept, rescued, threshold))
    passing = [r for r in rows if r[0]]
    best = max(passing, key=lambda r: (r[2], r[3])) if passing else max(rows, key=lambda r: (r[1] + r[2], r[3]))
    out.append(f"\n选定阈值：{best[3]}")
    return best[3]


def cross_section(rows, threshold, out):
    out.append("\n## 跨句上下文\n")
    plain = [r for r in rows if r["kind"] == "plain"]
    learned = [r for r in rows if r["kind"] == "cross"]
    # Untrained menus: product ranking with the model, current vs cross-sentence context.
    out.append("### 未学习菜单：首选正确率\n")
    out.append("每个读音四条：前句定义左词、前句定义右词（当前句为空），以及前句与当前句意义相反的两条。")
    out.append("“现行截断”在句末标点处切断，“跨句”保留 64 字内的前句。\n")
    out.append("| 集合 | 类型 | n | 现行截断 | 跨句 | 差（百分点）与 95% 区间 |")
    out.append("|---|---|---:|---:|---:|---|")

    class Item:
        def __init__(self, group, value):
            self.group, self.value = group, value

    for split in ("dev", "test", "fresh"):
        for kind in ("help", "harm"):
            pairs = defaultdict(dict)
            for r in plain:
                if r["split"] == split and r["case"] == kind:
                    pairs[r["keys"], r["full"]][r["mode"]] = int(r["openTop"] == r["expect"])
            items = [Item(k[0], v["cross"] - v["cur"]) for k, v in pairs.items()]
            if not items:
                continue
            cur = sum(v["cur"] for v in pairs.values())
            cross = sum(v["cross"] for v in pairs.values())
            point, low, high = bootstrap(items, lambda i: i.value)
            name = "前句定义（当前句空）" if kind == "help" else "前句与当前句相反"
            out.append(f"| {split} | {name} | {len(items)} | {cur} | {cross} | {point:+.1f} [{low:+.1f}, {high:+.1f}] |")

    out.append("\n### 已学习菜单：各策略在两种截断下的首选正确数\n")
    out.append("学习词经四次命名语境选择后冻结菜单；期望词见各行。\n")
    out.append("| 集合 | 类型 | 截断 | n | " + " | ".join(POLICIES) + " |")
    out.append("|---|---|---|---:|" + "---:|" * len(POLICIES))
    history = {}
    for r in rows:
        if r["kind"] == "menu" and r["profile"] == 0 and r["step"] < 4:
            history.setdefault((r["split"], r["keys"], r["side"]), {})[r["step"]] = r
    for split in ("dev", "test", "fresh"):
        for kind, target_is_word in (("help", None), ("harm", None)):
            for mode in ("cur", "cross"):
                subset = [r for r in learned if r["split"] == split and r["case"] == kind and r["mode"] == mode]
                if not subset:
                    continue
                cases = []
                for r in subset:
                    h = history[r["split"], r["keys"], r["side"]]
                    cases.append(Case(r, [h[i] for i in range(4)], kind, code(r, r["expect"])))
                name = "前句定义" if kind == "help" else "前后相反"
                out.append(f"| {split} | {name} | {'跨句' if mode == 'cross' else '现行'} | {len(cases)} | " + " | ".join(
                    str(sum(c.correct(p, threshold) for c in cases)) for p in POLICIES) + " |")

    out.append("\n### 评分开销（Mac 回放，单次上下文评分）\n")
    out.append("“调用”是 Core ML 预测次数，“词元”是本次评分实际送入模型的词元数（前缀加候选行，含补齐），“上下文”是提交后第一键的上下文词元数。只比较两种截断，不推断手机时延。\n")
    out.append("| 截断 | n | 上下文词元 中位/均值/最大 | 调用 均值/最大 | 送入词元 均值 |")
    out.append("|---|---:|---|---|---:|")
    for mode in ("cur", "cross"):
        subset = [r for r in plain if r["mode"] == mode]
        tokens = sorted(r["tokens"] for r in subset)
        calls = [r["predictions"] for r in subset]
        run = [r["tokensRun"] for r in subset]
        out.append(f"| {'跨句' if mode == 'cross' else '现行'} | {len(subset)} | {tokens[len(tokens) // 2]} / "
                   f"{sum(tokens) / len(tokens):.1f} / {tokens[-1]} | {sum(calls) / len(calls):.2f} / {max(calls)} | "
                   f"{sum(run) / len(run):.1f} |")


def costs(rows, out):
    out.append("\n## 各策略每次评分的请求数\n")
    menu = [r for r in rows if r["kind"] == "menu" and r["step"] >= 4]
    lead = [r for r in menu if r["lead"] and r["before"]]
    changed = [r for r in lead if r["openTop"] != r["word"]]
    out.append(f"冻结菜单测试共 {len(menu)} 次，其中学习词居首且前文非空 {len(lead)} 次，放开后首选会变 {len(changed)} 次。\n")
    out.append("| 策略 | 上下文评分 | 额外评分 | 说明 |")
    out.append("|---|---|---|---|")
    out.append("| 现状 | 1 | 0 | 学习词锁定，只评其余 |")
    out.append("| 直接放开 | 1 | 0 | 学习词加入评分 |")
    out.append(f"| 保守组 | 1 | 空前文 1 次，仅在首选会变时（本集 {len(changed)}/{len(menu)}） | 需要空前文分差 |")
    out.append("| R（二元组） | 1 | 0 | 钉选只查最近 4 条提交 |")
    out.append("| R（嵌入） | 1 | 当前前文的嵌入：每个前文词元一次带 1024 个词元分布的提示调用 | 历史嵌入可在提交时算好 |")


def main():
    directory = sys.argv[1]
    rows = load(directory)
    cases = menu_cases(rows)
    out = ["# 结果（由 study.py 生成）"]
    threshold = tune(cases, out)
    if "--dev-only" in sys.argv:
        table(cases, "dev", threshold, out)
        verdicts(cases, "dev", threshold, out)
        print("\n".join(out))
        return
    out.append("\n## 冻结菜单：首选正确数\n")
    out.append("R+跨句与 R 在这些场景上相同：所有前文都在一句之内，没有句末标点，放宽截断不改变输入。")
    for split in ("dev", "test", "fresh"):
        table(cases, split, threshold, out)
    for split in ("dev", "test", "fresh"):
        verdicts(cases, split, threshold, out)
    cross_section(rows, threshold, out)
    costs(rows, out)
    failures(cases, ("test", "fresh"), threshold, out)
    text = "\n".join(out) + "\n"
    if "--markdown" in sys.argv:
        Path(sys.argv[sys.argv.index("--markdown") + 1]).write_text(text, encoding="utf8")
    print(text)


if __name__ == "__main__":
    main()
