# Measurement methods

[Research index](README.md) · [中文](../../Research/Methods.md)

## Setting up a comparison

Give both engine versions the same keys, edit order, context, resources and initial learning data. Record the code commit, tool versions, device, build configuration, model and warm-up state. Experiments that type at a fixed pace must keep late and cancelled events. Experiments that wait for each key to be ready are good for finding the cost of a single computation, but they cannot tell you how many results are cancelled during fast typing.

## Timeline

```text
key press → build raw candidates → send for scoring → merge → first list selectable → corrections and generation update
                         └──── dictionary results may be published first if not scored or not back in time
```

| Metric | How to read it | Common mistake |
|---|---|---|
| Synchronous call | From sending the key to the interface returning | Asynchronous work may still be running |
| CRime replay total | Sum of the time from each key to reading its snapshot | Not the same as per-key P95 in a Swift session |
| Raw pool arrival | From sending the key to receiving this round's raw candidates | List missing requests separately, or you will see only the successful ones |
| First list ready | The first time this key's candidates can be tapped | Neither old candidates still on screen nor rendering is included |
| Model used in time | Scores valid, merging finished and the first list selectable before the deadline | Divide by all keys for coverage, or by scored keys for timeliness. A round may count even if the order does not change |
| Hits and movement | For the same target, count the first candidate, top five and rank changes of retained words separately | Words moved, number of refreshes and number of mis-taps are three different quantities |
| Memory | State whether it is the process peak or the highest sampled value, with units and process lifetime | Peaks between two samples can be missed, and short runs cannot show long-term growth |

## Easy ways to reach the wrong conclusion

- **Missing resources raise no error.** With only `VIME_RIME_DATA` set, Rime can look up words, but the Pinyin lexicon may be missing, and full-Pinyin correction and sentence generation are silently skipped. Command-line programs must set `VIME_RESOURCES`, and you should confirm that corrections or generation actually happened.
- **Different measures cannot be divided.** A synchronous return on the main thread takes a few microseconds; candidates take several milliseconds to be ready. Dividing one by the other produces a "thousandfold gap" that does not exist.
- **Different batches cannot be added.** Each experiment has its own baseline, so percentages cannot be summed or multiplied together. Reused traces do not count as new samples either.
- **Parallel load changes the ranking.** The model has a deadline, so when a build or other tests are running, more requests miss the first list.
- **A local speedup does not mean the user sees one.** A microbenchmark can double in speed while the whole pipeline stays the same; see [Model scoring](ModelScoring.md#reducing-computation).
- **Look at the noise first.** If two versions differ, run the same version repeatedly before checking deadlines and late updates.

## Comparing two engine versions

Put the two versions in separate directories and use the same resources. Build the Release tests in each checkout first, then run this from the root of the engine that contains the measurement tools:

```bash
set -eu
export VIME_RIME_DATA="$IOS/Shared/Resources/RimeData.bundle"
out=$(mktemp -d)
for side in "$BEFORE" "$AFTER"; do
    (cd "$side" && swift build --build-tests -c release)
    bash Tools/M4/link.sh "$side"
done
VIME_M4_CSV="$out/before.csv" "$BEFORE/.build/out/Products/Release/m4-latency"
VIME_M4_CSV="$out/after.csv" "$AFTER/.build/out/Products/Release/m4-latency"
python3 Tools/M4/compare.py "$out/before.csv" "$out/after.csv"
```

`BEFORE`, `AFTER` and `IOS` are absolute paths. Run several pairs and alternate which version goes first.

| Variable | Purpose |
|---|---|
| `M4_LANGUAGE` | `zh` or `ja` |
| `M4_TRACE` | Run a single trace, such as `nine`, `short` or `flypy` |
| `M7_NINE_SET` | Nine-key samples: `primary`, `held`, or `model` for use with the model on |
| `M4_ROUNDS` | Number of rounds after warm-up |
| `M4_MODEL_BUNDLE` | Directory with the model and tokenizer; setting it turns the model on |
| `M4_PACED=1` | Type at a 40 ms pace and observe the last key for an extra 400 ms |
| `M4_SNAPSHOT` | Write out the candidates of every frame, for comparison with `cmp`. Contains candidate text, so keep it local |

Run consistency checks and timing separately: turn snapshots on for the former, and turn snapshots and instrumentation off for the latter.

The [device replay](../../../Tools/M4/M4DeviceReplayTests.swift) covers only the session. To learn how the keyboard feels, you also need to record display and touches inside the extension. Lease both iOS simulators and real devices through simlease. Use only neutral input that you made up yourself.

## Raw records

The reports keep only conclusions and key data. Round-by-round reports, per-item records and CSV files from before the merge are in [f130a4f](https://github.com/Voltline/Vime-Engine/tree/f130a4f/Docs). To read them locally:

```sh
git show f130a4f:Docs/Research/README.md
git show f130a4f:Docs/M8/Lifetime/README.md
```

Temporary instrumentation, private resources and some comparison programs used at the time were not published with the repository. The commands in the reports can verify the features concerned; exactly reproducing historical numbers also requires the same versions of the resources, inputs and measurement programs.

## Writing up new results

First see whether an existing topic can hold the result, and prefer updating that report. Create a new file only for a new topic, and name it after the topic, not a project stage. Do not put per-item data or process logs in `Docs/`.

| Part | Questions it should answer |
|---|---|
| Conclusion | What was measured, what are the key absolute numbers and their denominators, and what was adopted? |
| Method and assumptions | Which behaviors did the old implementation protect, why should the change work, and what might it break? |
| Results | Which samples improved or got worse, does the gain exceed the noise, and do independent samples repeat it? |
| Limits | Which results do not generalize, and what new evidence would justify reopening the question? |
| How to check | Which commands to run and from where, and which resources must be prepared separately? |

When adjusting correction or ranking, include the old version's trigger conditions, thresholds and boundary replays. Report recall on mistyped input, wrong corrections, how well normal first candidates are kept, and stability while typing separately. Mark anything that was not measured as not measured.
