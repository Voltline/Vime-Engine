# Input flow and module responsibilities

[Documentation home](README.md) · [Host integration](Integration.md) · [Session interface](SessionABI.md) · [中文](../Architecture.md)

After the host sends a key press, the session may return edits first and publish candidates later. When tracking down a display or selection problem, first confirm the input generation, whether the candidates are ready, and which original index the selected item maps to. For how the two platforms were merged into this engine, see [History](History.md).

## What each layer does, seen through one selection

The user types `nihao` in full Pinyin and taps "你", which covers only `ni`. This changes state in three places.

1. The host receives an edit command to insert "你" and writes it to the document.
2. The session keeps the unconsumed `hao`, and the host shows it as the new preedit text. Here "你" is one Chinese character, but it consumed two letters of input.
3. The candidate area starts showing words for the suffix. Even if the first item of the new list is in the same place as the first item of the old one, the old button cannot select on behalf of the new one.

This depends on the dictionary providing a candidate for the prefix. When segment-by-segment commits go wrong, look at the committed text, the range of input consumed and the remaining preedit separately to tell which step failed.

```mermaid
flowchart TD
    A["Keyboard host · keys, cursor, text field policy"] --> B["KeyboardInputSession · main actor"]
    B --> C["ChineseInputSession"]
    B --> D["KeyboardSession"]
    B --> E["KoreanInputSession"]
    C --> F["Rime · schemas, lookup, sentence composition"]
    D --> G["azooKey · kana-kanji conversion"]
    E --> H["Composer, Korean lexicon"]
    F --> I["Each session combines candidates and builds display snapshots"]
    G --> I
    H --> I
    I --> J["Candidate strip and expanded panel"]
    J -->|"Select with a token"| B
    B -->|"Ordered edits and current preedit"| K["Host document"]
```

Chinese and Japanese can also call a model. Direct English input, English completion and glide typing come from session modes, shared components and the host working together; there is no separate `EnglishInputSession`.

## What a session delivers to the host

[KeyboardInputSession.swift](../../Sources/VimeCore/Input/KeyboardInputSession.swift) is the main-actor protocol shared by all three sessions. "Host" here means the client that receives key presses and actually operates the text field.

| Question | Read or call | Meaning |
| --- | --- | --- |
| What should the keyboard show? | `inputTraits` | The current language, available switches, punctuation, and the titles of Space and Return. Some language methods have default implementations |
| What is the user typing? | `raw`, `composition`, `markedText` | The raw input recorded by the session, the composed result, and the preedit sent to the text field. With live conversion, all three can differ |
| What can be tapped now? | `stripPresentations`, `candidatesAreCurrent` | The strip can show composition candidates, predictions after a commit, or other session items. The old list may stay visible until new results arrive |
| How are words fetched after expanding? | `setExpandedCandidates(_:)`, `candidateCount`, `candidatePage(offset:limit:)` | Change the number of candidates and fetch pages of the current list. After a prefix is confirmed, start again from the beginning of the new list |
| How is the input changed? | `type`, `backspace`, `space`, `enter`, `confirmAll`, `insertLiteral` | The current session interprets the key. Space, Return and confirm each have their own meaning in each language |
| What has been committed? | The returned `[KeyboardEdit]`, `onCommittedEdits` | Each commit arrives through only one of these paths. Execute every edit in order, including multiple insertions in one batch |
| What can still change? | `onCandidatesChange`, `markedText` | Read the current state again when notified. Even a key press that returns no edits can change the preedit and candidates |

### Three identifiers that are easy to confuse

- **Host generation.** The asynchronous `KeyboardCommitBatch.hostEpoch` identifies the host context in which the work started. After switching text fields, check the active session and generation before writing, so that text meant for the previous field does not end up in the next one.
- **Candidate selection token.** [CandidatePresentation](../../Sources/VimeCore/Candidates/CandidatePresentation.swift) hands the text, note, reading and `selectionToken` to the UI together. The token records the session, list generation, position and kind. The UI simply returns the token, and the session finds the original candidate. Identical text can come from different readings and consume a different number of keys.
- **Computation version.** Examples are `revision` for Japanese queries, and `era` and `sequence` for the Chinese inbox. They determine which background results still apply. Cancelling an outdated query affects only replaceable display results; ordered commits that have already been produced must still be processed one by one.

