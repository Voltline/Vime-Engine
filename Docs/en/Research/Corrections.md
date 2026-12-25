# Correction, added sentences and candidate stability

[Research index](README.md) · [Measurement methods](Methods.md) · [中文](../../Research/Corrections.md)

Corrections and generated sentences arrive later than the first candidates. They can recover mistyped words, but they can also replace a correct first candidate or move the candidate the user was about to tap. **A wrong correction costs more than a missed one**, so thresholds are relaxed only when there is independent evidence.

## When late results may change the list

Early versions waited for an 80 ms pause before starting correction. Now it starts right after each key press and the next key cancels it. Once the first list has been shown for a while, the first two positions no longer change. The freeze time is set by `ChineseInputSession.stableAfter`; after that, and until `correctionsJoinWithin`, corrections can still take third place or lower. A single nine-key lookup can take more than 100 ms, so nine-key still waits for a pause before looking up. The experiments below were run on the early version and show why the first list cannot simply be frozen.

- For 16 mistyped nine-key inputs, the top five contained the target in 2 cases on the first list and in 6 after waiting for updates. For mistyped full Pinyin it went from 13 to 14.
- 32 correct inputs did not change at all, and the first candidate stayed right in 31/32.
- Cutting off at 80, 120, 150 and 400 ms, top-5 hits on mistyped input were 15, 16, 20 and 20.

## Moving candidates less

When the first candidate has not changed, two rules protect positions from newly inserted corrections:

1. If a new word from outside the top five would push the Rime word in second place down to third, that word stays where it is and the new word goes third.
2. If two new corrections would push the words in second and third place down to fourth and fifth, the lower-priority correction goes fifth.

| Metric | Before | After |
|---|---:|---:|
| Words that changed place (rule 1, 96 items) | 52 | 45 |
| Words that moved two places or more (rule 2, 168 items) | 20 | 14 |
| Total displacement (rule 2, 168 items) | 91 | 85 |
| Target in first / top 2 / top 3 / top 5 | 117 / 133 / 137 / 139 | Same |

The improvement from rule 2 is concentrated in 3 mistyped full-Pinyin inputs. The secondary correction may drop to fifth place, which needs scrolling on a narrow screen. An early design that let places 2–3 and 4–5 swap within themselves increased two-place moves from 5 to 14, and was rejected.

## When a correction may take first place

In ordinary Pinyin, if every character of the original first candidate can be read from the initial of a key, sentence correction stays among the alternatives. It may take first place only if the candidate can still be read character by character after removing one repeated key.

| Policy, 748 made-up inputs | Took first place | Fixed | Broke a correct first candidate | Correct in the end |
|---|---:|---:|---:|---:|
| Original rule | 145 | 8 | 5 | 103 |
| Protect all pure abbreviations | 8 | 0 | 0 | 100 |
| Exempt repeated keys by candidate reading (adopted) | 32 | 8 | 0 | 108 |

All 8 fixes come from the same group of repeated-key samples, so this does not prove that no recall was lost. In 87 key-by-key session replays, correct first candidates at the end went from 22 to 24, and top-5 hits were 37 either way. Extending the protection to all mixed Pinyin that can be read hurts useful corrections: out of 520 items, the number correct fell from 339 to 332.

Other thresholds we tried but did not relax:

- Requiring a correction to beat all of the original top 8: one fewer pointless key change across 32 mixed-Pinyin inputs, with the same number correct. Not enough evidence.
- Cutting the alternatives to 24: the target was among them in 36 cases instead of 43.
- Letting abbreviated-Pinyin corrections pass a generated first candidate by a margin of 4.0: 11 more replacements and 7 fixes, all from the same group of samples.

## When a generated sentence may replace a correction

Sentence generation reads the letters exactly as typed. After a slip it spells nonsense from the wrong letters, and such a sentence used to replace a first candidate that Rime had already corrected. Now, when the first candidate is read through a correction, the reranking model's scores of the two sentences are compared. The first candidate loses `slipCost` (6.0) for each slip, and the generated sentence takes first place only if it still scores higher.

| Input | Count | Correct first before | After |
|---|---:|---:|---:|
| Full Pinyin, one slip | 400 | 90 | 105 |
| Full Pinyin, two slips | 393 | 42 | 46 |
| Correct full Pinyin | 410 | 283 | 286 |
| Abbreviated Pinyin | 410 | 87 | 87 |
| Mixed full and abbreviated Pinyin | 394 | 96 | 90 |

