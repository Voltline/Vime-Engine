# Host integration, resources and verification

[Documentation home](README.md) · [Input flow](Architecture.md) · [C interface](SessionABI.md) · [中文](../Integration.md)

If you work on the iOS or Android client, start with [Using a published version](#using-a-published-version-in-a-client) and [Where resources go](#where-resources-go). For a new host, start with [the first session](#running-a-first-session). If candidates differ, follow [Verification and troubleshooting](#verification-and-troubleshooting) to check the version, input state and model.

## Setting up a development environment

The [package manifest](../../Package.swift) declares Swift tools 6.0, iOS 18 and macOS 15, and `VimeCore` uses the Swift 5 language mode. The commands below were verified on macOS with a Swift 6.4 toolchain. On the first run, SwiftPM downloads the external dependencies pinned in [Package.resolved](../../Package.resolved).

```sh
git clone -b dev https://github.com/Voltline/Vime-Engine.git
cd Vime-Engine
swift --version
swift test --disable-automatic-resolution -j 4
```

To check one area on its own, run `swift test --filter CompositionTests` or `swift test --filter HostAPITests` from the root. Use `dev` for day-to-day development and `main` for stable versions. When reproducing an experiment, record `git rev-parse HEAD`, because branch names move as development continues.

### Modules and dependencies

| Name | Purpose | Where it goes in the host |
| --- | --- | --- |
| `VimeCore` | Sessions, candidates, learning, models, settings, the edit protocol, and reusable key and symbol logic | The keyboard, and any app target that needs these features |
| [VimeDictionary](../../Sources/VimeDictionary/Dictionary.swift) | Brings in azooKey's default dictionary resources | On iOS, the keyboard extension links one copy |
| [VimeRime](../../Dependencies/VimeRime/Package.swift) | Exposes Rime, OpenCC and other native code through `CRime`. The subpackage also provides `vime-rime-build` | Chinese conversion and reading lookup |
| [VimeSentencePiece](../../Dependencies/VimeSentencePiece/Package.swift) | C++ tokenizer runtime with a C interface | Tokenization and token IDs for model input |
| [AndroidSupport](../../AndroidSupport/Package.swift) | Platform compatibility modules and `VimeMLRuntime` | Conditional dependency on Android. For its scope, see the [compatibility layer notes](../../AndroidSupport/Sources/AndroidShims/README.md) |

### Using a published version in a client

On `dev`, the iOS Xcode project pins a remote SwiftPM commit. If you only work on the client, restore the host resources as described in the iOS repository and open the project directly. The example below uses an older commit that has been verified. When integrating, replace the revision with the full commit hash of the version you want.

```swift
// Package.dependencies
.package(url: "https://github.com/Voltline/Vime-Engine.git",
         revision: "20a4b402e4195ecfac54604c7aa7c4ee0e16f64e")

// Target.dependencies
.product(name: "VimeCore", package: "Vime-Engine")
```

The root manifest declares the native targets directly. After changing the settings of a standalone subpackage, update the root manifest to match and run `python3 .github/check_manifest.py`. The iOS script `Scripts/prepare_engine.sh` is only for resource tools that need the source in a neighboring directory. To switch engine versions, run `python3 Scripts/engine_pin.py --update <full commit hash>`, then `python3 Scripts/engine_pin.py` to check that Packages/VimeEngine.revision, project.pbxproj and Package.resolved agree. To roll back, run the same command with the old hash. Versions from before remote SwiftPM also need the client project restored to its state at the time.

For Android, get the matching version manifest from [Vime-Android](https://github.com/Voltline/Vime-Android/tree/dev), set up the separate AAR key as described in its README, and run the commands below. Scripts in the Android repository handle both publishing and unpacking, and the GitHub prerelease is attached to the corresponding engine commit.

```sh
python3 scripts/engine_release.py fetch
./gradlew -PvimeEngineAar=locked :app:assembleDebug
```

When upgrading or rolling back, switch the Android version manifest, engine commit, source fingerprint and JNI code together, and fetch the AAR again with the key for that version.

## Running a first session

This example uses Korean to show one round of typing and one backspace. It only collects preedit changes and leaves out a real text field and candidate UI. Put it in a Swift target that links `VimeCore` and call `replayHangul()` on the main actor. The expected result is `["한글", "한그"]`.

```swift
import VimeCore

@MainActor
func replayHangul() -> [String] {
    let session: any KeyboardInputSession = KoreanInputSession()
    var frames: [String] = []
    let host = KeyboardHostConnection(
        setMarkedText: { text, _ in frames.append(text) },
        unmarkText: {},
        insertText: { _ in },
        deleteBackward: {}
    )

    func apply(_ edits: [KeyboardEdit]) {
        host.apply(edits, preedit: session.markedText)
        if !edits.isEmpty { session.didApplyEdits(edits) }
    }

    apply(session.type("ㅎㅏㄴㄱㅡㄹ"))
    apply(session.backspace())
    return frames
}
```

Both operations may return no edits; `host.apply(_:preedit:)` still updates the marked text. A real host connects the four closures to its text field and, as needed, provides cursor movement, line deletion and undo anchors. The empty closures here are only suitable for input that never commits.

### Extending to a real keyboard

1. **Create the session.** For Chinese, use `ChineseInputSession.bundled()`; if it returns `nil`, check `RimeData.bundle` first. For Japanese, you can use `KeyboardSession(asynchronousCandidates: true, memoryDirectoryURL: directory, permitsLearning: allowed)`. For Korean, use `KoreanInputSession()`. The public initializers take different parameters.
2. **Bind the document.** On the main actor, set `leftContextProvider`, and also `learningContextProvider` if learning feedback needs to be verified. Configure language, layout, ranking and prediction from the user's preferences, then call `prepareForInput()`. When a text field refuses to provide context, keep the state unknown; never treat unknown context as evidence that a commit was confirmed.
3. **Handle both output paths.** Execute edits returned from key methods immediately and in order. `onCommittedEdits` receives batches that arrive later; check the session identity and `hostEpoch`, then run them through the same function. After applying nonempty edits, call `didApplyEdits(_:)`. When applying a prefix commit, pass the remaining `markedText` to [KeyboardHostConnection](../../Sources/VimeCore/Host/KeyboardHostConnection.swift) along with the edits, so that a late unmark operation cannot commit the new suffix twice.
4. **Refresh the candidates.** Read the preedit and candidates after every operation. `onCandidatesChange` also reports asynchronous updates. When `publishesCandidatesSynchronously` is true, the callback may already have fired during the same key press, so UI refreshes can be merged. When the user taps a candidate, pass only the `selectionToken` held by that button to `chooseCandidate(_:)`. If the list is out of date or the token is missing, wait for new results.
5. **Change context.** Remove the old callbacks when switching sessions. When a new text field begins, call `reset(preservingContext: false)` to isolate its context. Report external cursor or document changes with `didApplyEdits([])`. Call `releaseLanguageModels()` when leaving a language, `releaseInactiveResources()` when resources are idle, and `handleMemoryPressure()` on a memory warning.

## Where resources go

Startup order affects how resources are found. [KeyboardResourceBundle](../../Sources/VimeCore/Input/KeyboardResourceBundle.swift) caches `keyboardResources` in a static property. On Android, configure the paths before touching a dictionary or creating a session. On iOS, the main bundle is used if it contains `KoreanLexicon.bin`; otherwise the engine looks for the embedded `VimeKeyboard.appex`, and finally falls back to the main bundle.

| Feature | Key resources or settings | What to check first if missing |
| --- | --- | --- |
| Chinese schemas, readings and Simplified/Traditional conversion | `RimeData.bundle`, with matching compiled schemas, dictionaries and conversion data | Whether `RimeEngine.bundledData` finds the directory. If full Pinyin works but one layout does not, check that the layout's schema was shipped |
| Japanese conversion | `Dictionary` and `EmojiDictionary` in `VimeEngine_KanaKanjiConverterModuleWithDefaultDictionary.bundle` (the old name `AzooKeyKanaKanjiConverter_…` also works) | The bundle name and letter case that [AzooKeyResources](../../Sources/VimeCore/Candidates/Dictionary/AzooKeyResources.swift) looks for, and the target it is actually embedded in |
| Korean, glide typing and English completion | `KoreanLexicon.bin`, `EnglishGlideLexicon.txt`, `PinyinGlideLexicon.txt` | The resource directory, the lexicon mapping, and whether asynchronous warm-up has finished |
| Smart ranking | `VimeChineseTokenizerV1.model` for Chinese, `VimeJapaneseTokenizerV6.model` for Japanese, and the matching models and indexes | Whether the model and tokenizer versions match, memory pressure, and the first-round time budget |
| Personalization and filtering | A writable user directory, `LearningExclusions.bin`, and the prediction blocklist for each language | Whether the text field allows learning, the current region policy, and whether the user directory and shared container are writable |

### iOS

Add the local package in Xcode. The app and the keyboard extension each link `VimeCore`; the extension also links `VimeDictionary`. The extension carries the prebuilt dictionaries and models. Small resources are read from each target's main bundle through `Bundle.sharedResources`. The host configures App Group access, data directories and the system text proxy.

For Chinese, the app and the extension each use their own Rime user directory. When the app changes the user dictionary, the change is handed to the keyboard through a pending file and merged there. If imported words do not show up as candidates, check the import record, when the merge happened, the current schema and the personal ranking data separately.

### Android

[EngineHost](../../Sources/VimeCore/Android/EngineHost.swift) is compiled under `os(Android)`. [HostABI](../../Sources/VimeCore/Android/HostABI.swift) provides the versioned C entry points. The client is responsible for JNI, packaging the shared library, unpacking resources and main-thread scheduling. The default build uses a pinned, encrypted AAR. Choose `source` mode only when debugging against engine source, and set `VIME_ENGINE_PATH` to the local engine package. Run the commands below from the parent directory of both repositories.

```sh
export ORG_GRADLE_PROJECT_vimeEngineAar=source
export VIME_ENGINE_PATH="$PWD/Vime-Engine"
cd Vime-Android
python3 scripts/verify_engine.py
python3 -B -m unittest discover -s scripts
```

The fingerprint covers the engine's build files. It leaves out the root `.github`, documentation, tests, build caches, SwiftPM lock files and similar. To reproduce a difference between platforms, also compare each host's dependency resolution and resource manifest. Review the actual differences before updating a pinned value.

**Call order**

1. After unpacking the resources, check that `vime_v1_version() == 1` and call `vime_v1_host_start`. Internally this runs `EngineHost.configure(data:resources:cache:)`; the three arguments point to the persistent data, resource bundle and cache directories. On Android, models are read from `model.vimeml` inside each `.mlmodelc` directory.
2. The start function creates `EngineHost` on the main actor and binds `onUpdate`. All later JNI calls go to `vime_v1_host_send`. Set `setPrivateInput(_:)` for the text field, then the language and layout. `startInput()` clears the previous field's left context, resets the session and warms up. Then update `setLeftContext(_:)` from the current cursor.
3. In `setMode(language:layout:)`, languages are encoded as Chinese 0, Japanese 1 and Korean 2. Chinese layouts 0 to 7 are full Pinyin, nine-key, Shuangpin, Bopomofo, Cangjie, Quick, Wubi and Jyutping. Pass layout 0 for Japanese and Korean.
4. Both the synchronous return value and `onUpdate` can carry edits. Apply edits to the text field in the order they arrive, and refresh the preedit. Only merge updates that are purely visual. Report external cursor changes with `hostChanged()`.

**Common JSON fields**

| Field | Meaning |
| --- | --- |
| `edits` | Ordered array. `{"insert":"你"}` inserts text, `{"delete":1}` deletes, `{"return":true}` presses Return, `{"move":-1}` moves horizontally. Paired insertions are split into an insertion and a move back. The current encoder leaves out vertical movement, whole-line deletion and undo commands |
| `composing`, `preedit` | Whether a composition is in progress, and the marked text to show. Update them even when the edit array is empty |
| `candidates` | At most 60 filtered items for the strip. Each has `text` and may have `note`, `ruby`, `correction`, `suggestion` or `late` |
| `stale` | When true, the list still belongs to the previous input. Ignore taps until the latest results arrive |
| `syllables`, `syllable`, `correctedSyllables` | The Chinese syllable list, the current item and the corrected items. Select with `chooseSyllable(_:)`, and update the highlight and text together when refreshing |
| `language`, `mode`, `traditional`, `space`, `enter` | The current session and how keys are displayed. Some fields exist only in certain modes |

The strip uses `select(_:exposure:)`. `exposure` is empty by default. Once the candidate strip has been still for 300 ms in the same text field, you can pass `{"visible":[indexes that are fully visible]}`, which the Fewer Distracting Corrections option uses to decide whether the user saw a correction. The `select` control command takes the same argument and returns the same value. After expanding, call [setExpanded(true) and expandedCandidates(limit:)](../../Sources/VimeCore/Android/EngineHost+Keyboard.swift), then select with `selectExpanded(_:)`. The two places cache their tokens separately. Each expanded query returns up to the given limit starting from position 0, so when the client raises the limit it should replace the results already shown. After an asynchronous refresh, do not apply the index of an old cell to the new list.

**Personalization options**

Three switches are passed as `bool` through `setPreferences` and are off by default: `vime.personalization.spelling`, `vime.personalization.corrections` and `vime.personalization.semantic`. Private text fields neither learn from nor use them. The `personalization` control command can be called from the settings page's thread and does not need the keyboard to be running:

| Argument | Returns |
| --- | --- |
| `{"op":"stats"}` | `{"counts":{name: integer}}`; for the names, see [PersonalizationMetrics](../../Sources/VimeCore/Personalization/PersonalizationMetrics.swift) |
| `{"op":"clearInterest"}` | `{"ok":true}`; clears only the interest profile |

On failure it returns `{"error":"personalization"}`.

On Android, `UserDefaults` is not written to disk. Spelling habits, the interest profile, clear requests and Japanese words waiting to be deleted are stored in `container/LearningState.plist` in the data directory; the client still passes the settings on every launch. Call `releaseInactiveResources` when the keyboard is dismissed; otherwise the last commit is not counted for learning.

## Full Pinyin glide typing

Include `PinyinGlideLexicon.txt` in the keyboard extension. Run `Scripts/build_pinyin_glide_lexicon.py --cache <cache> <output>` in the iOS repository to regenerate it from pinned public dictionaries. Each row contains a toneless spelling and a tab-separated frequency cost. Each spelling occurs once. Rime and session ranking retain control of homophones.

Check the host setting and `ChineseInputSession.acceptsPinyinGlide`. Warm up `GlideLexicon.pinyin.count` off the main thread. On lift, pass the path and key centers in the same coordinate system to `glidePinyin(_:layout:)`. Refresh marked text and candidates through `onCandidatesChange` and deliver commits through `onCommittedEdits`. Call `GlideLexicon.pinyin.release()` under memory pressure.

Each gesture appends one word. Space selects the lead and Backspace removes the last gesture. Tap abbreviations as usual. Gestures are decoded in order and input changes cancel pending results. Processing stays on the device and paths are never logged.

## Verification and troubleshooting

| Level | How to run | What it verifies |
| --- | --- | --- |
| Standalone package | `swift test` in the root | [Composition and lexicons](../../Tests/VimeCoreTests/CompositionTests.swift) and the [public interface](../../Tests/VimeCoreTests/HostAPITests.swift). Covers Bopomofo mapping, Korean backspace, English warm-up, custom keyboard files, symbols and calculation |
| Native Chinese | The `VimeRime` subpackage tests below | Real dictionaries, schemas, error tolerance and native interfaces. Export and timing tests are enabled with `VIME_DUMP` and `VIME_TIME` |
| Host | The client's simulator and device tests | Marked text, selection, resource delivery, time from key press to display, background switching, memory and learning persistence |

Run the following from the root of the engine repository. The example assumes that a neighboring iOS checkout already contains the prebuilt dictionaries.

```sh
export VIME_RIME_DATA="$PWD/../Vime/Shared/Resources/RimeData.bundle"
test -d "$VIME_RIME_DATA" && swift test --package-path Dependencies/VimeRime
```

[Swift tests](../../.github/workflows/tests.yml) runs the standalone package tests on pushes to `dev`, on pull requests to `dev` or `main`, and when triggered manually. The native subpackage and client tests must be run separately. Before following up on Rime or azooKey changes, read the [upstream handbook](Upstream/Maintenance.md). For the origins of the native dependencies, see [Rime sources and patches](../../Dependencies/VimeRime/UPSTREAM.md) and [SentencePiece sources](../../Dependencies/VimeSentencePiece/UPSTREAM.md). Resource tools such as `Scripts/vendor_rime.py` currently live in the iOS repository.

### The same keys give different results on the two platforms

First find **the first key press where the results differ**, and keep the state from that round and the one before. Reproduce the problem with made-up sample text so that you never need to collect real text field content.

1. Pin the engine commit, dependency locks, schema and dictionary versions. Record the layout, Simplified or Traditional output, fuzzy sounds, left and right context, model switches, learning state, time zone and region. Test first with an empty learning directory, then again with the same artificial learning samples.
2. After each key press, compare `raw`, `composition`, `markedText` and the committed edits. If they already differ here, check key mapping, composition boundaries and what the host writes back.
3. Turn the model off and compare the raw dictionary candidates, the range each one consumes and the filtered set. For missing words, check the dictionaries and schema first. Record the same text with different ranges as separate entries.
4. Turn the model on and capture both the first list shown and the stable list. Record the first candidate, the set and order of the top five, whether the model actually took part, and when candidates were cancelled. Treat cold start, warmed up and recovery from memory pressure as three separate states.
5. Select candidates with the same source and consumed range, and compare the edit sequence, the suffix, the next round of predictions and the preferences after a restart. If only the display differs, check the host's paging, filtering and the order in which asynchronous updates overwrite each other.

[KeyboardPerformance](../../Sources/VimeCore/Diagnostics/KeyboardPerformance.swift) defines stages such as candidate queueing, computation, publication and when the UI becomes interactive. Report cancelled requests separately from those that were published. [ChineseEvaluation](../../Sources/VimeCore/Diagnostics/ChineseEvaluation.swift) is available only in iOS builds with `VIME_EVAL` enabled; the client provides the evaluation transport and UI.