[KeyboardPreedit](../../Sources/VimeCore/Host/KeyboardPreedit.swift) expresses the host selection in UTF-16. Native UTF-8 offsets are checked against character boundaries before conversion. A candidate's `consumedInputCount` refers to the amount of input consumed, so do not build a host cursor offset from it. An emoji, for example, can take several UTF-16 code units.

## Chinese

### From layout to lookup

[ChineseInputSession](../../Sources/VimeCore/Chinese/ChineseInputSession.swift) manages the current input, candidate sources and commits. The input layout determines how key presses reach [RimeEngine](../../Sources/VimeCore/Chinese/RimeEngine.swift).

| Input method | Where keys are interpreted | What to watch when maintaining it |
| --- | --- | --- |
| Full Pinyin | [PinyinLeadingSyllable](../../Sources/VimeCore/Chinese/PinyinLeadingSyllable.swift), [FuzzyPinyin](../../Sources/VimeCore/Chinese/FuzzyPinyin.swift) | Syllable boundaries, separators, fuzzy-sound schemas and spelling correction |
| Nine-key | [NineKeyPinyin](../../Sources/VimeCore/Chinese/NineKeyPinyin.swift) | Digits can map to several readings. The letters the user has chosen are kept together with the remaining digits |
| Shuangpin, Bopomofo, Jyutping | [ChineseKeyedLayout](../../Sources/VimeCore/Chinese/ChineseKeyedLayout.swift) and each schema's implementation | The physical key, the schema code and the reading the user sees are represented separately |
| Cangjie, Quick, Wubi | Shape-code implementations of the same layout protocol | The mapping from keys to components, schema selection, and finding follow-up words by text |

When full Pinyin and nine-key expand their candidates, `leadingSyllables` lists matching items before corrected ones, `correctedLeadingSyllables` marks the corrected ones, and `currentLeadingSyllable` describes the reading in use. To select one, call `chooseLeadingSyllable(_:)`. This may fix the reading, rewrite the current spelling, or first commit a leading segment that is already settled. The host needs to handle both the returned edits and the refreshed candidates. To trace this, search for `leadingColumn` in the [ChineseInputSession implementation](../../Sources/VimeCore/Chinese/ChineseInputSession.swift).

### Command order and candidate ranking

Rime is initialized in the same process, and input commands run on a serial queue. The Chinese session handles input echo and engine results separately, so key presses can appear in the preedit first.

1. `enqueue` gives each command a sequence number, and results go into an inbox. `run` can wait for a command synchronously; `settle` is for operations that need earlier commands to finish.
2. `receive` consumes results of the current generation in order, collects every `commit`, and finally passes the latest state to `publish`. In background callbacks, `deliver` sends any edits that have not yet been picked up synchronously.
3. `publish` maps the syllables chosen by the user to Rime's original order. Display text, the form before simplification, whether the whole input is covered, user words, sentence flags and similar information affect later ranking and selection.
4. [ChineseCandidateRanking](../../Sources/VimeCore/Chinese/ChineseCandidateRanking.swift) reorders eligible complete candidates using context. For ordinary words this covers at most the first 8 items, or 16 for short abbreviations of 2–4 keys. A learned word in first place gives way only when the context clearly favors another word, and some conversions are protected. Sentence composition has its own budget. There are also separate paths for [spelling correction](../../Sources/VimeCore/Chinese/PinyinSpellingCorrection.swift), [sentence correction](../../Sources/VimeCore/Chinese/ChineseSentenceCorrection.swift) and [constrained generation](../../Sources/VimeCore/Chinese/ChineseConstrainedGeneration.swift).
5. Model results have a deadline. For Chinese, the first round waits 60 ms by default. If the current input is still valid, one late reordering is allowed, with a `lateWindow` of 300 ms. Once a list has been shown for longer than `stableAfter` (100 ms by default), late scoring and generation no longer change it. Spelling correction looks up words only after the list appears. It can join within `correctionsJoinWithin` (500 ms), but only from third place onward; the first two stay put. When investigating a change in the first candidate, distinguish the order first shown from the later order. Selection then follows the position map kept by the session.

