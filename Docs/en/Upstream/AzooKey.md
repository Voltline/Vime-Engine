# Downstream differences from azooKey

[Documentation home](../README.md) · [Measurement methods](../Research/Methods.md) · [中文](../../Upstream/AzooKey.md)

[Maintenance process](Maintenance.md) · [SwiftPM manifest](../../../Package.swift) · [Resolved versions](../../../Package.resolved)

The [upstream review of 2026-12-19](Reviews/2026-12-19-azookey.md) records changes to numerals, era years, learning files, user word prefixes and the default dictionary, along with a comparison that replaces the dictionary on its own. The macOS replay and XCTest check both Contents/Resources and a flat directory inside the resource bundle, and use real kanji conversion to verify that the dictionary loads.

Since 2026-12-19 the azooKey source has lived in this repository: [Dependencies/AzooKey](../../../Dependencies/AzooKey/UPSTREAM.md) contains the four targets of upstream 2ded571. `Package.swift` compiles them directly, and the default dictionary is a git submodule pinned to the commit that upstream locks. This lets Vime change the converter's internals, for example to read whole sentences before they are mixed. When changing upstream code, record the reason and test for each change under "Changes to upstream code" in UPSTREAM.md, and migrate them one by one when upgrading. source_revision in Upstream.lock records the imported base, and upstream_diff.py --check verifies that it matches UPSTREAM.md. The resource bundle was renamed to `VimeEngine_KanaKanjiConverterModuleWithDefaultDictionary`; AzooKeyResources also accepts the old name. On Android, `scripts/sync_assets.sh` still looks for the dictionary in `.build/checkouts`. Once the engine is updated to this version, it has to read `engine/Dependencies/AzooKey/Sources/KanaKanjiConverterModuleWithDefaultDictionary` instead.

| Upstream change | Where it lives in Vime | What to check |
|---|---|---|
| Input, readings and clauses | [KeyboardSession](../../../Sources/VimeCore/Input/KeyboardSession.swift) | Kana, romaji, segment-by-segment selection, repeated backspace |
| Candidates, prediction and learning | [JapaneseCandidateEngine](../../../Sources/VimeCore/Candidates/Engine) | Dictionary evidence, user words, candidate order, remaining composition |
| Asynchronous conversion and the model | [JapaneseCandidateWorker](../../../Sources/VimeCore/Candidates/Engine/JapaneseCandidateWorker.swift), [V6](../../../Sources/VimeCore/Models/JapaneseLanguageModelV6.swift) | Cancellation, outdated callbacks, generation after a pause, scoring with and without the reading, and reuse of the prompt within a batch from da3d685 |
| Dictionary and emoji resources | [AzooKeyResources](../../../Sources/VimeCore/Candidates/Dictionary/AzooKeyResources.swift) | Resource directories, dictionary format, linking in the iOS keyboard extension, and the index derived for Android |

When upgrading, first check the Swift toolchain, transitive dependencies, licenses and whether it compiles for Android. The exact commit in SwiftPM and the resolved versions must match. Check that Android's scripts/sync_assets.sh and build_kana_index.py can still produce the dictionary and KanaReading.bin. Verify with everyday readings that kanji candidates really appear; for example, 「てんき」 should find 「天気」. Do not trust performance results when only kana fallbacks come back. For command-line replays on a Mac, watch the Contents/Resources level inside the resource bundle. Replay with and without left context, with the model on and off, and in temporary sessions with learning disabled and allowed.
