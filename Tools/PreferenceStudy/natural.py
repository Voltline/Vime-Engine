"""Natural contexts for the study's words, from Tatoeba's Chinese sentences.

Usage: python3 natural.py cmn_sentences.tsv out.tsv [--cap 30]

Tatoeba (https://tatoeba.org, CC BY 2.0 FR) is not stored in the repo;
study.sh downloads the export and checks its SHA-256. Each output line is
"keys<TAB>word<TAB>left context<TAB>sentence id": an occurrence of one of
the 144 words (simplified text only), with the text before it in its
sentence as the context an input method would see. An occurrence that
overlaps another listed word (有意 inside 有意义) is skipped. At most
`cap` occurrences per word, chosen with a fixed seed; counts.tsv beside
the output keeps every word's total, a second public frequency.
"""
import random
import sys
from collections import defaultdict
from pathlib import Path

HERE = Path(__file__).parent


def words():
    out = []
    for name in ("pairs.txt", "fresh.txt"):
        for line in (HERE / name).read_text(encoding="utf8").splitlines():
            p = line.split()
            out += [(p[0], p[1]), (p[0], p[3])]
    return out


def main():
    source, target = Path(sys.argv[1]), Path(sys.argv[2])
    cap = int(sys.argv[sys.argv.index("--cap") + 1]) if "--cap" in sys.argv else 30
    listed = words()
    texts = {w for _, w in listed}
    found = defaultdict(list)
    for line in source.read_text(encoding="utf8").splitlines():
        sid, _, sentence = line.split("\t", 2)
        spans = []                      # every occurrence of every listed word
        for text in texts:
            start = sentence.find(text)
            while start >= 0:
                spans.append((start, start + len(text), text))
                start = sentence.find(text, start + 1)
        if not spans:
            continue
        for keys, word in listed:
            for start, end, text in spans:
                if text != word:
                    continue
                if any(t != word and s < end and start < e for s, e, t in spans):
                    continue            # overlaps another listed word
                found[keys, word].append((sentence[:start], sid))
    rng = random.Random(1729)
    with target.open("w", encoding="utf8") as out, (target.parent / "counts.tsv").open("w", encoding="utf8") as counts:
        for keys, word in listed:
            items = found[keys, word]
            counts.write(f"{keys}\t{word}\t{len(items)}\n")
            for left, sid in (rng.sample(items, cap) if len(items) > cap else items):
                out.write(f"{keys}\t{word}\t{left}\t{sid}\n")


if __name__ == "__main__":
    main()
