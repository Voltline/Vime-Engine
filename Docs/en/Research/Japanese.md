# Japanese conversion

[Research index](README.md) · [Measurement methods](Methods.md) · [中文](../../Research/Japanese.md)

azooKey converts Japanese, and the model then scores the results. This report asks where target words get lost, how to bring them back, and whether learning harms other sentences.

## Whole sentences were lost in the mix

In 20 homophone phrases, the target was missing from the ordinary candidates in 4 cases, although azooKey's exact matches contained all of them. The ordinary mode takes only 5 whole sentences, which then compete with predictions for places.

We now **keep the first 17 complete candidates and add up to 3 whole sentences from the same decoding pass**, with no extra decoding. First / top-5 hits on 40 samples:

| Approach | First / top 5 | Median total time, ms |
|---|---:|---:|
| Original candidates plus the model | 31 / 35 | 16.6–16.8 |
| Add 3 (adopted) | 33 / 39 | 18.9 |
| Prefer whole sentences after the first 5 | 34 / 40 | 26.2 |
| Score only the first 8 | 31 / 35 | 14.4–15.6 |

Adding 3 recovered 「風邪をひく」, 「パンを焼く」, 「飴をなめる」 and 「傘を差す」. On 20 samples written later, it added only 1 to the top five. Preferring whole sentences recovered 1 more, but pushed almost all the existing predictions out of the top five and took longer.

On a busy machine, adding 3 finished within 60 ms in 199/240 cases, against 232/240 for the original candidates at the same time. Mac results do not show how often the model takes part on a phone.

## Learning affects other sentences

After confirming 「箸を使う」 and then typing 「はしをわたる」, the original first candidate 「橋を渡る」 used to disappear from the list.

| Model off, 8 groups | Original sentence, first / top 5 | Different continuation, first / top 5 |
|---|---:|---:|
| No learning | 2 / 5 | 4 / 7 |
| Learning | 8 / 8 | 2 / 6 |

The effect comes from azooKey's own learning. With the model on and 3 sentences added, the different continuation recovered to 5/8 for the first candidate and 7/8 for the top five. A later change stops learned words from crowding out other whole sentences; the regression samples are in `JapaneseSentencePoolTests`. When adding a learning rule, test both "type the original sentence again" and "use a different continuation".

## Other experiments

| Question | Result | Decision |
|---|---|---|
| Remember the first segment after manual segmentation | An offline simulation brought the target into the top five in 6/6 cases, but moved the original second candidate down | No change |
| Additional word-pair learning | azooKey's learning already turns 2/8 into 8/8 | Do not add another layer |
| Turn off extra correction | The first candidate did not change in 119 frames of normal input, but top-5 hits on the last frame of altered input fell from 12/20 to 7/20 | Keep correction |
| Turn off prediction while typing | Frames where the target reached the top five early fell from 43 to 20 | Keep prediction |

Optimizing table lookup and the model path had no consistent effect on Japanese: on a real device, romaji first-list P95 went from 55.40 to 55.68 ms; see [Lookup and sentence composition](Decoding.md#results-on-a-real-device). For the gain from the model itself, see [Model scoring](ModelScoring.md#how-many-more-hits-scoring-brings).

## How to check

```sh
git submodule update --init --recursive
M4_MODEL_BUNDLE=/path/to/Vime/Shared/Resources bash Tools/JapaneseStudy/study.sh
```

The script adds experimental tests to a temporary copy and writes TSV files and logs without touching the repository's source. The readings and targets are in [JapaneseStudy.swift](../../../Tools/JapaneseStudy/JapaneseStudy.swift). For changes to the upstream converter, see the [azooKey differences](../../../Dependencies/AzooKey/UPSTREAM.md).