After a commit, `commitWord` and `commitCode` can be used to request follow-up words. Shape-code input can look them up by text. Follow-up words and composition candidates use different kinds of selection token. Simplified and Traditional display involves both the schema and OpenCC, and reverse lookup also uses [Chinese reconversion](../../Sources/VimeCore/Chinese/ChineseReconversion.swift) and the [Pinyin lexicon](../../Sources/VimeCore/Chinese/ChinesePinyinLexicon.swift).

## Japanese

[KeyboardSession](../../Sources/VimeCore/Input/KeyboardSession.swift) keeps the raw keys, composition state, conversion range and commits that can be undone. Kana and romaji input both end up in the candidate conversion flow. `adjustConversionRange(by:)` changes the range being converted; after the leading segment is confirmed, the remaining reading continues to be processed.

- [JapaneseCandidateEngine](../../Sources/VimeCore/Candidates/Engine/JapaneseCandidateEngine.swift) calls azooKey and manages the conversion session and cache. [Source handling](../../Sources/VimeCore/Candidates/Engine/JapaneseCandidateEngine+Sources.swift) distinguishes whole segments, predictions and partial clauses, then adds user words, corrections and [supplementary candidates](../../Sources/VimeCore/Candidates/Engine/JapaneseCandidateEngine+Supplementary.swift). A [snapshot](../../Sources/VimeCore/Candidates/CandidateSnapshot.swift) keeps the information needed for commits and learning.
- In asynchronous mode, [JapaneseCandidateWorker](../../Sources/VimeCore/Candidates/Engine/JapaneseCandidateWorker.swift) runs the converter on `candidateQueue`, and the tokenizer and shared model on `modelQueue`. Request snapshots are passed between the queues. `KeyboardSession()` is synchronous by default; a host that needs asynchronous processing sets `asynchronousCandidates: true` explicitly.
- `CandidateRankingMode.engine` covers dictionary and preference ranking. `.languageModel` lets the model take part in the first reordering. [CandidateCompetitionPolicy](../../Sources/VimeCore/Candidates/Ranking/CandidateCompetitionPolicy.swift) picks complete readings that can be compared, and protects the user's preferred first candidate when the context matches. The first round currently considers at most 8 items, with an initial model window of 60 ms. On a cold start or timeout, dictionary results can be delivered first. In the current version, once the first list is published, the model does not reorder that round again for late scores.
- After a commit, [follow-up suggestions](../../Sources/VimeCore/Candidates/Ranking/PostCompositionSuggestions.swift) and related logic produce predictions. Starting new input invalidates the previous predictions. If a prediction is inserted by mistake, check `suggestionGeneration`, `isComposing` and the current input mode.

## Korean and English

[KoreanInputSession](../../Sources/VimeCore/Korean/KoreanInputSession.swift) publishes candidates synchronously on the main actor. Dubeolsik feeds letters directly to [HangulComposer](../../Sources/VimeCore/Korean/HangulComposer.swift). For Cheonjiin, [CheonjiinComposer](../../Sources/VimeCore/Korean/CheonjiinComposer.swift) first interprets strokes and repeated taps before composition. Backspace undoes one input step at a time: `ㅎㅏㄴㄱㅡㄹ` gives `한글`, and one backspace turns it into `한그`.

The active word stays in the preedit so that the [Korean lexicon](../../Sources/VimeCore/Korean/KoreanLexicon.swift) can offer completions and combinations of stems and particles, and the [corrector](../../Sources/VimeCore/Korean/KoreanErrorCorrector.swift) can handle letter-level mistakes. Space, punctuation, Return or a selection marks the commit boundary. The mapped lexicon can be released when switching languages.

For English, look at the relevant entry point. For direct input and language switching, see `activateEnglish` and `toggleEnglish` in each session. For contractions, see [EnglishContractions](../../Sources/VimeCore/Input/EnglishContractions.swift); for glide typing, [GlideTypingClassifier](../../Sources/VimeCore/Input/Glide/GlideTypingClassifier.swift); for English words typed on Korean keys, [KoreanEnglishWords](../../Sources/VimeCore/Korean/KoreanEnglishWords.swift). Wait until the word list has warmed up before checking completions; one empty list on a cold start does not prove that a word is missing.

