# Lookup, sentence composition and the candidate menu

[Research index](README.md) · [Measurement methods](Methods.md) · [中文](../../Research/Decoding.md)

Before Chinese candidates reach the model, they go through graph building, lookup, sentence composition, filtering and snapshot export. This report covers the optimizations in these stages, the approaches we rejected, and the limits of each. **We keep the Rime decoder and only remove repeated computation.** Every change must match the original frame by frame in preedit, cursor, candidate text and order.

Unless noted otherwise, data comes from Release builds on an Apple Silicon Mac with the model off, and does not include keyboard drawing. Each section has its own baseline, so percentages cannot be added or multiplied together.

## Changes adopted

| Stage | Approach | Compared result |
|---|---|---|
| Repeated probing | When an index is missing the code is empty, so the second lookup is skipped. Prefixes with no direct entry but with child nodes are still searched downward | Nine-key input P95 9.110 → 7.317 ms, 55-key full Pinyin 5.353 → 4.907 ms |
| Sentence queue | When the queue is full, reject new items weighing no more than the last one before hashing, deduplicating and inserting | 55-key full Pinyin input P95 4.986 → 2.607 ms, 60-key 4.361 → 2.279 ms |
| Nine-key intersection | Compare the number of syllables in the spelling graph with the number of dictionary child nodes, and start from the smaller side | Level-2 and level-3 lookups across 24 traces went from 18.73 million to 1.43 million, with the same hits. Input P95 2.942 → 2.098 ms |
| Two-syllable index | Build an offset table for the main `vime_t9` dictionary, about 335 KiB per dictionary. Fall back to the original lookup beyond 512 syllables, on duplicate keys or out of range | Held-out set total input 133.851 → 117.315 ms, faster in all 6 process pairs |
| Prefix reuse and abbreviation index | One lookup finds both the entries and the child nodes. Build a temporary direct table when one position has at least 16 spellings. Do not merge paths with different scores | Primary set total input 150.882 → 109.390 ms, held-out set 114.927 → 71.208 ms, both faster in 6 of 6 |
| Parallelism by density | Sum the distinct syllables at each position: below 384 run serially, 384–767 use at most two threads, otherwise at most four. User words are filled in first on the original thread | Together with menu reuse for abbreviated Pinyin, input time fell 5.7% on the primary set and 20.8% on the held-out set. Sampled memory on the held-out set 8 → 11 MiB |
| Allocation and lifetime | Store short codes inline, reserve results once, and expand full codes only when read. Sentence paths use contiguous arrays | Input time over two rounds combined: full Pinyin −13.5%, regular nine-key −16.2%, complex nine-key −20.5% (prototype before the final version) |
| Candidates and snapshots | Adjacent candidates with the same sound share display text, reverse lookup reuses a per-thread buffer, and snapshots are read directly from the menu | Two replay sets in total 125.05 → 116.38 ms and 100.14 → 92.54 ms |
| Menu deduplication | For 8–384 items, use a 512-slot index and compare full text on collisions; search linearly on deeper pages | First expansion from 60 to 300 items: nine-key total 15.71 → 7.75 ms, full Pinyin 4.13 → 2.43 ms |
| Filter chain | Preallocate Swift arrays, look up the set only once when deduplicating, and append Traditional conversion results directly | Relative to the previous row, primary nine-key input 160.32 → 155.18 ms, full Pinyin 51.62 → 49.96 ms. Per-key P95 did not drop consistently |

### Limits to keep in mind

- **The gain from parallelism is in the tail.** Key 23 of trace h15 in the held-out set went from 6.789 to 3.023 ms, but 10 separately chosen everyday traces were only 1.7% faster. An earlier version that split work by the number of starting points slowed the primary set from 105.29 to 117.03 ms, so we switched to spelling density.
- **For nine-key, the memory work is not a pure gain.** In the final version, full Pinyin input went from 139.065 to 117.240 ms, but regular nine-key only from 87.730 to 86.140 ms, and its per-key P95 rose by 0.015 ms.
- **Contiguous arrays for sentences rest on an assumption.** Paths only write to strictly later positions. If upstream changes the traversal order or allows writing back, address stability must be verified again.
- **Reusing display text rests on an assumption.** The preedit and note depend only on the code, range and matched length. If the format comes to depend on the word itself or the candidate source, this must be reviewed.