The slips were generated at random. In the first three rows the two columns come from separate runs; in the last two they come from the same run. Of the 6 fewer in mixed Pinyin, 2 can be traced to the new rule, and the rest is variation between runs. In 99 of the cases with slips, the first candidate was already corrected properly and a generated sentence competed with it; it now stays first in 97, up from 73.

We also tried protecting every corrected first candidate. Within one run, abbreviated Pinyin fell from 86 to 79 and mixed Pinyin from 97 to 87, so this was rejected.

## Characters Rime's own rules find in mixed typing

Rime's correction rules also treat valid mixed typing as a slip: they read "nme" (那么) as 呢. The model scores shorter candidates higher, so input typed correctly was replaced. Now, when the keys are not all full syllables, such a candidate pays `ruleSpellingCost` (8.0) before it competes. Input that is all full syllables is unaffected.

Two sets of chat fragments were replayed word by word with learning on, with some syllables of each word abbreviated at random:

| Measure, 1,060 mixed words | Before | After |
|---|---:|---:|
| Typed correctly, first candidate right | 782 | 804 |
| Typed correctly, first candidate not what the keys read | 57 | 25 |
| One slip, first candidate right | 207 | 193 |

Among words typed correctly, 22 improved and none got worse. Words with a slip lost 14, but slips are far rarer than correct typing, and spoiling correct input costs more trust, so the rule was adopted. The cost was chosen on the first chat set only; the second set moved the same way. Costs that depend on the number of characters did no better.

## Where the target gets lost

Rime's first 60 items are mostly enough for full Pinyin and long sentences. The gap is larger for abbreviated Pinyin, mixed Pinyin and swapped adjacent keys.

| Input | Count | First | Top 5 | Top 60 |
|---|---:|---:|---:|---:|
| Full Pinyin | 32 | 25 | 30 | 30 |
| Mixed Pinyin | 32 | 12 | 18 | 18 |
| Abbreviated Pinyin | 32 | 7 | 12 | 13 |
| Nine-key | 32 | 20 | 28 | 28 |
| Long sentences | 32 | 7 | 25 | 31 |
| Swapped adjacent keys | 32 | 7 | 10 | 13 |

Long sentences are mainly a ranking problem: once the model scores the original pool, the first candidate is right in up to 25/32.

| Ways to widen the candidates | Result | Decision |
|---|---|---|
| Raise the homophone limit from 4 to 8, or the sentence limit from 16 to 64 | First candidate and top five unchanged; median time for long sentences 131 → 395 µs | Rejected |
| Also try composing sentences when a whole word matches | 7 more hits in the top 60. On an independent set of 72, the first candidate went from 57 to 54 and the top five did not change | Rejected |
| Let the model generate extra sentences and score them with the original pool | 345 comparable items: first candidate 235 → 236, top five 271 → 280 | Keep the current merging |
| Reserve fifth place for extra sentences | 21 new hits and 2 displaced, but it takes a place needed for segment-by-segment selection | Rejected |

## Repeated correction lookups

On backspacing or retyping after a pause, 228 batches of lookups repeated exactly, with the same spelling, order and results. When typing at a 40 ms pace, only the last step sends a lookup, so there is no earlier batch to reuse.

With the last two batches cached, actual lookups in the paused group fell from 2,532 to 1,266, but the last change to the top five came 2.86 ms later in one group and 2.04 ms earlier in the other, and fast typing had no hits at all. Results were not shown consistently sooner, so this was not added.

## How to check

```sh
export M4_MODEL_BUNDLE=/path/to/Vime/Shared/Resources
export VIME_RIME_DATA="$M4_MODEL_BUNDLE/RimeData.bundle"
bash Tools/M7/run.sh "$(mktemp -d)/results" publication  # freezing the first list and later updates
bash Tools/M7/run.sh "$(mktemp -d)/results" motion       # position rule 1
bash Tools/M7/run.sh "$(mktemp -d)/results" pairs        # position rule 2
```

Grouped counts for candidate sources, protection rules and added sentences are in [Tools/SearchStudy/reference](../../../Tools/SearchStudy/reference). Rerun them with `replay.sh` and `totals.py`; `check_replay.py` checks the saved summaries.

Sentence correction for full Pinyin and sentence generation need the Pinyin lexicon. With only `VIME_RIME_DATA` set, `ChinesePinyinLexicon.bundled` may be empty and both are silently skipped. `Tools/M7/run.sh` checks for the lexicon; other programs must set `VIME_RESOURCES` and confirm that corrections or generation actually happened.
