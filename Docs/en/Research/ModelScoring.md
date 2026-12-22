# Model scoring: gains, cost and deadlines

[Research index](README.md) · [Measurement methods](Methods.md) · [中文](../../Research/ModelScoring.md)

A small language model rescores the candidates from Rime and azooKey. This report answers three questions: is scoring worth it, how long should we wait, and can we compute less? **We keep scoring on every key, a 60 ms window for the first list, and 8 ordinary candidates each time.** No data supports waiting longer or scoring more candidates.

## How many more hits scoring brings

Same dictionaries, learning and prediction off, whole input at once, counted on the first list. The samples are made-up sentences of different difficulty, so the two languages cannot be compared with each other.

| Sample | First candidate, off → on | Top five, off → on | First candidate fixed / broken |
|---|---:|---:|---:|
| Chinese, 3,000 items | 1,889 → 1,982 | 2,012 → 2,356 | 140 / 47 |
| Of which abbreviated and mixed Pinyin, 300 | 15 → 29 | 15 → 42 | 15 / 1 |
| Of which artificial typos, 400 | 86 → 93 | 86 → 102 | 10 / 3 |
| Of which words after generic left context, 300 | 180 → 178 | 300 → 300 | 10 / 12 |
| Japanese, 1,000 items | 641 → 951 | 967 → 972 | 319 / 9 |

In separate tests, top-5 hits went from 56 to 85 on 100 nine-key items, and from 81 to 97 on 100 Xiaohe Shuangpin items. Words after generic left context are a counterexample: when the left context does not distinguish the options, the model cannot improve the first candidate. On 36 homophones, first-candidate hits went from 16 to 15 with empty left context, and from 16 to 31 when the left context did distinguish them.

## How long to wait for the first list

- **Extending the wait to 5 seconds brings nothing extra.** Across 570 events, the 60 ms window and the extended one gave exactly the same scoring lists and top five.
- **Getting candidates sooner does not mean more hits.** On an iPhone 16 Pro Max with keys 40 ms apart, P95 for raw candidate arrival fell from 9.57 to 5.38 ms, but scores used in time only went from 227 to 228 (out of 249 keys), and neither the first candidate nor the top five changed at any of 48 word boundaries. Under a stressful 20 ms pace, scores were used 212 times either way.
- **System load changes the results.** While Xcode was compiling, scores used in time at a 20 ms pace fell from 454/456 to 399/456, and top-5 hits from 95/96 to 86/96. Do not run comparisons alongside a build.

## How many candidates to score

| Context | Window 8, first / top five | Window 16, first / top five |
|---|---:|---:|
| Strong hint, 128 single characters | 90 / 96 | 98 / 109 |
| Weak hint, 128 single characters | 17 / 74 | 17 / 74 |
| Two-character words, 48 | 37 / 42 | 37 / 42 |
| Conflicting with the target, 44 single characters | 2 / 35 | 2 / 33 |

A window of 16 increases the text to score by about 77%, and helps only with hand-picked strong hints. Widening the window only when "the context ends in a Chinese character and the first candidate is a single character" does not tell weak or misleading context apart either.

Eligibility for scoring is not the main gap: of 248 exploratory inputs, the original pool contained the target in 183, and only 1 of those was ineligible. Reducing the sentence quota from 16 to 4 lowered top-5 hits from 179 to 171. Short abbreviated Pinyin is an exception; see [Abbreviated Pinyin and nine-key](Abbreviations.md).

## Reducing computation

| Approach | Result | Decision |
|---|---|---|
| Reuse a whole batch of scores on backspace. A hit requires the keys, context, candidate order and model generation all to match, with at most 64 positions and 64 KiB per session | Mean for consecutive backspaces 6.818 → 1.091 ms. Forward typing 7.040 → 7.249 ms | Adopted |
| Share a common beginning within a batch. Used only with at least four rows, more than half shared and at least 32 positions saved | 60-key input P95 16.076 → 13.824 ms, 55-key 16.613 → 16.860 ms | Adopted |
| The Android runtime projects onto the vocabulary only once for states that are byte-for-byte identical | Chinese with 16 rows and 12 steps went from about 76 ms to about 65 ms, with bit-identical scores (measured on Mac ARM64) | Adopted |
| Skip whole correction batches. Do not call the model if no candidate could pass the display threshold even with a score of zero | Saved 6 of 354 batches and 1,536 tokens (0.91%), with no change in decisions | Adopted |
| Remove repeated allocations in prediction, ranking and personalization | 200 personalized scorings 28.857 → 4.735 ms, 1,000 rankings 1.663 → 0.677 ms | Adopted |
| Reuse rows between adjacent forward keys | 11.3% of rows hit, but the total fell only 7.6%, short of the 10% target, and nine-key P95 rose | Rejected |
| Skip scoring when the top five is predicted not to change | Even with perfect hindsight, Chinese key-by-key input would save only 9.73%–12.45% | Rejected |
| Filter correction alternatives one by one | Saves 1,744 tokens, but changing the batch shape affects floating-point results | Rejected |

**The local speedups did not carry through to the whole pipeline.** We retested the prediction, ranking and bridge optimizations with 100 pairs of processes and 30,600 key positions. With the model on, mean time to ready went from 3.865 to 3.867 ms and P95 from 9.760 to 9.793 ms, and both intervals crossed zero. Only backspace improved slightly, with a 95% interval for the reduction of 0.27%–4.33%. We keep these changes, but they are no reason to give the model a bigger budget.

## Cold start

Preloading the model when the keyboard appears raised the use of scores on the first key from 0/5 to 5/5. The cost is about 4–5 MiB more memory before the first key, and the first list for full Pinyin went from 1.91 to 15.88 ms. iOS currently loads on demand.

Before the model is loaded, the top five for the same input can differ from the warm state: in 10 of 35 pairs for full Pinyin and 5 of 28 for nine-key. The first candidate was the same in all of them. Loading for the first time on a real device takes about 373–438 ms for the Chinese model and about 654–658 ms for the Japanese one.

## Devices and platforms

- For first-list-ready times on a real device, waiting for each key, see [Lookup and sentence composition](Decoding.md#results-on-a-real-device). Across seven replays with the model on, process CPU time fell from 6.97 to 5.76 seconds.
- After iOS moved from source in a neighboring directory to a pinned remote commit, the reference outputs of Chinese V2 and Japanese V6 matched item by item.
- Drawing inside the keyboard extension, long-term memory and model latency on real Android devices were not measured.

## How to check

```sh
export M4_MODEL_BUNDLE=/path/to/Vime/Shared/Resources
export VIME_RIME_DATA="$M4_MODEL_BUNDLE/RimeData.bundle"
bash Tools/M7/run.sh "$(mktemp -d)/results"          # four window and waiting conditions
bash Tools/M7/run.sh "$(mktemp -d)/results" context  # context and scoring range
bash Tools/M7/run.sh "$(mktemp -d)/results" stress   # conditional widening and cold start
```

The paired retest of the whole pipeline uses `paired.sh`, `paired.py` and `paired_report.py` from [Tools/SearchStudy](../../../Tools/SearchStudy), with a summary in [paired.txt](../../../Tools/SearchStudy/reference/paired.txt). For the Android runtime, compare scores and timing with [RuntimeBench.cpp](../../../Tools/M4/RuntimeBench.cpp). The session replay script for real devices is [M4DeviceReplayTests.swift](../../../Tools/M4/M4DeviceReplayTests.swift).
