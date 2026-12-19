# Upstream sources

azooKey's kana-kanji converter, vendored so Vime can change its internals.
See the [review workflow](../../Docs/Upstream/Maintenance.md) and the
[azooKey divergence map](../../Docs/Upstream/AzooKey.md) before updating it.

The tree holds upstream's `LICENSE`, `README.md` and four targets from
`Sources/` as they were at the commit below: `SwiftUtils`, `EfficientNGram`,
`KanaKanjiConverterModule` and `KanaKanjiConverterModuleWithDefaultDictionary`.
Left out: the command-line tool, tests, docs and the `llama.cpp` system
library. Zenzai stays off (no `Zenzai`/`ZenzaiCPU` traits), so its code,
behind `#if Zenzai`, uses upstream's llama mock; SwiftyMarisa is not needed.
`Package.swift` builds the targets with upstream's Swift settings and its
dependency ranges for swift-algorithms, swift-collections and
swift-tokenizers.

The default dictionaries are git submodules at the commits upstream pins.
SwiftPM fetches them with the engine. Their resource bundle is now named
`VimeEngine_KanaKanjiConverterModuleWithDefaultDictionary`; AzooKeyResources
also accepts the old `AzooKeyKanaKanjiConverter_…` name that copies made by
other tools still use.

To update, copy the same paths from a new upstream commit over this tree in
a staging directory, carry over every change listed in the divergence map,
and move the submodules to the commits that upstream pins.

| Project | Commit | License |
| --- | --- | --- |
| [AzooKeyKanaKanjiConverter](https://github.com/azooKey/AzooKeyKanaKanjiConverter) | `2ded571b756c65467a36cd9e02d06f2d828047fc 2026-11-29` | MIT |
| [azooKey_dictionary_storage](https://github.com/ensan-hcl/azooKey_dictionary_storage) (submodule) | `b96b78357d5697eea1809850aad0a8032995aa65` v3.1.3-beta.3 | Apache-2.0 |
| [azooKey_emoji_dictionary_storage](https://github.com/ensan-hcl/azooKey_emoji_dictionary_storage) (submodule) | `67b822603391b01238d7b80b8b61b63f966cf357` v0.3 | BSD-3-Clause (built from Mozc data; see LICENSE-EXCEPTION) |

## Changes to upstream code

Record each change here with the reason and a test.

| File | Change | Why | Test |
|---|---|---|---|
| `Sources/KanaKanjiConverterModule/ConverterAPI/KanaKanjiConverter.swift` | `wholeSentenceLimit` and `lastWholeSentences`: `requestCandidates` keeps its best whole-sentence paths, before they are mixed with predictions and clauses. Off by default, and the conversion itself is unchanged. | Vime's model ranking takes up to 3 sentences that the mixed list dropped, with no second decoding. See `Docs/Research/Studies/JapaneseCandidateStudy.md`. | `JapaneseConversionTests.testWholeSentencesReachTheModelList` |