### Parallelism on Android

Arm64 emulator with API 36 and 4 cores, 18 processes per version, times in ms. Output over 36 rounds is byte-for-byte identical to the serial version.

| Scenario | Serial | Parallel |
|---|---:|---:|
| Regular nine-key, 292 keys in total | 54.79 | 53.88 |
| Held-out nine-key, 120 keys in total | 58.63 | 47.76 |
| h15, key 23 | 8.36 | 5.27 |

The two batches of the regular set pointed in opposite directions, so only the improvement on dense input is confirmed. Scheduling across big and little cores, power use and peak memory on real devices were not measured.

## Results on a real device

iPhone 16 Pro Max with the model on: first-list-ready P95 in ms. The comparison is before and after optimizing table lookup, sentence composition and the model path together.

| Trace | Typing | Backspace |
|---|---:|---:|
| Nine-key, 11 keys | 37.82 → 26.72 | 31.51 → 19.35 |
| Full Pinyin, 60 keys | 34.76 → 34.12 | 29.27 → 12.26 |
| Japanese romaji, 19 keys | 55.40 → 55.68 | 56.25 → 55.94 |

Forward typing in full Pinyin is still dominated by model computation; see [Model scoring](ModelScoring.md). Japanese showed no consistent improvement. There is no separate end-to-end phone data for the parallelism, memory and menu changes.

## Rejected approaches

| Approach | Reason |
|---|---|
| Our own nine-key decoder | Graph building takes only about 6% of input time; the main cost is lookup |
| Caching the word graph across keys | The total improved by only 0.5%–2.3%, and P95 on the held-out set went from 3.219 to 3.352 ms, not enough to justify the cost of invalidation |
| Caching misses | A 16 KiB cache sped up full Pinyin input by 6.7% in group B, but group A was flat with a higher P95. At 64 KiB, both groups were slower after warm-up |
| Digit prefix index | Primary set 115.82 → 116.22 ms, and key 23 of h15 got slower |
| Merging equivalent paths | Only 8 repeats among 720,000 keys, and none in the other group |
| Upstream heap-based merge | 126.37 → 126.68 ms, with differences in 236 of 1,190 frames |
| 256-entry short-word cache | Saved only 1.7%–2.1% of input time, and would need to handle dictionary reloads and stay resident per thread |
| Building candidates lazily | Full Pinyin could build 15,446 fewer objects, but the total only fell from 70.51 to 69.62 ms |
| Merging candidate string memory | Input gains were not consistent, and the release contract would change |
| Memory pools, contiguous containers for the syllable graph, a dedicated implementation of preedit rules | More memory, or two rounds of everyday phrases pointing in opposite directions |

## How to check

Every change we kept was compared frame by frame. Samples overlap, so frame counts cannot be added across rounds.

| Coverage | Size |
|---|---|
| Menu and filter chain against the previous version | 12,796 frames, covering three Simplified/Traditional settings, cursor movement and selection in eight schemas, and deep pages |
| Parallelism and memory | 1,648 nine-key frames, 1,680 frames of mixed layouts, 2,950 states of long input, and editing and learning records with learning on and off |
| Model on | Nine-key replay at a 40 ms pace; candidates in the first list and before the next key match the baseline |

Neither Thread Sanitizer nor Address Sanitizer reported a problem. Address Sanitizer must instrument the entire CRime package; instrumenting only some compilation units produces false container-overflow reports.

```sh
export M4_MODEL_BUNDLE=/path/to/Vime/Shared/Resources
export VIME_RIME_DATA="$M4_MODEL_BUNDLE/RimeData.bundle"
swift test --disable-automatic-resolution -j 4
swift test --package-path Dependencies/VimeRime -c release -j 6
swift test --package-path Dependencies/VimeRime --sanitize address --skip T9Tests.testSpeed
```

To compare latency between two versions, link each Release build with `Tools/M4/link.sh`, then alternate runs of [Latency.swift](../../../Tools/M4/Latency.swift); for the steps, see [Measurement methods](Methods.md#comparing-two-engine-versions). The key regression cases are in [T9Tests](../../../Dependencies/VimeRime/Tests/CRimeTests/T9Tests.swift). Before changing upstream code, read the [librime difference map](../Upstream/Rime.md).
