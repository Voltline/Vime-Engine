# Benchmarks and interaction simulation

[Research index](README.md) · [Measurement methods](Methods.md) · [Vime-Bench manual](../../../Tools/VimeBench/README.md) · [中文](../../Research/Benchmarks.md)

Vime-Bench uses the real Rime, VimeCore and VimeML, types key by key at a fixed pace, and records the candidates in every frame. This report explains what the benchmark covers, how reliable its readings are, and which directions it helped us rule out.

## Benchmark results

60 common words, each with two preceding contexts and six ways of typing, for 720 inputs per group. Keys are 40 ms apart and the last key is observed for 150 ms.

| Setting | First | Top 5 | Abbreviated Pinyin, first / top 5 (out of 120) |
|---|---:|---:|---:|
| Model off | 468 | 640 | 18 / 50 |
| Default | 639 | 665 | 58 / 69 |
| Score 16 ordinary candidates | 642 | 677 | 60 / 80 |
| 0.5 points per place | 645 | 666 | 64 / 70 |
| 2 points per place | 615 | 661 | 44 / 66 |

"Default" is the setting before the rule for short abbreviations was added; for later changes, see [Abbreviated Pinyin and nine-key](Abbreviations.md). On runs of short sentences, the model raised first-candidate hits from 147 to 174 (out of 216).

**Blind spots in the samples.** With default settings, full Pinyin and Shuangpin both score 120/120, so small changes in these two layouts do not show. Most items are frequent two-character words, and every way of typing has equal weight, which does not reflect actual usage.

## How reliable the readings are

- When the default setting was run again, the first candidate differed in 5 of 720 items, all of them mistyped. Top-5 hits were identical.
- Extending the observation of the last key from 150 to 450 ms changed the top five in 16 of 719 items, and 10 first candidates went from wrong to right. All were mistyped. Looking only at 150 ms underestimates correction; looking only at the final result misses candidates jumping around.
- For the same mistyped input, the first candidate was right in 21/40 at 150 ms and 40/40 at 450 ms. **Extend the observation before drawing conclusions about mistyped input.**

## Comparing by simulated cost

Pressing a key, scanning, tapping, paging and backspacing each have an assumed time, and the time per character is computed for seven kinds of user behavior. After deliberately breaking the first candidate 34 and 99 times, the cost of always pressing Space went from 0.821 seconds to 0.851 and 0.894, which shows that the simulation can detect this kind of regression. The assumed times were not calibrated against real people, so they can only compare two engine versions under the same behavior, not predict real typing speed.

## Directions ruled out

| Direction | Result | Decision |
|---|---|---|
| Run sentence generation on every key | Costs 5.4–7.5 times as much as running it only on the last key | Not adopted |
| Decide whether to generate by confidence | Over 1,234 items, generation fell by 80%, net fixes fell from 35 to 29, and another 34 useful corrections were lost. On an independent set, net fixes fell from 56 to 32 | Not adopted |
| Alert the user at low confidence | At the end of abbreviated Pinyin input there were still 753 alerts. In 184 the first candidate was already right, and in only 81 was the target in second to fifth place | Not adopted |
| Rebuild calibration when touch offsets shift suddenly | In the reversed-offset group of 12,800 keys, 4 keys fixed and 2 broken, errors 65 → 63 | Keep the current calibration |
| Add points directly to holiday words | Holiday targets 44 → 48, ordinary words with the same sound 26 → 22 (48 each) | Adopt only the version that depends on context |
| Add past writing style to the context | In 89 of 96 pairs, a colloquial history raised the score of colloquial wording, but only 22 pairs were ranked correctly under both histories | Do not add private history |

## Holiday ranking

Conditional holiday ranking is on by default. It handles only holiday words already in the dictionary for 9 complete readings, from 15 days before the holiday to 3 days after. **The bonus applies only if the context favors the holiday word by more than 0.25 points**, and at most makes up for its position penalty.

Only 1 of 63 replayed pairs changed: typing `chuxi` after "盼着" (looking forward to), "除夕" (New Year's Eve) moved from second place to first. Nothing changed with context for the homophone, with no context, or 30 days after the holiday. Selections that result from this are not written to the context memory.

The bonus table is tied to the model. It turns itself off if the manifest digest does not match, and must be rebuilt when the model changes; for the steps, see the [manual](../../../Tools/VimeBench/README.md).

## Guarding key hit correction

In the full-Pinyin layout, language-based correction sometimes replaces an abbreviation letter the user typed on purpose with a neighboring key. The engine provides `PinyinTypingIntent`, which weighs the likelihood of full Pinyin, mixed Pinyin, abbreviated Pinyin and English. It only vetoes clearly unreasonable replacements and never changes a key itself. iOS already uses it.

288 simulated users and 1,744,432 key presses, per thousand keys:

| Input | Fixed, old → new | Broken, old → new | Net change and 95% interval |
|---|---:|---:|---:|
| All | 33.35 → 33.73 | 10.27 → 4.85 | +5.79 [5.56, 6.03] |
| Abbreviated Pinyin | 24.17 → 26.51 | 29.48 → 7.92 | +23.90 [23.01, 24.83] |
| Full Pinyin | 36.37 → 36.24 | 3.66 → 3.52 | 0.00 [−0.06, 0.06] |

3 users got worse overall, the worst by 0.49 per thousand keys. These are results at the key level, not candidate hits.

## How to check

```sh
export VIME_RESOURCES=/path/to/Vime/Shared/Resources
bash Tools/VimeBench/run.sh "$(mktemp -d)/run"
```

For the commands and fields for holiday ranking, key hit protection and the generation threshold, see the [manual](../../../Tools/VimeBench/README.md). The generation-threshold and alert experiments depend on unpublished external keystroke data and cannot be rerun from this repository alone.
