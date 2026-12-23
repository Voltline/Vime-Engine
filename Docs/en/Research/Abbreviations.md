# Abbreviated Pinyin, mixed Pinyin and nine-key

[Research index](README.md) · [Measurement methods](Methods.md) · [中文](../../Research/Abbreviations.md)

Abbreviated Pinyin, where only the initials are typed, gives the least of the reading and the most candidates, so it is also where the model can help most. Mixed Pinyin spells out some syllables and abbreviates others. Nine-key folds the letters once more, raising both ambiguity and lookup cost. This report covers the special ranking for short abbreviations, fixes to nine-key readings, and a general word-adding scheme we did not adopt. For lookup speed, see [Lookup and sentence composition](Decoding.md); for corrections taking first place, see [Correction and candidate stability](Corrections.md).

## Short abbreviations are scored more widely

Ordinarily only the first 8 candidates go to the model, and each place further down costs 1 point. For abbreviations of 2–4 initials, we send 16 and charge 0.5 points per place. A lone `zh`, `ch` or `sh`, layouts that map keys, nine-key, and a cursor in the middle do not use this rule.

**This is already the default.** The rule looks only at the current keys, and each request keeps its own rule, so a late result never uses the rule of later input.

| Each cell: first / top five, 96 inputs | Abbreviated | Mixed | Full | Adjacent swap |
|---|---:|---:|---:|---:|
| 8 items, 1.0 per place | 27 / 36 | 83 / 94 | 93 / 96 | 77 / 89 |
| 8 items, 0.5 per place | 30 / 37 | 87 / 96 | 93 / 96 | 80 / 89 |
| 16 items, 1.0 per place | 27 / 37 | 83 / 94 | 93 / 96 | 80 / 90 |
| 16 items, 0.5 per place | 31 / 47 | 87 / 96 | 93 / 96 | 80 / 88 |

Each of the 48 words has two preceding contexts. Applying the last row to all input gains a net 11 top-5 hits for abbreviated Pinyin. Resampling by word gives a difference of +11.46 percentage points, with a 95% interval of [+4.17, +19.79]. **The two changes only work together**: widening the range alone or lowering the penalty alone each adds just 1 top-5 hit.

With the rule limited to short abbreviations, abbreviated Pinyin still goes from 27 to 31 first-candidate hits and from 36 to 47 top-5 hits, and the other three groups do not change.

- **The cost is a slower first list.** P95 for the first list in abbreviated Pinyin rises by about 2–8 ms on a Mac, depending on load. It was not measured separately on a phone.
- **There is still a ceiling.** The top 20 held 60 targets in every setup, and the other 36 did not reach it. They are further down the list; see the next section.
- **An earlier replay of 60 words points the same way.** Only widening the range from 8 to 16 took top-5 hits for abbreviated Pinyin from 69 to 80 (out of 120).

## Wider still after text

When the same sentence already has text, an abbreviation of 2–4 initials sends **24 candidates at 0.25 points per place**. Without text it stays at 16 and 0.5, because the text is what tells these candidates apart.

In the 96 inputs above, every target was in Rime's candidates, but 38 stood after the 16th place, where the model never saw them. The loss came from sending too few and charging too much, not from missing words.

| Full input session, first / top 5 | 16, 0.5 | 24, 0.25 | 60, 0.1 |
|---|---:|---:|---:|
| New words, 96 inputs | 32 / 47 | 46 / 61 | 56 / 72 |
| Earlier words, 120 inputs | 80 / 89 | 86 / 94 | 105 / 115 |

For 289 words from 100 self-written everyday sentences, ranking only:

| First / top 5 | 16, 0.5 | 24, 0.25 |
|---|---:|---:|
| With the text before the word | 159 / 216 | 176 / 236 |
| With that text removed | 92 / 189 | 88 / 190 |

- **We did not adopt 60.** It hits more, but the P95 of the first list on a Mac was already about 50 ms, close to the 60 ms limit.
- **The values were chosen on these samples.** All three sets agree, but none was held out.

## A general word-adding scheme was not adopted

The generator's candidate pool sometimes contains a suitable word that is not shown. We compared four policies over 400 paired inputs: never add, always add, add according to the user's own spelling habits, and add according to someone else's habits.

| Policy | First | Top 5 | Attempts to add | Top 5 changed |
|---|---:|---:|---:|---:|
| Never add | 167 | 193 | 0 | 0 |
| Always add | 167 | 194 | 256 | 77 |
| By the user's own habits | 167 | 194 | 164 | 57 |
| By someone else's habits | 167 | 194 | 115 | 34 |

All three adding policies gained the same single item. Even knowing the answer in advance, this action could reach only 194. Following the user's own habits did no better than following someone else's, and working out the habit cost more than simply adding the word, although the difference was only about 2 microseconds.

In 65 of 80 abbreviated inputs, the target is not in the top five. The next step is to find out whether it is lost in the dictionary, the generation pool or ranking, and only then decide which layer to change.

## Nine-key readings

- **Long input no longer falls back to digits.** Candidate readings used to be limited by the hint length, so beyond 64 syllables the whole reading was lost. With the limit removed, frames that fell back to digits went from 58 to 0 out of 615, and the first 20 candidates did not change.
- **Fast repeated backspacing stays correct.** Typing `64426`, choosing "ni" and backspacing four times used to leave `ni` behind; it now returns to `64`. With a cursor in the middle, a converted Chinese prefix or remaining digits, Rime still handles it.
- **Abbreviation preview for 2–4 keys.** The input, cursor and menu are swapped temporarily for the lookup and restored right afterwards, which saves one full decode. The total for keys 2–4 in the primary set went from 38.77 to 34.70 ms.

## Directions not adopted

| Approach | Reason |
|---|---|
| Widen the range for all input | Only abbreviated and mixed Pinyin gain; other layouts pay extra scoring time |
| Lower the penalty for mixed Pinyin too | 5 wins and 1 loss on the first candidate, but the evidence comes from the same batch of words. Left alone for now |
| Hint or change the first candidate by confidence | For abbreviated Pinyin, average confidence in the first candidate is 77.0% but actual accuracy is 30.7%. After calibration, a threshold chosen for 90% covered only 3.9% of the test set, with 74.3% accuracy |

## How to check

```sh
export VIME_RESOURCES=/path/to/Vime/Shared/Resources
out="$(mktemp -d)/run"
bash Tools/VimeBench/build.sh "$out"
BENCH_JOBS=4 bash Tools/VimeBench/transfer.sh "$out"   # four parameter sets
BENCH_JOBS=2 bash Tools/VimeBench/gate.sh "$out"       # short abbreviations only
swift test --package-path Dependencies/VimeRime --filter T9Tests
```

The four-way comparison of the word-adding scheme is in [Tools/M8 at b4f6502](https://github.com/Voltline/Vime-Engine/tree/b4f65022d0184a7f26ca78af801d827248136173/Tools/M8/Lifetime). For the output fields, see [Vime-Bench](../../../Tools/VimeBench/README.md). The original per-item records are kept in git history; see [Measurement methods](Methods.md#raw-records).