## Learning and data

Words the user registers, learning records built up from typing, and the current session's cache have different lifetimes. Record all three separately when reproducing a problem.

| Path | Writing and undoing | Main entry points |
| --- | --- | --- |
| Chinese | Rime's user dictionary remembers words, and personal ranking records preferences in context. Skipping the first candidate, or deleting a word right after committing it, can count as negative feedback. The iOS keyboard merges words waiting to be imported or deleted; the app and the extension use separate databases | [ChineseLearnedWords](../../Sources/VimeCore/Chinese/ChineseLearnedWords.swift), [ChinesePersonalRankingCache](../../Sources/VimeCore/Chinese/ChinesePersonalRankingCache.swift) |
| Japanese | azooKey's learning and Vime's preferences are kept separately. Explicit selection, confirming a conversion and choosing a prediction carry different feedback weights. The document identifier, selection and text on both sides of the cursor are used to verify feedback | [CandidateLearningFeedback](../../Sources/VimeCore/Candidates/Learning/CandidateLearningFeedback.swift), [CandidatePreferenceMemory](../../Sources/VimeCore/Candidates/Learning/CandidatePreferenceMemory.swift) |
| Korean | Stores word frequencies and adjacent words. Deleting a word right away undoes what was just learned | [KoreanPersonalLearningStore](../../Sources/VimeCore/Korean/KoreanPersonalLearningStore.swift) |

The first time a Chinese word follows a given context, only a fingerprint and time are saved in the [first-occurrence table](../../Sources/VimeCore/Chinese/ChineseCollocationHistory.swift), which holds up to 16,384 entries. Only when it happens again does the pair enter the main ranking table, which holds up to 2,048. Negative feedback is stored separately. Clearing the ranking memory clears all three. Words learned by Rime are backed up and restored through a separate path.

`ChinesePersonalRanking.json` keeps the v1 format with a new optional field, `firstHits`. Old records are used as they are. When a write would exceed 512 KiB, the oldest first-occurrence records are dropped first, then the positive feedback with the lowest score after decay. If the user downgrades and an old client rewrites the file, the new field and any pairs beyond the old capacity are lost.

The [learning exclusion policy](../../Sources/VimeCore/Candidates/Learning/LearningExclusionPolicy.swift) controls learning, and the [prediction blocklist](../../Sources/VimeCore/Candidates/Learning/PredictionBlocklist.swift) controls suggestions. The host must also decide from the text field's policy whether the session may learn. Android rebuilds the session when private mode changes, so older requests in the queue keep the permissions they started with.

## Where to start when making a change

| Behavior you want to change | Look at first | What to verify |
| --- | --- | --- |
| The committed word differs from the one tapped | The [session protocol](../../Sources/VimeCore/Input/KeyboardInputSession.swift), and `chooseCandidate` in the session concerned | List refreshes, outdated tokens, the same text with different readings, prefix consumption |
| Extra or missing characters after a partial commit | [KeyboardHostConnection](../../Sources/VimeCore/Host/KeyboardHostConnection.swift), [KeyboardPartialCommitReceipt](../../Sources/VimeCore/Host/KeyboardPartialCommitReceipt.swift) | The order in which old marked text is replaced, the remaining preedit, and asynchronous batches |
| Ranking is inconsistent once the model is on | [Model implementations](../../Sources/VimeCore/Models), [candidate stage trace](../../Sources/VimeCore/Diagnostics/CandidatePipelineTrace.swift) | The initial word pool, whether the model took part, personalization, first and late results |
| Custom layout import, key hit testing, long-press symbols | The [keyboard file format](../../Sources/VimeCore/Preferences/KeyboardCustomKeyboard.swift), [key hit correction](../../Sources/VimeCore/UI/Keys/KeyHitCorrection.swift), [symbol variants](../../Sources/VimeCore/Input/SymbolVariants.swift) | Import identifiers, key output and layout coordinates. The client handles actual drawing and gestures |
