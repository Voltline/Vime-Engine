#if canImport(CoreText)
import CoreText
#endif
import Foundation
import os

/// Pinyin input on librime behind the keyboard's session protocol.
///
/// Rime keeps state, so every command runs in order on the engine's queue and
/// none is dropped for a newer one. Results come back in that order: a state
/// replaces the shown preedit and candidates, and a commit goes to the host
/// exactly once, as a batch for commands that returned early or as the
/// returned edits for commands that wait (confirming, literals). Letters show
/// at once as an echo after the last preedit until Rime has processed them.
@MainActor
public final class ChineseInputSession: KeyboardInputSession {
    static let collapsedCandidateLimit = RimeEngine.candidateLimit
    static let expandedCandidateLimit = 300
    static let suggestionLimit = 12

    /// Whether the last generation looked for one more candidate (学习简拼与混拼).
    private var findsMore = false
    private var spellingFeatures: ChineseSpellingFeatures? {
        let (chosen, keys) = open
        guard keyed == nil, !nineKey, !hasCapitals, state.caret == nil, chosen.isEmpty else { return nil }
        return ChineseSpellingFeatures(letters: keys, preedit: state.preedit)
    }

    private let engine: RimeEngine
    /// The options in 个性化; nil while all are off.
    private var personalization: ChinesePersonalization?
    private var pendingField: String?
    private var pendingSkip: ChinesePersonalization.Skip?

    /// Turns the options in 个性化 on or off. `field` names the input field, or
    /// is nil where nothing may be learned.
    @_spi(Personalization) public func configurePersonalization(spelling: Bool, corrections: Bool, semantic: Bool,
        resetID: String?, semanticClearID: String?, defaults: UserDefaults, directory: URL,
        field: @escaping () -> String?) {
        let options = ChinesePersonalization.Options(spelling: spelling, corrections: corrections,
                                                     semantic: semantic, resetID: resetID, semanticClearID: semanticClearID)
        if let personalization, personalization.options == options { personalization.field = field; return }
        if let personalization {
            personalization.flushSemantic()
            lastCommitUndo = nil
            pendingSpelling = nil
        }
        pendingField = nil
        pendingSkip = nil
        personalization = engine.permitsLearning && (spelling || corrections || semantic)
            ? ChinesePersonalization(options: options, defaults: defaults, directory: directory, field: field) : nil
    }

    @_spi(Personalization) public var watchesCorrections: Bool { personalization?.options.corrections == true }
    /// Whether 按兴趣推荐简拼词 is on, and which clear request it follows.
    @_spi(Personalization) public var semanticOption: (on: Bool, clearID: String?) {
        (personalization?.options.semantic == true, personalization?.options.semanticClearID)
    }

    /// The preference holding the semantic profile's clear request.
    @_spi(Personalization) public nonisolated static let semanticClearKey = "m8.semantic.clearID"

    /// Removes the semantic nomination profile from `defaults` (the keyboard
    /// preference store), leaving every other kind of learning, and asks a
    /// keyboard still holding it to drop it when it next reads its options.
    @_spi(Personalization) public nonisolated static func clearSemanticProfile(in defaults: UserDefaults) {
        ChineseSemanticProfileStore.clear(in: defaults)
        defaults.set(UUID().uuidString, forKey: semanticClearKey)
    }

    /// Called immediately before the corresponding choice, after the host
    /// has verified stable visibility, scroll position and document identity.
    @_spi(Personalization) public func willChoose(_ token: CandidateSelectionToken, visible: [Int]) {
        guard let personalization, personalization.options.corrections, let document = personalization.field(),
              let menu = menu(for: token), let i = Self.skippable(menu),
              visible.contains(i), visible.contains(token.index), token.index > i,
              menu.firstIndex(where: { $0.source == .literal }) == token.index else { return }
        personalization.selection = (token, .init(kind: menu[i].source == .word ? .spelling : .sentence,
                                                  fingerprint: open.input.hashValue, document: document,
                                                  expected: menu[token.index].text))
    }

    /// The one correction in the list that the user could skip: second or
    /// third, and the only one. The host watches whether it stays in view.
    @_spi(Personalization) public func skippableCorrection(for token: CandidateSelectionToken) -> Int? {
        menu(for: token).flatMap(Self.skippable)
    }

    private struct MenuEntry {
        enum Source { case literal, engineCorrection, word, sentence, other }
        let text: String
        let source: Source
    }

    private static func skippable(_ menu: [MenuEntry]) -> Int? {
        let corrections = menu.indices.filter { [.engineCorrection, .word, .sentence].contains(menu[$0].source) }
        guard corrections.count == 1, (1...2).contains(corrections[0]), menu[corrections[0]].source != .engineCorrection
        else { return nil }
        return corrections[0]
    }

    private var rankingCache: ChinesePersonalRankingCache { injectedCache ?? .shared }

    private let injectedCache: ChinesePersonalRankingCache?
    private var learningCache: ChinesePersonalRankingCache? { engine.permitsLearning ? rankingCache : nil }
    private let inbox = RimeResultInbox()
    private let sessionID = UUID()
    public private(set) var hostEpoch = 0
    private var english = false
    private var state = RimeState()
    /// Letters typed but not yet processed by Rime.
    private var echo = ""
    /// The composition's letters as typed, capitals kept (Rime gets them in
    /// lowercase): those of the input, then the echo's; apostrophes left out.
    private var cased = ""
    /// Space came before the candidates were final; the first of them
    /// commits when they are.
    private var spaceWaits = false
    private var sent = 0
    private var scoreHistory = ChineseScoreHistory()
    private var scoreEdit: ChineseScoreHistory.Edit?

    private func clearScoreHistory() {
        scoreHistory = ChineseScoreHistory()
        scoreEdit = nil
    }
    private var received = 0
    /// Bumped by reset; results from before it are discarded.
    private var era = 0
    private var generation = 0
    private var presentations: [CandidatePresentation] = []
    /// Display order of the shown candidates, as indices into Rime's list.
    private var order: [Int] = []
    /// What each shown presentation is: Rime's candidate or a correction.
    private typealias Slot = ChineseCandidateList.Slot
    /// The user's phrases the open input spells; they show first.
    private var phrases: [ChineseUserPhrase] = []
    private var lexiconRevision: UInt64 = 0
    private let userDictionary: ChineseUserDictionaryStore
    private var slots: [Slot] = []
    private var shownCandidates: [RimeCandidate] = []
    /// Phrases for other spellings of the open input, when Rime reads it
    /// poorly (typos across syllables); shown second and third, never first.
    private var corrections: [(spelling: String, candidate: RimeCandidate)] = []
    private var correctionInput = ""
    private var correctionRequest: ChineseCandidateRanking.Request?
    /// The wait before corrections and generation start. They start at once:
    /// a later key cancels them, and results that come within `stableAfter`
    /// of the list read as part of it (13 Pro A/B 12-21: top-1 unchanged).
    static var pauseDelay: TimeInterval { EvalKnobs.value("zh.pauseDelayMs", default: 0) / 1000 }
    /// The model's sentence correction (ChineseSentenceCorrection), first
    /// among `corrections` while it stands; it leads the list when it won clearly.
    private var sentenceRequest: ChineseCandidateRanking.Request?
    private var sentenceInput = ""
    private var correctionLeads = false
    private var sentenceCorrection: (spelling: String, candidate: RimeCandidate)?
    private var sentenceLeads = false
    private var wordCorrections: [(spelling: String, candidate: RimeCandidate)] = []
    static let shownCorrections = 2
    /// Pause-triggered v2 task-mode whole-sentence generation (ChineseSentenceGeneration).
    private var generationRequest: ChineseCandidateRanking.Request?
    private var generationInput = ""
    private var generatedCandidates: [String] = []
    private var generatedLeads = false
    /// The leading generated sentence's model score, and whether the
    /// context it was scored under matches the correction's.
    private var generatedLeadScore: Double?
    /// How long a pause-triggered generation may run before being dropped; tests may widen it.
    var generationWindow = ChineseCandidateRanking.lateWindow
    var hasPendingGeneration: Bool { generationRequest != nil }
    var hasGeneratedCandidate: Bool { !generatedCandidates.isEmpty }
    /// The lead shown before a late correction lands, until the next list
    /// compares against it (LateCorrectionMark).
    private var leadBeforeLateCorrection: String?
    /// The mark on the corrected lead while the input stays the same.
    private var lateMark: (key: String, text: String, mark: LateCorrectionMark)?
    private static var lateMarkCount = 0
    /// Readings of the open input that keep letters no pinyin takes as typed
    /// (ChineseMixedInput), placed by `mixedPlacement`.
    private var mixed: [ChineseMixedInput.Option] = []
    private var mixedPlacement = ChineseCandidateList.MixedPlacement.none
    /// How the English dictionary writes the words looked up so far; one it
    /// does not list stands for itself.
    private var writtenWords: [String: String] = [:]
    /// The first reading is the last key's settled sentence with the rest
    /// converted after it (`ChineseCandidateRanking.stitchCost`).
    private var stitchedLead = false
    /// The candidates of the latest result on their way to the list.
    private var round: Round?
    /// What the shown list, or the one on its way, was made from.
    private var roundKey: RoundKey?
    /// A round shown without the model when it missed the window, and the
    /// commands sent then: its scores may still reorder that list once.
    private var late: (round: Round, sent: Int)?
    /// When the list for the current input first showed (uptime).
    private var listShownAt: TimeInterval?
    /// Changes that came after the list had been on screen for
    /// `stableAfter`, by source (eval counts).
    var lateUpdates: [String: Int] = [:]
    /// How long after a list shows it may still change (nil: always). Later
    /// corrections, generation and model scores are dropped, so a tap lands
    /// on the word the user aimed at.
    static var stableAfter: TimeInterval? {
        let ms = EvalKnobs.value("zh.freezeAfterMs", default: 100)
        return ms > 0 ? ms / 1000 : nil
    }

    /// How long after a list shows a spelling correction may still join it.
    /// Its lookups start after the list, so it often misses `stableAfter`;
    /// one that does goes third or later, and the first two words stay put.
    static let correctionsJoinWithin: TimeInterval = 0.5
    /// The first two words of the list a late correction joined.
    private var heldLead: (key: String, texts: [String])?

    // A test session can isolate filtering from the interactive tap deadline.
    var stabilityWindowOverride: TimeInterval?
    // Ranking probes count model calls before any asynchronous correction or generation.
    var schedulesPauseWork = true

    /// Whether a late change from `source` may still alter the shown list.
    private func allowsLateUpdate(_ source: String) -> Bool {
        let stableAfter = stabilityWindowOverride ?? Self.stableAfter
        guard let shown = listShownAt,
              ProcessInfo.processInfo.systemUptime - shown > (stableAfter ?? 0.15) else {
            lateUpdates["changed", default: 0] += 1
            return true
        }
        lateUpdates[source, default: 0] += 1
        if stableAfter == nil { lateUpdates["changed", default: 0] += 1 }
        return stableAfter == nil
    }

    private enum CorrectionArrival { case onTime, late, dropped }

    /// Whether a correction from `source` may join the shown list, and holds
    /// the list's first two words when it comes late.
    private func correctionArrival(_ source: String) -> CorrectionArrival {
        if stabilityWindowOverride == nil, let stableAfter = Self.stableAfter, let shown = listShownAt {
            let age = ProcessInfo.processInfo.systemUptime - shown
            if age > stableAfter, age <= Self.correctionsJoinWithin {
                lateUpdates["changed", default: 0] += 1
                lateUpdates[source + "Late", default: 0] += 1
                if heldLead?.key != openKey { heldLead = (openKey, presentations.prefix(2).map(\.text)) }
                return .late
            }
        }
        return allowsLateUpdate(source) ? .onTime : .dropped
    }

    /// How long a new list waits for the model; tests shorten it.
    var rankingWindow = ChineseCandidateRanking.window
    private var chineseModelEnabled = true
    var temporalPrior: ChineseTemporalPrior? = .bundled
    var temporalPriorDateProvider: () -> Date = Date.init
    private var temporalLeadIndex: Int?
    private let exclusions: LearningExclusionList
    private let exclusionsApply: () -> Bool
    private let blocklist: LearningExclusionList
    /// Whether the excluded-terms list applies, read once per composition.
    private var exclusionsActive: Bool
    private var expanded = false
    private var traditional = false
    private var taiwanTraditional = false
    private var fuzzyPinyin = FuzzyPinyin()
    /// Digits 2–9 spell pinyin (vime_t9); the reading shown comes from the
    /// lead candidate's spelling, and syllables are picked from the rail.
    private var nineKey = false
    /// The 双拼, 注音 or shape code layout in use; Rime's preedit then shows
    /// its keys, read back by the layout.
    private var keyed: (any ChineseKeyedLayout)?
    /// The layout a reconversion's pinyin set aside (ChineseInputSession+Reconversion).
    var reconversionLayout: ChineseReconversionLayout?
    /// Whether a correction shows the pinyin it was found by. Off by default.
    private var spellingHints = false
    /// Special conversion candidates (date/time/weekday/lunar) placed right after the lead candidate.
    private var specials: [ChineseSpecialConversions.Candidate] = []
    /// Local `v`-prefixed numeric buffer (bypasses Rime so digits/`.` compose RMB uppercase directly).
    private var vBuffer = ""
    /// Local alphanumeric literal buffer entered when typing ASCII digits mid-composition
    /// (e.g. `wozhengzaiceshi` + `123` -> `wozhengzaiceshi123`, or `我正在` + `ceshi` + `123` -> `我正在ceshi123`).
    /// Rime's session stays paused underneath so backspacing away the tail restores
    /// normal Chinese candidates (including any partial selection) immediately.
    private var literalBuffer: (base: String, tail: String)?
    private var literalText: String? { literalBuffer.map { $0.base + $0.tail } }
    private var specialDateFormat: ChineseSpecialConversions.DateFormat = .chinese
    private var specialTimeFormat: ChineseSpecialConversions.TimeFormat = .colon
    var specialConversionsNow: () -> Date = { Date() }
    /// Contact name candidates from iOS supplementary lexicon (placed after the 2nd candidate).
    private var contactCandidates: [String] = []
    /// Emoji for the lead word (开心 → 😄), shown fourth and on.
    private var emojiCandidates: [String] = []
    /// Next-word suggestions: dictionary phrases that begin with the word
    /// just committed, shown in the strip while nothing is composing.
    private var suggestionsEnabled = true
    private var suggestions: [RimeContinuation] = []
    private var suggestionPresentations: [CandidatePresentation] = []
    /// Bumped whenever suggestions go away, so late lookups are dropped.
    private var suggestionGeneration = 0
    /// The last word of the latest commit, until suggestions are asked for it.
    private var pendingContinuation: (word: String, code: String)?
    /// The last thing that reached the host was a Rime commit, so BackSpace
    /// deleting it also takes back what Rime learned from it.
    private var commitIsForgettable = false
    private var pendingSpelling: ChineseSpellingFeatures?
    private var pendingMetrics: PersonalizationMetrics?

    // Snapshot one menu at acceptance. Only persist it after the existing undo
    // and document checks. Refreshes and abandoned prefixes do not count.
    private func optionSample(at index: Int, tap: Bool) -> PersonalizationMetrics? {
        guard let personalization, pendingField != nil, engine.permitsLearning, !english, !traditional,
              !pendingCommitInput.isEmpty, slots.indices.contains(index), state.caret == nil else { return nil }
        var sample = PersonalizationMetrics()
        sample.count(.kept)
        if tap { sample.count(.taps) }
        // A shown semantic swap is compared as the list it replaced.
        let swap = personalization.semanticSwap.flatMap { $0.after == order ? $0 : nil }
        if let swap, case .rime(let i) = slots[index], i == swap.nominee { sample.count(.semanticChosen) }
        if personalization.options.spelling, findsMore {
            sample.count(.expanded)
            if let extra = personalization.extraIndex, slots.contains(.generated(extra)) {
                sample.count(.extraOffered)
                if slots[index] == .generated(extra) { sample.count(.extraChosen) }
            }
        }
        if personalization.options.corrections, slots.count > 1 {
            if personalization.deferred {
                sample.count(.correctionSecond)
                sample.count(.deferred)
                if index == 1 { sample.count(.choseLiteral) }
                if index == 2 { sample.count(.choseDeferred) }
            } else if case .correction = slots[1] { sample.count(.correctionSecond) }
        }
        return sample
    }

    private func captureSpelling(at index: Int, tap: Bool = false) {
        pendingField = personalization?.field()
        if personalization != nil { pendingMetrics = optionSample(at: index, tap: tap) }
        guard personalization?.options.spelling == true, pendingField != nil,
              engine.permitsLearning, !english, !traditional,
              !pendingCommitInput.isEmpty, slots.indices.contains(index) else { return }
        switch slots[index] {
        case .rime(let source):
            guard shownCandidates.indices.contains(source), !shownCandidates[source].correction,
                  !shownCandidates[source].completion else { return }
        case .generated: break
        default: return
        }
        pendingSpelling = spellingFeatures
    }
    /// Open pinyin input snapshot captured right before a candidate commit.
    private var pendingCommitInput = "" {
        didSet { pendingSpelling = nil; pendingField = nil; pendingSkip = nil; pendingMetrics = nil }
    }
    /// Tracks immediate backspaces after a commit to record negative feedback.
    private var lastCommitUndo: (document: String?, prevText: String, input: String, text: String, at: TimeInterval, deletes: Int, spelling: ChineseSpellingFeatures?, field: String?, skip: ChinesePersonalization.Skip?, metrics: PersonalizationMetrics?)?
    /// Opt-in profiling only (nil otherwise): when the latest key was typed,
    /// until its candidates show, and when the waiting for the model began.
    private var inputStartedAt: TimeInterval?
    private var typedAt: TimeInterval?
    private var rankingStartedAt: TimeInterval?
    private var roundPreparationStartedAt: TimeInterval?
    public private(set) var candidateInitialRequestStartedAt: TimeInterval?

    public var onCandidatesChange: (() -> Void)?
    public var onCommittedEdits: ((KeyboardCommitBatch) -> Void)?
    public var leftContextProvider: (() -> String?)?
    /// The message just sent from this field (KeyboardSentMessage), which the
    /// first sentence of the next message is generated after.
    var sentMessageProvider: () -> String? = { KeyboardSentMessage.shared.text() }
    /// The skin tone last chosen for each emoji (KeyboardPreferences.emojiTones),
    /// which the word's emoji show in, as the emoji panel does.
    public var emojiTonesProvider: () -> [String: String] = { [:] }
    public var learningContextProvider: (() -> KeyboardLearningContext?)?

    init(engine: RimeEngine, exclusions: LearningExclusionList = .shared,
         exclusionsApply: @escaping () -> Bool = { LearningExclusionPolicy.isActive() },
         blocklist: LearningExclusionList = PredictionBlocklist.shared,
         userDictionary: ChineseUserDictionaryStore = ChineseUserDictionaryStore(),
         learningCache: ChinesePersonalRankingCache? = nil) {
        injectedCache = learningCache
        self.engine = engine
        self.userDictionary = userDictionary
        self.exclusions = exclusions
        self.exclusionsApply = exclusionsApply
        self.blocklist = blocklist
        exclusionsActive = exclusionsApply()
    }

    /// The bundled pinyin data with the user dictionary in the App Group, or
    /// nil when this build carries no Rime data.
    public static func bundled() -> ChineseInputSession? {
        guard let data = RimeEngine.bundledData else { return nil }
        // Read the emoji tables off the main thread before the first word needs them.
        DispatchQueue.global(qos: .utility).async { _ = (ChineseEmoji.simplified.count, ChineseEmoji.traditional.count, ChineseEmoji.pinyin.count) }
        let directory = userDirectory()
        // Only the keyboard's dictionary takes the app's changes.
        let learned = Bundle.main.bundleURL.pathExtension == "appex" ? ChineseLearnedWords.shared() : nil
        return ChineseInputSession(engine: RimeEngine(data: data, userDirectory: directory, learnedWords: learned.map {
            ChineseLearnedWords(userDirectory: directory, pendingDirectory: $0.pendingDirectory, defaults: $0.defaults)
        }))
    }

    /// The keyboard extension owns the learned dictionary in the App Group.
    /// The app keeps its own, so two processes never write one database.
    nonisolated static func userDirectory() -> URL {
        let local = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        guard Bundle.main.bundleURL.pathExtension == "appex" else {
            return local.appendingPathComponent("Vime/RimeApp", isDirectory: true)
        }
        let root = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: KeyboardPreferences.appGroup) ?? local
#if DEBUG && targetEnvironment(simulator)
        // Installed-extension UI tests use their own dictionary, never normal history.
        if let id = UserDefaults(suiteName: KeyboardPreferences.appGroup)?.string(forKey: "VimeExtensionLearningTestID"),
           let uuid = UUID(uuidString: id) {
            return root.appendingPathComponent("Vime/Testing/Rime/" + uuid.uuidString, isDirectory: true)
        }
#endif
        return root.appendingPathComponent("Vime/Rime", isDirectory: true)
    }

    // MARK: State

    public var inputTraits: KeyboardInputTraits {
        KeyboardInputTraits(language: english ? .english : .chinese, modeLabel: traditional ? "繁" : "简",
            alternateLanguage: english ? .chinese : .english,
            supportsPrimaryVariant: !english, traditionalChinese: traditional,
            primaryVariantAccessibilityLabel: KeyboardInputTraits.Titles.switchScript,
            // 微软 and 搜狗 双拼 type ing on the semicolon (the iPad's full layout has one).
            compositionInputSymbols: (keyed as? ShuangpinScheme)?.usesSemicolon == true ? ["'", ";"] : ["'"],
            comma: english ? "," : "，", period: english ? "." : "。",
            compositionSpaceTitle: english ? KeyboardInputTraits.Titles.confirm : nil)
    }
    public var isComposing: Bool { literalBuffer != nil || !vBuffer.isEmpty || state.isComposing || !echo.isEmpty }
    public private(set) var suppressesEnglishCompletions = false
    public var composition: String { markedText?.text ?? "" }
    public var raw: String {
        if let text = literalText { return text }
        return !vBuffer.isEmpty ? vBuffer : (isComposing ? state.input + echo : "")
    }
    /// Rime separates syllables with a space; a full space reads as a gap
    /// between words, so the preedit shows a narrow one instead.
    static let syllableGap = "\u{2006}"

    public var markedText: KeyboardPreedit? {
        guard let caret = state.caret, let layout = caretLayout,
              let stop = layout.stops.first(where: { $0.key == caret }),
              let preedit = KeyboardPreedit(text: layout.text, selectedRange: NSRange(location: stop.display, length: 0))
        else { return plainMarkedText }
        return preedit
    }

    /// The marked text with the caret at its end.
    private var plainMarkedText: KeyboardPreedit? {
        if let text = literalText { return KeyboardPreedit(text: text) }
        if !vBuffer.isEmpty { return KeyboardPreedit(text: vBuffer) }
        guard isComposing else { return nil }
        if nineKey {
            let (chosen, input) = open
            let reading = NineKeyPinyin.reading(of: input, hint: state.candidates.first?.comment)
            return KeyboardPreedit(text: chosen + reading.joined(separator: Self.syllableGap) + echo)
        }
        if let keyed {
            let (chosen, rest) = Self.unchosen(state, keys: true).map { ($0.chosen, String(state.preedit.dropFirst($0.chosen.count))) }
                ?? ("", state.preedit.isEmpty ? state.input : state.preedit)
            let displayedEcho = (keyed as? ChineseShapeLayout)?.display(code: echo) ?? echo
            // 双拼 keys that spell no syllables (an English word, mostly)
            // show as typed rather than read as broken pinyin.
            if let shuangpin = keyed as? ShuangpinScheme, let typed = shuangpinTypedKeys,
               shuangpin.syllables(ofKeys: typed.rest.lowercased()) == nil {
                return KeyboardPreedit(text: typed.chosen + typed.rest + echo)
            }
            return KeyboardPreedit(text: chosen + keyed.readings(ofPreedit: rest).joined(separator: Self.syllableGap) + displayedEcho)
        }
        // Rime's 拆字 preedit leaves out the u prefix; the letters show as typed.
        let text = Self.recased(state.preedit.isEmpty || isRadicalLookup ? state.input : state.preedit, as: casedInput)
        return KeyboardPreedit(text: text.replacingOccurrences(of: " ", with: Self.syllableGap) + echo)
    }
    // A supplementary lexicon can be replaced or disabled while a list is
    // visible. Rebuild stale entries before display or selection. Old tokens
    // then fail the ordinary generation check instead of selecting a new row.
    private func refreshRemovedEntries() {
        guard isComposing, candidatesAreCurrent, literalBuffer == nil, vBuffer.isEmpty,
              state.caret == nil, !phrases.isEmpty || !contactCandidates.isEmpty,
              lexiconRevision != ChineseSystemLexicon.revision else { return }
        show(shownCandidates, order: order)
    }

    public var candidatePresentations: [CandidatePresentation] {
        refreshRemovedEntries()
        return isComposing ? presentations : []
    }
    public var stripPresentations: [CandidatePresentation] { isComposing ? candidatePresentations : suggestionPresentations }
    public var showsStrip: Bool { !stripPresentations.isEmpty }
    /// Rime's words as shown, in order, without emoji, corrections or other
    /// slots (tests and offline checks).
    var shownWords: [String] {
        slots.compactMap { if case .rime(let i) = $0 { shownCandidates[i].text } else { nil } }
    }
    var suggestionTexts: [String] { isComposing ? [] : suggestionPresentations.map(\.text) }
    /// Old candidates stay visible while commands run but cannot be chosen.
    public var candidatesAreCurrent: Bool { literalBuffer != nil || !vBuffer.isEmpty || (received == sent && round == nil) }
    public var selectedIndex: Int? { nil }
    public var candidateResultReadyAt: TimeInterval? { nil }

    // MARK: Commands

    private static func isEnglishWordText(_ text: String) -> Bool {
        !text.isEmpty && text.allSatisfy { $0.isLetter || $0.isNumber || $0 == "'" }
    }

    private static func isASCIIDigits(_ text: String) -> Bool {
        !text.isEmpty && text.unicodeScalars.allSatisfy { ("0"..."9").contains($0) }
    }

    private static func isAlphanumericLiteralInput(_ text: String) -> Bool {
        !text.isEmpty && text.unicodeScalars.allSatisfy {
            ("0"..."9").contains($0) || ("a"..."z").contains($0) || ("A"..."Z").contains($0)
        }
    }

    public func acceptsCompositionSymbol(_ text: String) -> Bool {
        guard !english else { return false }
        // In 双拼 v types zh, and in 注音 ㄒ.
        let candidateBuffer = !vBuffer.isEmpty ? vBuffer : (raw == "v" && keyed == nil ? "v" : "")
        if ChineseSpecialConversions.canAppendToVBuffer(candidateBuffer, text: text) { return true }
        if literalBuffer != nil {
            return Self.isAlphanumericLiteralInput(text)
        }
        guard !nineKey, vBuffer.isEmpty, isComposing else { return false }
        return Self.isASCIIDigits(text)
    }

    // MARK: Full-pinyin glides

    private typealias GlideOption = (spelling: String, candidate: RimeCandidate)
    private struct GlideWord {
        let prefix: String
        let input: String
        let alternatives: [GlideOption]
    }
    private var glideWords: [GlideWord] = []
    private var glideJobs: [ChineseCandidateRanking.Request] = []
    private var glideSpace = false
    // Space confirms the pending gesture. Later input belongs to the next
    // composition and must not cancel the confirmed one.
    private enum FollowingInput {
        case text(String)
        case glide([CGPoint], GlideTypingClassifier.Layout, GlideLexicon)
        case space
    }
    private var followingInput: [FollowingInput] = []
    private static let glideQueue = DispatchQueue(label: "Vime.PinyinGlide", qos: .userInitiated)

    /// Let Delete cancel a gesture even before there is marked text.
    public var hasPendingGlide: Bool { !glideJobs.isEmpty }

    public var acceptsPinyinGlide: Bool {
        !english && !nineKey && keyed == nil && state.caret == nil && open.chosen.isEmpty
            && literalBuffer == nil && vBuffer.isEmpty && !hasCapitals && !isRadicalLookup
            && reconversionLayout == nil && !spaceWaits
    }

    /// Decode off the keyboard thread. Each gesture owns one cancellable queue entry.
    public func glidePinyin(_ points: [CGPoint], layout: GlideTypingClassifier.Layout) {
        glidePinyin(points, layout: layout, lexicon: .pinyin)
    }

    func glidePinyin(_ points: [CGPoint], layout: GlideTypingClassifier.Layout, lexicon: GlideLexicon) {
        guard acceptsPinyinGlide, points.count >= 2 else { return }
        if glideSpace {
            followingInput.append(.glide(points, layout, lexicon))
            return
        }
        let job = ChineseCandidateRanking.Request(deadline: .infinity)
        glideJobs.append(job)
        Self.glideQueue.async { [weak self] in
            guard !job.isCancelled else { return }
            let start = KeyboardPerformance.start()
            let paths = GlideTypingClassifier(layout: layout, lexicon: lexicon).pinyinCandidates(for: points)
            KeyboardPerformance.record(.glideRecognition, since: start)
            DispatchQueue.main.async { [weak self] in
                guard let self, !job.isCancelled else { return }
                self.decodedGlides.append(paths.map(\.text))
                self.startNextGlide()
            }
        }
    }

    private var decodedGlides: [[String]] = []
    private var lookingUpGlide = false

    private func cancelGlides() {
        glideJobs.forEach { $0.cancel() }
        glideJobs.removeAll()
        decodedGlides.removeAll()
        followingInput.removeAll()
        lookingUpGlide = false
        glideSpace = false
    }

    private func startNextGlide() {
        guard !lookingUpGlide, let job = glideJobs.first, let paths = decodedGlides.first else { return }
        guard acceptsPinyinGlide else { cancelGlides(); return }
        lookingUpGlide = true
        let prefix = raw
        let boundary = prefix.isEmpty || prefix.hasSuffix("'") ? "" : "'"
        let inputs = paths.map { prefix + boundary + $0 }
        engine.lookUp(inputs, limit: 4, isCancelled: { job.isCancelled }) { [weak self] rows in
            MainActor.assumeIsolated {
                guard let self, self.glideJobs.first === job else { return }
                var seen = Set<String>()
                let options: [GlideOption] = rows.compactMap { row in
                    guard let candidate = row.candidates.first(where: {
                        $0.coversInput && !$0.genuine.isEmpty && !$0.correction
                            && !self.blocklist.matches($0.genuine) && !self.blocklist.matches($0.text)
                            && LearningExclusionPolicy.allowsLearning($0.genuine, active: self.exclusionsActive, list: self.exclusions)
                    }), seen.insert(candidate.text).inserted else { return nil }
                    return (row.spelling, candidate)
                }
                self.rankGlide(options, prefix: prefix, job: job)
            }
        }
    }

    /// Preserve the geometric lead. Let the usual session rank its homophones.
    /// Only reorder other spellings, with the same deadline as a normal key.
    private func rankGlide(_ options: [GlideOption], prefix: String, job: ChineseCandidateRanking.Request) {
        guard usesModel, options.count > 2 else { finishGlide(options, prefix: prefix, job: job); return }
        let request = ChineseCandidateRanking.Request(deadline: ProcessInfo.processInfo.systemUptime + rankingWindow)
        DispatchQueue.main.asyncAfter(deadline: .now() + rankingWindow) { [weak self] in
            request.cancel()
            self?.finishGlide(options, prefix: prefix, job: job)
        }
        ChineseCandidateRanking.score(options.map { $0.candidate.genuine }, context: generationContext,
                                       request: request) { [weak self] scores in
            guard let self, self.glideJobs.first === job else { return }
            guard let scores, !request.isCancelled else {
                self.finishGlide(options, prefix: prefix, job: job)
                return
            }
            let order = options.indices.dropFirst().sorted { a, b in
                guard scores[a] != scores[b] else { return a < b }
                return scores[a] > scores[b]
            }
            self.finishGlide([options[0]] + order.map { options[$0] }, prefix: prefix, job: job)
        }
    }

    private func finishGlide(_ options: [GlideOption], prefix: String, job: ChineseCandidateRanking.Request) {
        guard glideJobs.first === job else { return }
        guard acceptsPinyinGlide, raw == prefix else { cancelGlides(); return }
        glideJobs.removeFirst()
        decodedGlides.removeFirst()
        lookingUpGlide = false
        if let best = options.first {
            let word = GlideWord(prefix: prefix, input: best.spelling, alternatives: Array(options.dropFirst()))
            glideWords.append(word)
            let edits = typeLetters(String(best.spelling.dropFirst(prefix.count)))
            if !edits.isEmpty { onCommittedEdits?(.init(hostEpoch: hostEpoch, edits: edits)) }
            announceCandidates()
        }
        if glideJobs.isEmpty && glideSpace {
            glideSpace = false
            let next = followingInput
            followingInput.removeAll()
            let epoch = hostEpoch
            var edits = space()
            if !next.isEmpty {
                if spaceWaits { edits += commitWaitingSpace() }
                edits += settle()
            }
            if !edits.isEmpty { onCommittedEdits?(.init(hostEpoch: epoch, edits: edits)) }
            for input in next {
                guard hostEpoch == epoch else { return }
                switch input {
                case .text(let text): edits = type(text)
                case .space: edits = space()
                case let .glide(points, layout, lexicon):
                    glidePinyin(points, layout: layout, lexicon: lexicon)
                    continue
                }
                if !edits.isEmpty { onCommittedEdits?(.init(hostEpoch: epoch, edits: edits)) }
            }
        }
        startNextGlide()
    }

    /// Where each letter of the composition was touched (ChineseTouchEvidence).
    private(set) var touchEvidence = ChineseTouchEvidence()

    /// The touch of the letter about to be typed, set by the keyboard as the
    /// tap ends: per neighbouring letter, log P(touch | neighbour) − log
    /// P(touch | letter). Only the next `type` of that same letter takes it.
    public var pendingTouch: (letter: Character, odds: ChineseTouchEvidence.Odds)?

    /// A tapped letter with its touch evidence (eval clients).
    public func type(_ text: String, touch: ChineseTouchEvidence.Odds?) -> [KeyboardEdit] {
        pendingTouch = touch.flatMap { odds in text.first.map { ($0, odds) } }
        return type(text)
    }

    public func type(_ text: String) -> [KeyboardEdit] {
        let touch = pendingTouch.flatMap { String($0.letter) == text ? $0.odds : nil }
        pendingTouch = nil
        let before = isComposing ? raw : ""
        let edits = typeUntouched(text)
        if text.count == 1, let letter = text.first, raw == before + text {
            touchEvidence.append(letter, odds: touch, after: before)
        } else {
            touchEvidence.reset()
        }
        return edits
    }

    private func typeUntouched(_ text: String) -> [KeyboardEdit] {
        if glideSpace { followingInput.append(.text(text)); return [] }
        cancelGlides()
        return typeLetters(text)
    }

    private func typeLetters(_ text: String) -> [KeyboardEdit] {
        if let edits = typeEndingReconversion(text) { return edits }
        clearSuggestions()
        if english {
            commitIsForgettable = false
            pendingCommitInput = ""
            lastCommitUndo = nil
            if literalBuffer != nil || !vBuffer.isEmpty {
                let edits = literalBuffer != nil ? commitLiteralBuffer() : commitVBuffer(lead: false)
                suppressesEnglishCompletions = Self.isEnglishWordText(text)
                return edits + [.insert(text)]
            }
            if isComposing {
                let edits = commitTyped()
                suppressesEnglishCompletions = Self.isEnglishWordText(text)
                return edits + [.insert(text)]
            }
            if !Self.isEnglishWordText(text) { suppressesEnglishCompletions = false }
            return settle() + [.insert(text)]
        }
        resolvePendingCommitUndo(allowNegative: true)
        // `v` numeric mode (bypasses Rime so digits/`.` build RMB uppercase candidates directly).
        if !vBuffer.isEmpty {
            if ChineseSpecialConversions.canAppendToVBuffer(vBuffer, text: text) {
                vBuffer += ChineseSpecialConversions.normalizedVCharacter(text)
                refreshVBufferCandidates()
                return []
            }
            let committed = commitVBuffer(lead: false)
            return committed + type(text)
        }
        if raw == "v", keyed == nil, ChineseSpecialConversions.canAppendToVBuffer("v", text: text) {
            let edits = run(.clear)
            vBuffer = "v" + ChineseSpecialConversions.normalizedVCharacter(text)
            refreshVBufferCandidates()
            return edits
        }
        // Alphanumeric literal buffer (entered by typing ASCII digits mid-composition).
        if var literal = literalBuffer {
            if Self.isAlphanumericLiteralInput(text) {
                literal.tail += text
                literalBuffer = literal
                refreshLiteralBufferCandidates()
                return []
            }
            let committed = commitLiteralBuffer()
            return committed + insertLiteral(text)
        }
        // 粵拼 reads the digits 1 to 6 after a syllable as its tone.
        let jyutpingTone = isComposing && keyed is Jyutping ? Jyutping.toneKeys(for: text) : nil
        if !nineKey, isComposing, jyutpingTone == nil, Self.isASCIIDigits(text) {
            let edits = spaceWaits ? commitWaitingSpace() : settle()
            guard isComposing else { return edits + insertLiteral(text) }
            round?.cancel()
            round = nil
            dropLate()
            cancelSentenceGeneration()
            commitIsForgettable = false
            pendingCommitInput = ""
            lastCommitUndo = nil
            literalBuffer = (base: typedLiteralBase, tail: text)
            refreshLiteralBufferCandidates()
            return edits
        }
        // A capital composes too, never as pinyin: it stays as typed (ChineseMixedInput).
        // A keyed layout (双拼, 注音) types its own codes only.
        let rimeText: String?
        if let keyed {
            rimeText = text == "'" && isComposing ? text : jyutpingTone ?? keyed.rimeKeys(for: text)
                // The semicolon is a final's key (微软 ing), never a syllable's start.
                .flatMap { $0 == ";" && !isComposing ? nil : $0 }
        } else {
            let pinyin = text.unicodeScalars.allSatisfy {
                ("a"..."z").contains($0) || ("A"..."Z").contains($0) || ($0 == "'" && isComposing)
                    || (nineKey && ("2"..."9").contains($0))
            }
            rimeText = pinyin ? text.lowercased() : nil
        }
        guard let rimeText, !text.isEmpty else { return insertLiteral(text) }
        let edits = spaceWaits ? commitWaitingSpace() : []
        commitIsForgettable = false
        pendingCommitInput = ""
        lastCommitUndo = nil
        if let typedAt {
            KeyboardPerformance.record(received != sent ? .chineseSupersededAwaitingRime
                : round != nil ? .chineseSupersededAwaitingModel : .chineseSupersededOther, since: typedAt)
        }
        inputStartedAt = KeyboardPerformance.start()
        typedAt = inputStartedAt
        if let caret = state.caret, echo.isEmpty {
            // Typed inside the input: no echo to show at the end, Rime inserts at its caret.
            let at = Self.letters(String(state.input.prefix(caret))).count
            cased.insert(contentsOf: text.filter { $0 != "'" }, at: cased.index(cased.startIndex, offsetBy: min(at, cased.count)))
            return edits + run(.type(rimeText))
        }
        echo += text
        cased += text.filter { $0 != "'" }
        enqueue(.type(rimeText), echo: text.count)
        return edits
    }

    public func backspace() -> [KeyboardEdit] {
        clearSuggestions()
        spaceWaits = false
        if !vBuffer.isEmpty {
            vBuffer.removeLast()
            refreshVBufferCandidates()
            return []
        }
        if var literal = literalBuffer {
            if !literal.tail.isEmpty { literal.tail.removeLast() }
            if literal.tail.isEmpty {
                literalBuffer = nil
                show(shownCandidates, order: order)
            } else {
                literalBuffer = literal
                refreshLiteralBufferCandidates()
            }
            return []
        }
        if glideSpace, !followingInput.isEmpty {
            followingInput.removeLast()
            return []
        }
        if let job = glideJobs.popLast() {
            job.cancel()
            glideSpace = false
            if decodedGlides.count > glideJobs.count { decodedGlides.removeLast() }
            if glideJobs.isEmpty { lookingUpGlide = false }
            return []
        }
        if let word = glideWords.last, !english, state.caret == nil, raw == word.input {
            glideWords.removeLast()
            return run(word.prefix.isEmpty ? .clear : .setInput(word.prefix))
        }
        if let caret = state.caret, isComposing, echo.isEmpty {
            guard caret > 0 else { return [] }
            let before = state.input[state.input.index(state.input.startIndex, offsetBy: caret - 1)]
            let at = Self.letters(String(state.input.prefix(caret))).count
            if before != "'", at > 0, at <= cased.count { cased.remove(at: cased.index(cased.startIndex, offsetBy: at - 1)) }
            return run(.backspace)
        }
        if isComposing { enqueue(.backspace); return [] }
        let edits = settle()
        if isComposing { enqueue(.backspace); return edits }
        if commitIsForgettable, !english { enqueue(.backspace) }
        if !english { noteCommitUndoBackspace(count: 1) }
        commitIsForgettable = false
        pendingCommitInput = ""
        return edits + [.deleteBackward]
    }

    public func noteDeletedBackward(count: Int) {
        guard count > 0, !english, !isComposing else { return }
        if commitIsForgettable { enqueue(.backspace) }
        noteCommitUndoBackspace(count: count)
        commitIsForgettable = false
        pendingCommitInput = ""
    }

    public func space() -> [KeyboardEdit] {
        if glideSpace { followingInput.append(.space); return [] }
        if !glideJobs.isEmpty { glideSpace = true; return [] }
        clearSuggestions()
        lastCommitUndo = nil
        if literalBuffer != nil { return commitLiteralBuffer() }
        if !vBuffer.isEmpty { return commitVBuffer(lead: true) }
        if isComposing {
            // Space takes the first candidate of the final list.
            if candidatesAreCurrent { return takeLead() }
            spaceWaits = true
            return []
        }
        commitIsForgettable = false
        pendingCommitInput = ""
        lastCommitUndo = nil
        suppressesEnglishCompletions = false
        return settle() + [.insert(" ")]
    }

    public func enter() -> [KeyboardEdit] {
        cancelGlides()
        clearSuggestions()
        lastCommitUndo = nil
        spaceWaits = false
        if literalBuffer != nil { return commitLiteralBuffer() }
        if !vBuffer.isEmpty { return commitVBuffer(lead: false) }
        if isComposing, hasCapitals || nineKey || keyed != nil { return commitTyped() }
        if isComposing { enqueue(.commitInput); return [] }
        commitIsForgettable = false
        pendingCommitInput = ""
        lastCommitUndo = nil
        suppressesEnglishCompletions = false
        return settle() + [.returnKey]
    }

    public func confirm() -> [KeyboardEdit] { confirmAll() }

    public func confirmAll() -> [KeyboardEdit] {
        cancelGlides()
        spaceWaits = false
        if literalBuffer != nil { return commitLiteralBuffer() }
        if !vBuffer.isEmpty { return commitVBuffer(lead: false) }
        return isComposing ? run(.commitComposition) : settle()
    }

    public func dismissSuggestions() { clearSuggestions() }

    public func insertLiteral(_ text: String) -> [KeyboardEdit] {
        cancelGlides()
        let edits = confirmAll()
        clearSuggestions()
        commitIsForgettable = false
        pendingCommitInput = ""
        lastCommitUndo = nil
        suppressesEnglishCompletions = false
        return edits + [.insert(text)]
    }

    var isTemporalLead: Bool {
        guard case .rime(let index)? = slots.first else { return false }
        return temporalLeadIndex == index
    }

    public func chooseCandidate(_ token: CandidateSelectionToken) -> [KeyboardEdit] {
        cancelGlides()
        if token.kind == .suggestion { return chooseSuggestion(token) }
        refreshRemovedEntries()
        if literalBuffer != nil {
            guard token.sessionID == sessionID, token.generation == generation,
                  token.kind == .composition, token.index == 0 else { return [] }
            return commitLiteralBuffer()
        }
        guard token.sessionID == sessionID, token.generation == generation, token.kind == .composition,
              candidatesAreCurrent, isComposing, slots.indices.contains(token.index) else { return [] }
        let inputSnapshot = negativeFeedbackInputKey
        let chosenFull = fullInputCandidateText(at: token.index)
        if !english, token.index > 0, !isTemporalLead,
           let leadText = fullInputCandidateText(at: 0),
           let chosenText = chosenFull,
           leadText != chosenText {
            learningCache?.recordNegative(
                prevText: personalContext,
                input: inputSnapshot,
                rejected: leadText,
                weight: ChinesePersonalRankingCache.Policy.skipWeight,
                exclusionsActive: exclusionsActive,
                exclusionList: exclusions
            )
        }
        pendingCommitInput = chosenFull != nil ? inputSnapshot : ""
        captureSpelling(at: token.index, tap: true)
        if let selection = personalization?.selection, selection.0 == token { pendingSkip = selection.1 }
        personalization?.selection = nil
        // A quick acceptance also cancels the preference. Only skipping
        // a suggestion requires proof that it was stably visible.
        if let personalization, personalization.options.corrections, personalization.field() != nil,
           case .correction(let source) = slots[token.index] {
            personalization.accepted(sentenceCorrection?.candidate.text == corrections[source].candidate.text ? .sentence : .spelling)
        }
        switch slots[token.index] {
        case .phrase(let index): return choosePhrase(index)
        case .contact(let index): return chooseContact(index)
        case .mixed(let index): return chooseMixed(index)
        case .correction(let index): return chooseCorrection(index)
        case .generated(let index): return chooseGenerated(index)
        case .special(let index): return chooseSpecial(index)
        case .emoji(let index): return chooseEmoji(index)
        case .rime(let index): enqueue(.select(rimeIndex(index)), skipCollocation: token.index == 0 && isTemporalLead)
        }
        return []
    }

    /// 以词定字: a word that covers the whole input offers each of its
    /// characters; choosing one types it alone and ends the input.
    public func candidateCharacters(_ token: CandidateSelectionToken) -> [String]? {
        guard token.sessionID == sessionID, token.generation == generation, token.kind == .composition,
              literalBuffer == nil, vBuffer.isEmpty, candidatesAreCurrent, isComposing,
              let text = fullInputCandidateText(at: token.index), (2...8).contains(text.count),
              text.unicodeScalars.allSatisfy(\.properties.isIdeographic) else { return nil }
        return text.map(String.init)
    }

    public func chooseCharacter(_ token: CandidateSelectionToken, at offset: Int) -> [KeyboardEdit] {
        guard let characters = candidateCharacters(token), characters.indices.contains(offset) else { return [] }
        return commitInstead(characters[offset])
    }

    /// The shown list while the user composes full pinyin that may be learned from.
    private func menu(for token: CandidateSelectionToken) -> [MenuEntry]? {
        guard engine.permitsLearning, !english, isComposing, candidatesAreCurrent,
              token.sessionID == sessionID, token.kind == .composition, token.generation == generation,
              slots.indices.contains(token.index), presentations.count == slots.count,
              spellingFeatures != nil, !traditional,
              LearningExclusionPolicy.allowsLearning(personalContext, active: exclusionsActive, list: exclusions)
        else { return nil }
        var entries: [MenuEntry] = []
        for (index, slot) in slots.enumerated() {
            let text = presentations[index].text
            guard LearningExclusionPolicy.allowsLearning(text, active: exclusionsActive, list: exclusions)
            else { return nil }
            let source: MenuEntry.Source = if fullInputCandidateText(at: index) != text { .other } else {
                switch slot {
                case .rime(let i): shownCandidates[i].correction ? .engineCorrection : .literal
                case .correction: sentenceCorrection?.candidate.text == text ? .sentence : .word
                default: .other
                }
            }
            entries.append(MenuEntry(text: text, source: source))
        }
        return entries
    }

    /// Returns the candidate text at `slotIndex` only when it covers the full open input
    /// (excluding partial prefix picks, special conversions, and mixed raw English).
    private func fullInputCandidateText(at slotIndex: Int) -> String? {
        guard slots.indices.contains(slotIndex) else { return nil }
        switch slots[slotIndex] {
        case .rime(let source):
            guard shownCandidates.indices.contains(source) else { return nil }
            let candidate = shownCandidates[source]
            return candidate.coversInput ? candidate.text : nil
        case .generated(let source):
            return generatedCandidates.indices.contains(source) ? generatedCandidates[source] : nil
        case .correction(let source):
            return corrections.indices.contains(source) ? corrections[source].candidate.text : nil
        case .phrase(let source):
            return phrases.indices.contains(source) ? phrases[source].text : nil
        case .contact(let source):
            return contactCandidates.indices.contains(source) ? contactCandidates[source] : nil
        case .mixed, .special, .emoji:
            return nil
        }
    }

    private func noteCommitUndoBackspace(count: Int = 1) {
        guard count > 0, var undo = lastCommitUndo else { return }
        guard ProcessInfo.processInfo.systemUptime - undo.at <= ChinesePersonalRankingCache.Policy.undoWindowSeconds else {
            lastCommitUndo = nil
            return
        }
        undo.deletes += count
        if undo.deletes > undo.text.count {
            // Deleting past the freshly committed word usually means editing earlier text.
            lastCommitUndo = nil
        } else {
            lastCommitUndo = undo
        }
    }

    /// Resolves a pending commit tracker when the user moves on:
    /// - If the user deleted the exact length of the committed word within the undo window,
    ///   records a conservative negative feedback event (`undoWeight`).
    /// - If the user kept the committed word untouched (`deletes == 0`), clears any prior
    ///   penalty on it (self-healing).
    private func resolvePendingCommitUndo(allowNegative: Bool) {
        guard let undo = lastCommitUndo else { return }
        lastCommitUndo = nil
        if undo.deletes == 0 {
            if let features = undo.spelling, engine.permitsLearning,
               undo.document == learningContextProvider?()?.document,
               LearningExclusionPolicy.allowsLearning(undo.text, active: exclusionsActive, list: exclusions) {
                let day = Date().timeIntervalSince1970 / 86400
                if let field = undo.field, personalization?.field() == field {
                    personalization?.kept(features, day: day)
                }
            }
            if let personalization, personalization.options.semantic, let field = undo.field, personalization.field() == field,
               engine.permitsLearning, undo.document == learningContextProvider?()?.document,
               LearningExclusionPolicy.allowsLearning(undo.text, active: exclusionsActive, list: exclusions) {
                let before = personalization.semanticProfile
                personalization.learnSemantic(undo.text)
                if personalization.semanticProfile != before { personalization.semanticPending.count(.semanticLearned) }
                personalization.flushSemantic()
            }
            var confirmed = false
            if let skip = undo.skip, engine.permitsLearning, undo.document == learningContextProvider?()?.document {
                confirmed = personalization?.keptSkip(skip, text: undo.text) == true
            }
            if var sample = undo.metrics, let personalization, let field = undo.field, personalization.field() == field,
               engine.permitsLearning, undo.document == learningContextProvider?()?.document,
               LearningExclusionPolicy.allowsLearning(undo.text, active: exclusionsActive, list: exclusions) {
                if confirmed { sample.count(.confirmedSkip) }
                if let f = undo.spelling, personalization.options.spelling, f.syllableCount > 0 {
                    sample.count(f.fullSyllables ? .full : (f.initialsOnly ? .abbreviated : .mixed))
                }
                sample.append(to: personalization.directory)
            }
            learningCache?.clearPenalty(
                prevText: undo.prevText,
                input: undo.input,
                candidate: undo.text
            )
            return
        }
        guard allowNegative,
              ProcessInfo.processInfo.systemUptime - undo.at <= ChinesePersonalRankingCache.Policy.undoWindowSeconds,
              undo.deletes == undo.text.count else { return }
        if let personalization, (undo.metrics?[.semanticChosen] ?? 0) > 0, let field = undo.field, personalization.field() == field {
            var sample = PersonalizationMetrics()
            sample.count(.semanticUndone)
            sample.append(to: personalization.directory)
        }
        learningCache?.recordNegative(
            prevText: undo.prevText,
            input: undo.input,
            rejected: undo.text,
            weight: ChinesePersonalRankingCache.Policy.undoWeight,
            exclusionsActive: exclusionsActive,
            exclusionList: exclusions
        )
    }

    /// Preserves an in-flight commit-undo tracker across host-triggered `reset()` calls
    /// (e.g. `textDidChange` / `selectionDidChange` arriving asynchronously right after
    /// inserting the commit or deleting its first character), as long as the user stayed
    /// in the same text field and inside the undo window.
    private func shouldPreserveCommitUndoOnReset() -> Bool {
        guard !isComposing, let undo = lastCommitUndo else { return false }
        guard ProcessInfo.processInfo.systemUptime - undo.at <= ChinesePersonalRankingCache.Policy.undoWindowSeconds else {
            return false
        }
        if let doc = undo.document, let currentDoc = learningContextProvider?()?.document, doc != currentDoc {
            return false
        }
        return true
    }

    /// Canonical input key for negative-feedback tracking across 26-key, 双拼, and 9-key layouts.
    private var negativeFeedbackInputKey: String {
        if let pinyin = openPinyin, !pinyin.isEmpty { return pinyin }
        return open.input.lowercased().filter { ("a"..."z").contains($0) || ("0"..."9").contains($0) }
    }

    /// Commits the first candidate shown, which the model may have moved;
    /// with capitals and no reading keeping them, the letters as typed.
    private func takeLead() -> [KeyboardEdit] {
        refreshRemovedEntries()
        spaceWaits = false
        // In shape-code mode (Cangjie/Quick), Space with no candidates matches
        // iOS system Cangjie: do not commit the raw ASCII letters.
        if isShapeCode && slots.isEmpty { return [] }
        pendingCommitInput = fullInputCandidateText(at: 0) != nil ? negativeFeedbackInputKey : ""
        captureSpelling(at: 0)
        switch slots.first {
        case .phrase(let index)?: return choosePhrase(index)
        case .contact(let index)?: return chooseContact(index)
        case .mixed(let index)?: return chooseMixed(index)
        case .correction(let index)?: return chooseCorrection(index)
        case .generated(let index)?: return chooseGenerated(index)
        case .special(let index)?: return chooseSpecial(index)
        case .emoji(let index)?: return chooseEmoji(index)
        case _ where hasCapitals: return commitTyped()
        case .rime(let index)? where rimeIndex(index) != 0:
            enqueue(.select(rimeIndex(index)), skipCollocation: isTemporalLead)
        default: enqueue(.space)
        }
        return []
    }

    /// The Space still waiting when the next key comes: the list of the
    /// latest result is made at once, without the model, and its first commits.
    private func commitWaitingSpace() -> [KeyboardEdit] {
        spaceWaits = false
        let edits = settle()
        guard isComposing else { return edits }
        if let round { finishRound(round, scores: nil) }
        return edits + takeLead()
    }

    /// The Space that waited for the final list.
    private func finishPendingSpace() {
        guard spaceWaits, candidatesAreCurrent else { return }
        guard isComposing else { spaceWaits = false; return }
        let edits = takeLead()
        if !edits.isEmpty { onCommittedEdits?(KeyboardCommitBatch(hostEpoch: hostEpoch, edits: edits)) }
        onCandidatesChange?()
    }

    public func activateEnglish() -> [KeyboardEdit] {
        cancelGlides()
        guard !english else { return [] }
        let edits = confirmAll()
        clearSuggestions()
        english = true
        suppressesEnglishCompletions = false
        hostEpoch += 1
        return edits
    }

    public func toggleEnglish() -> [KeyboardEdit] {
        cancelGlides()
        spaceWaits = false
        if !english {
            clearSuggestions()
            english = true
            suppressesEnglishCompletions = false
            if !isComposing { hostEpoch += 1 }
            return []
        }
        english = false
        suppressesEnglishCompletions = false
        // A digit run (wo123, v123) is committed as typed, like Return does.
        let edits = literalBuffer != nil ? commitLiteralBuffer()
            : !vBuffer.isEmpty ? commitVBuffer(lead: false)
            : isComposing ? commitTyped() : []
        hostEpoch += 1
        return edits
    }

    /// The 简/繁 button, where Japanese has the kana toggle.
    public func togglePrimaryVariant() -> [KeyboardEdit] {
        guard !english else { return [] }
        setTraditionalChinese(!traditional)
        return []
    }
    /// Japanese ranking is ignored: Chinese has its own switch,
    /// setChineseLanguageModel. Next-word suggestions follow the shared one.
    public func updateIntelligence(ranking: CandidateRankingMode, suggestionsEnabled: Bool) {
        self.suggestionsEnabled = suggestionsEnabled
        if !suggestionsEnabled { clearSuggestions() }
    }

    public func setChineseLanguageModel(_ enabled: Bool) {
        let wasRanking = usesModel
        chineseModelEnabled = enabled
        modelRankingChanged(from: wasRanking)
    }

    /// Whether the active Chinese layout is a shape code (仓颉, 速成 or 五笔).
    private var isShapeCode: Bool { keyed is ChineseShapeLayout }

    /// The model reorders candidates: Chinese smart ranking is on (Japanese
    /// ranking is a separate setting), not in shape-code mode or 粵拼 (the
    /// model knows Mandarin, not Cantonese), and memory pressure has not paused it.
    private var usesModel: Bool { chineseModelEnabled && !isShapeCode && !(keyed is Jyutping) }

    /// Full pinyin input starting with u, which no syllable does: 拆字, a
    /// character looked up by its components' pinyin (radical_lookup in
    /// vime_pinyin). The model, corrections and mixed input leave it alone.
    /// The letters typed are offered too, so a word starting with u can be
    /// typed; with 拆字 off they are all there is.
    private var isRadicalLookup: Bool { isRadicalLookup(state.input) }
    private func isRadicalLookup(_ input: String) -> Bool { !nineKey && keyed == nil && input.hasPrefix("u") }
    private var radicalLookupEnabled = true
    public var neuralModeSuspendedForMemoryPressure: Bool {
        usesModel && JapaneseCandidateWorker.LanguageModelStorage.shared.isSuspended
    }

    private func modelRankingChanged(from wasRanking: Bool) {
        guard usesModel != wasRanking else { return }
        clearScoreHistory()
        if usesModel { JapaneseCandidateWorker.LanguageModelStorage.shared.setSuspended(false) }
        else { settleRound(); ChineseCandidateRanking.release() }
    }

    public func retryLanguageModel(requestID: String) {
        guard usesModel, JapaneseCandidateWorker.LanguageModelStorage.shared.retry(requestID: requestID) else { return }
        clearScoreHistory()
        onCandidatesChange?()
    }

    public func handleMemoryPressure() {
        cancelGlides()
        clearScoreHistory()
        settleRound()
        JapaneseCandidateWorker.LanguageModelStorage.shared.setSuspended(true)
        ChineseCandidateRanking.release()
    }

    /// The reranking model, the sentence scoring package and the score cache.
    public func releaseLanguageModels() {
        clearScoreHistory()
        settleRound()
        ChineseCandidateRanking.release()
    }

    /// The model stays loaded while hidden, as Japanese's does, but its cached
    /// prefix KV is dropped so it does not linger in memory.
    public func releaseInactiveResources() {
        cancelGlides()
        clearScoreHistory()
        settleRound()
        ChineseCandidateRanking.forgetPrefix()
    }

    public func setTraditionalChinese(_ enabled: Bool) {
        guard enabled != traditional else { return }
        cancelGlides()
        glideWords.removeAll()
        traditional = enabled
        if !vBuffer.isEmpty {
            refreshVBufferCandidates()
            announceCandidates()
        }
        clearGeneration()
        enqueue(.setTraditional(enabled))
    }

    public func setTaiwanTraditional(_ enabled: Bool) {
        guard enabled != taiwanTraditional else { return }
        cancelGlides()
        glideWords.removeAll()
        taiwanTraditional = enabled
        clearGeneration()
        enqueue(.setTaiwanForms(enabled))
    }

    public func setFuzzyPinyin(_ groups: FuzzyPinyin) {
        guard groups != fuzzyPinyin else { return }
        cancelGlides()
        glideWords.removeAll()
        fuzzyPinyin = groups
        enqueue(.setFuzzy(groups))
    }

    public func setCorrectionSpellingHints(_ enabled: Bool) { spellingHints = enabled }

    public func setRadicalLookup(_ enabled: Bool) {
        guard enabled != radicalLookupEnabled else { return }
        radicalLookupEnabled = enabled
        guard isRadicalLookup, literalBuffer == nil, vBuffer.isEmpty else { return }
        roundKey = nil
        if received == sent {
            publish(state)
            announceCandidates()
        }
    }

    public func setChineseLayout(_ layout: ChineseKeyboardLayout, shuangpin scheme: ShuangpinScheme = .flypy) {
        let nextNineKey = layout == .nineKey
        let nextKeyed: (any ChineseKeyedLayout)? = switch layout {
        case .shuangpin: scheme
        case .bopomofo: Bopomofo.shared
        case .jyutping: Jyutping.shared
        case .cangjie, .quick, .wubi: layout.shapeSchema.map(ChineseShapeLayout.init(schema:))
        case .fullPinyin, .nineKey: nil
        }
        guard nextNineKey != nineKey || nextKeyed?.schema != keyed?.schema else { return }
        cancelGlides()
        glideWords.removeAll()
        // The schema change drops Rime's composition. Its local numeric
        // and literal overlays must not survive with a stale selection token.
        if literalBuffer != nil || !vBuffer.isEmpty {
            literalBuffer = nil
            vBuffer = ""
            refreshVBufferCandidates()
            roundKey = nil
        }
        let wasRanking = usesModel
        nineKey = nextNineKey
        keyed = nextKeyed
        leadingPick = nil
        enqueue(.setLayoutSchema(nineKey ? RimeEngine.nineKeySchema : keyed?.schema))
        modelRankingChanged(from: wasRanking)
    }

    public func setSpecialConversionFormats(date: ChineseSpecialConversions.DateFormat, time: ChineseSpecialConversions.TimeFormat) {
        guard specialDateFormat != date || specialTimeFormat != time else { return }
        specialDateFormat = date
        specialTimeFormat = time
        guard !specials.isEmpty, state.isComposing, state.caret == nil, candidatesAreCurrent,
              literalBuffer == nil, vBuffer.isEmpty, !isRadicalLookup else { return }
        show(shownCandidates, order: order)
        announceCandidates()
    }

    public func setExpandedCandidates(_ enabled: Bool) {
        guard enabled != expanded else { return }
        expanded = enabled
        if enabled { enqueue(.setCandidateLimit(Self.expandedCandidateLimit)) }
    }

    public func reset(preservingContext: Bool) {
        cancelGlides()
        glideWords.removeAll()
        temporalLeadIndex = nil
        personalization?.flushSemantic()
        let preservedUndo = shouldPreserveCommitUndoOnReset() ? lastCommitUndo : nil
        if !preservingContext { hostEpoch += 1; suppressesEnglishCompletions = false }
        era += 1
        echo = ""
        vBuffer = ""
        literalBuffer = nil
        specials = []
        spaceWaits = false
        leadingPick = nil
        clearSuggestions()
        commitIsForgettable = false
        pendingCommitInput = ""
        lastCommitUndo = preservedUndo
        exclusionsActive = exclusionsApply()
        typedAt = nil
        publish(RimeState())
        enqueue(.clear)
        enqueue(.finishLearning)
        JapaneseCandidateWorker.modelQueue.async {
            ChineseSentenceGeneration.Storage.shared.forgetSession()
        }
        if !expanded { enqueue(.setCandidateLimit(Self.collapsedCandidateLimit)) }
    }

    public func didApplyEdits(_ edits: [KeyboardEdit]) {}
    public func finishLearningFeedback() { resolvePendingCommitUndo(allowNegative: false) }
    public func invalidateLearningFeedback() { lastCommitUndo = nil }
    public func takeInputTiming() -> TimeInterval? {
        defer { inputStartedAt = nil }
        return inputStartedAt
    }

    // MARK: Engine results

    /// Sends a command and returns at once; its result arrives in order.
    private func enqueue(_ command: RimeEngine.Command, echo count: Int = 0, skipCollocation: Bool = false) {
        switch command {
        case .type: scoreEdit = .append
        case .backspace: scoreEdit = .delete
        default: clearScoreHistory()
        }
        dropLate()
        stopPauseWork()
        sent += 1
        let ticket = RimeResultInbox.Ticket(sequence: sent, era: era, echo: count, skipCollocation: skipCollocation)
        let inbox = inbox
        engine.submit(command) { [weak self] state in
            inbox.append(ticket, state)
            let readyAt = KeyboardPerformance.start()
            DispatchQueue.main.async { [weak self] in
                KeyboardPerformance.record(.rimeMainHop, since: readyAt)
                MainActor.assumeIsolated { self?.deliver() }
            }
        }
    }

    /// Runs a command and waits, returning its commit and any earlier one.
    private func run(_ command: RimeEngine.Command) -> [KeyboardEdit] {
        clearScoreHistory()
        dropLate()
        cancelSentenceGeneration()
        sent += 1
        let ticket = RimeResultInbox.Ticket(sequence: sent, era: era, echo: 0)
        // Earlier commands have delivered by the time this one runs.
        inbox.append(ticket, engine.sendAndWait(command))
        let edits = receive()
        requestSuggestions()
        return edits
    }

    /// Waits for commands still running, so host edits keep their order.
    private func settle() -> [KeyboardEdit] {
        guard received != sent else { return [] }
        return run(.setCandidateLimit(expanded ? Self.expandedCandidateLimit : Self.collapsedCandidateLimit))
    }

    /// A result arrived after its command returned: commits go out as a batch.
    private func deliver() {
        let pending = received
        let receivedAt = KeyboardPerformance.start()
        let edits = receive()
        KeyboardPerformance.record(.chineseReceive, since: receivedAt)
        guard received != pending else { return }
        if !edits.isEmpty { onCommittedEdits?(KeyboardCommitBatch(hostEpoch: hostEpoch, edits: edits)) }
        let suggestedAt = KeyboardPerformance.start()
        requestSuggestions()
        KeyboardPerformance.record(.chineseSuggestionRequest, since: suggestedAt)
        roundPreparationStartedAt = KeyboardPerformance.start()
        announceCandidates()
        roundPreparationStartedAt = nil
        finishPendingSpace()
    }

    // MARK: Next-word suggestions

    private func clearSuggestions() {
        suggestionGeneration += 1
        pendingContinuation = nil
        guard !suggestionPresentations.isEmpty else { return }
        suggestions = []
        suggestionPresentations = []
        generation += 1
    }

    /// Asks for phrases continuing the latest commit once every command has
    /// answered and nothing is being typed.
    private func requestSuggestions() {
        guard let (word, code) = pendingContinuation, received == sent else { return }
        pendingContinuation = nil
        guard suggestionsEnabled, !english, !isComposing else { return }
        lookUpContinuations(of: word, code: code)
    }

    private func lookUpContinuations(of word: String, code: String) {
        let active = exclusionsActive
        // Text the learning filter excludes gets no suggestions, and suggestions never produce it.
        guard LearningExclusionPolicy.allowsLearning(word, active: active, list: exclusions),
              !blocklist.matches(word) else { return }
        let request = suggestionGeneration, list = exclusions, blocklist = blocklist
        // The strip stays empty while suggestions may come, so they never
        // replace toolbar buttons under the finger; it gives up after a while.
        awaitingSuggestions = request
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.suggestionWait) { [weak self] in
            guard let self, self.awaitingSuggestions == request else { return }
            self.awaitingSuggestions = nil
            self.onCandidatesChange?()
        }
        let allows: @Sendable (RimeContinuation) -> Bool = {
            LearningExclusionPolicy.allowsLearning(word + $0.genuine, active: active, list: list)
                && !blocklist.matches(word + $0.genuine)
        }
        let deliver: @Sendable ([RimeContinuation]) -> Void = { [weak self] found in
            MainActor.assumeIsolated {
                guard let self, self.suggestionGeneration == request, self.suggestionsEnabled,
                      !self.english, !self.isComposing else { return }
                let allowed = found.filter(allows)
                guard self.chineseModelEnabled,
                      JapaneseCandidateWorker.LanguageModelStorage.shared.isReady(for: .chinese) else {
                    if !allowed.isEmpty { self.showSuggestions(allowed) }
                    return
                }
                self.rankSuggestions(allowed, after: word, request: request, allows: allows)
            }
        }
        // Rime indexes phrases by pinyin syllables. 仓颉 and 速成 codes are no
        // pinyin, and the model's own words have none: their words are looked
        // up by their characters' readings.
        if isShapeCode || code.isEmpty {
            engine.textContinuations(of: word, limit: Self.suggestionLimit, deliver: deliver)
        } else {
            engine.continuations(of: word, code: code, limit: Self.suggestionLimit, deliver: deliver)
        }
    }

    /// Reorders Rime's phrases by the model and adds its own next words
    /// (`ChineseModelSuggestions`); Rime's list shows when the model is late,
    /// and a late answer never reorders a list already shown.
    private func rankSuggestions(_ rime: [RimeContinuation], after word: String, request: Int,
                                 allows: @escaping @Sendable (RimeContinuation) -> Bool) {
        let left = Self.suggestionContext(left: leftContextProvider?() ?? "", after: word, sent: sentMessageProvider())
        let config = traditional ? engine.activeOpenCCConfig : nil
        let display: @Sendable (String) -> String = { text in
            config.flatMap { RimeEngine.convertOpenCC(text, config: $0) } ?? text
        }
        // Whichever comes first, the deadline or the model, shows the list.
        let pending = SuggestionRound(request)
        DispatchQueue.main.asyncAfter(deadline: .now() + ChineseModelSuggestions.deadline) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.takes(pending) else { return }
                if !rime.isEmpty { self.showSuggestions(rime) }
            }
        }
        ChineseModelSuggestions.rank(word: word, context: left, rime: rime, limit: Self.suggestionLimit,
                                     display: display) { [weak self] ranked in
            guard let self, self.takes(pending) else { return }
            let shown = (ranked ?? rime).filter(allows)
            if !shown.isEmpty { self.showSuggestions(shown) }
        }
    }

    /// What suggestions after `word` read before it: the text before the
    /// caret less the word (the host may already show it), or in an empty
    /// field the message just sent, as generation reads it.
    static func suggestionContext(left: String, after word: String, sent: String?) -> String {
        var left = left
        if left.hasSuffix(word) { left.removeLast(word.count) }
        guard left.allSatisfy(\.isWhitespace), let sent else { return left }
        return KeyboardSentMessage.generationContext(after: sent)
    }

    private final class SuggestionRound: @unchecked Sendable {
        let request: Int
        var settled = false
        init(_ request: Int) { self.request = request }
    }

    /// Whether `round` may still show its list; the first caller settles it.
    private func takes(_ round: SuggestionRound) -> Bool {
        guard !round.settled, suggestionGeneration == round.request, suggestionsEnabled,
              !english, !isComposing else { return false }
        round.settled = true
        return true
    }

    /// The longest the strip stays empty for suggestions after a commit.
    static let suggestionWait: TimeInterval = 0.3
    private var awaitingSuggestions: Int?
    /// Suggestions for the latest commit may still come; the strip keeps
    /// its toolbar buttons away until they do or the wait ends.
    public var awaitsSuggestions: Bool { awaitingSuggestions != nil && !isComposing }

    private func showSuggestions(_ found: [RimeContinuation]) {
        awaitingSuggestions = nil
        generation += 1
        suggestions = found
        suggestionPresentations = found.enumerated().map { index, item in
            CandidatePresentation(text: item.text, source: .contextPrediction, consumedInputCount: 0, correction: nil,
                selectionToken: CandidateSelectionToken(sessionID: sessionID, generation: generation, index: index, kind: .suggestion))
        }
        onCandidatesChange?()
    }

    /// Inserts a suggestion and offers what may follow it in turn.
    private func chooseSuggestion(_ token: CandidateSelectionToken) -> [KeyboardEdit] {
        guard token.sessionID == sessionID, token.generation == generation, !isComposing, !english,
              suggestions.indices.contains(token.index) else { return [] }
        let item = suggestions[token.index]
        let edits = settle()
        clearSuggestions()
        commitIsForgettable = false
        pendingCommitInput = ""
        lastCommitUndo = nil
        lookUpContinuations(of: item.genuine, code: item.code)
        return edits + [.insert(item.text)]
    }

    /// Applies every result that has arrived, in command order.
    private func receive() -> [KeyboardEdit] {
        var edits: [KeyboardEdit] = []
        var latest: RimeState?
        for (ticket, result) in inbox.take() {
            received = max(received, ticket.sequence)
            guard ticket.era == era else { continue }
            // Even coalesced frames may have crossed a composition boundary.
            if result.commit?.isEmpty == false || result.caret != nil {
                scoreHistory = ChineseScoreHistory()
            } else {
                scoreHistory.advance(to: result.input)
            }
            echo.removeFirst(min(ticket.echo, echo.count))
            // Letters committed or cleared leave only the echo's.
            if result.input.isEmpty { cased = String(cased.suffix(Self.letters(echo).count)) }
            if let commit = result.commit, !commit.isEmpty {
                edits.append(.insert(commit))
                commitIsForgettable = true
                // Shape-code words are continued by their text, pinyin ones by their code.
                pendingContinuation = result.commitWord.flatMap { word in
                    isShapeCode ? (word, result.commitCode ?? "") : result.commitCode.map { (word, $0) }
                }
                if !english {
                    let prevText = leftContextProvider?() ?? ""
                    let inputForCommit = pendingCommitInput
                    let spelling = pendingSpelling, field = pendingField, skip = pendingSkip, metrics = pendingMetrics
                    pendingCommitInput = ""
                    let trackUndo = !result.isComposing && !inputForCommit.isEmpty
                    if !ticket.skipCollocation {
                        learningCache?.record(
                            prevText: prevText,
                            committed: commit,
                            input: inputForCommit,
                            clearsPenalty: !trackUndo,
                            exclusionsActive: exclusionsActive,
                            exclusionList: exclusions
                        )
                    }
                    if trackUndo {
                        lastCommitUndo = (document: learningContextProvider?()?.document,
                                          prevText: prevText, input: inputForCommit, text: commit,
                                          at: ProcessInfo.processInfo.systemUptime, deletes: 0, spelling: spelling, field: field, skip: skip, metrics: metrics)
                    } else {
                        lastCommitUndo = nil
                    }
                }
            }
            latest = result
        }
        if let latest { publish(latest) }
        return edits
    }

    private func publish(_ next: RimeState) {
        var next = next
        let candidates = keepingPickedSyllables(next)
        rimeOrder = candidates == next.candidates ? nil : Self.order(of: candidates, in: next.candidates)
        next.candidates = candidates
        state = next
        let letters = Self.letters(next.input + echo)
        if cased.count > letters.count { cased = String(cased.prefix(letters.count)) }
        if cased.lowercased() != letters { cased = letters }
        if openKey != correctionInput, openKey != sentenceInput { clearCorrections() }
        if received == sent {
            if !next.isComposing || !open.chosen.isEmpty { glideWords.removeAll() }
            while let word = glideWords.last, !next.input.hasPrefix(word.input) { glideWords.removeLast() }
            if let word = glideWords.last, word.input == next.input, state.caret == nil {
                correctionInput = openKey
                wordCorrections = word.alternatives
                collectCorrections()
            }
        }
        if openKey != generationInput { clearGeneration() }
        if lateMark?.key != openKey { lateMark = nil }
        // Later results are on their way: the list waits for the last.
        if received != sent, next.isComposing {
            if let round { round.cancel(); self.round = nil; roundKey = nil }
            return
        }
        let key = RoundKey(candidates: next.candidates, mixed: mixedKey)
        guard key != roundKey else {
            if next.isComposing { KeyboardPerformance.record(.chineseModelSkipSameList, since: KeyboardPerformance.start()) }
            // A key typed and deleted at once: what it stopped starts again.
            schedulePauseWork()
            return
        }
        startRound(next, key: key)
    }

    /// What a list is made from: Rime's candidates, and the open input as
    /// typed (case included) with the text chosen before it.
    private struct RoundKey: Equatable {
        let candidates: [RimeCandidate]
        let mixed: String
    }

    /// One result's candidates on their way to the list. Every source comes
    /// in before the list shows, once: Rime's candidates, the readings that
    /// keep typed words (looked up in Rime), and the model's scores of both
    /// in one call. Until then the previous list stays, not to be chosen.
    /// When the model misses the window the list shows without it, and its
    /// scores, if they come within `lateWindow` and before any other key,
    /// reorder that list once (`refine`), as other keyboards refine theirs.
    private final class Round {
        let candidates: [RimeCandidate]
        let run: Range<Int>
        let rimeOrder: [Int]
        let slots: ChineseCandidateRanking.Slots
        let splits: [[ChineseMixedInput.Segment]]
        let context: String
        let scores: Bool
        /// How much of what the last key's first sentence settled each
        /// sentence keeps.
        let kept: [Int: Double]
        /// What the user picked after the same text before, by slot.
        let personal: [Int: Double]
        /// What the last key's first sentence settled, and the letters after
        /// it, when no sentence keeps all of it.
        let stitch: (settled: String, spelling: String)?
        /// The learned phrase Rime put first, when the model may move it
        /// (`ChineseCandidateRanking.learnedGuard`), and the slots that
        /// keep it in place, for when it stays.
        var learnedLead: Int?
        var lockedSlots = ChineseCandidateRanking.Slots()
        /// The settled text with the rest converted, once looked up.
        var stitched: ChineseMixedInput.Option?
        /// The model's part may run past the window, to refine the list
        /// late (`late`); the lookup has no deadline.
        let model = ChineseCandidateRanking.Request(
            deadline: ProcessInfo.processInfo.systemUptime + ChineseCandidateRanking.lateWindow)
        let lookup = ChineseCandidateRanking.Request(deadline: .infinity)
        /// Nil until looked up.
        var options: [ChineseMixedInput.Option]?
        var missedWindow = false
        /// The model's scores, held while the semantic pair check runs.
        var semanticHeld: (scores: [Double], reused: Bool)?
        let startedAt = ProcessInfo.processInfo.systemUptime
        init(candidates: [RimeCandidate], run: Range<Int>, rimeOrder: [Int], slots: ChineseCandidateRanking.Slots,
             splits: [[ChineseMixedInput.Segment]], context: String, scores: Bool, kept: [Int: Double],
             personal: [Int: Double], stitch: (settled: String, spelling: String)? = nil) {
            (self.candidates, self.run, self.rimeOrder, self.slots) = (candidates, run, rimeOrder, slots)
            (self.splits, self.context, self.scores, self.kept) = (splits, context, scores, kept)
            (self.personal, self.stitch) = (personal, stitch)
        }
        func cancel() { model.cancel(); lookup.cancel() }
    }

    /// The first sentence shown, the input it was shown for and that
    /// input's syllables.
    private var shownSentence: (input: String, text: String, preedit: String)?
    /// The text currently held as the continuity/stitch anchor, for tests.
    var shownSentenceAnchorText: String? { shownSentence?.text }

    /// How much of what the shown first sentence settled (all of it but its
    /// last character, the syllable being typed) each of Rime's sentences
    /// keeps, when this input only adds to the one it was shown for.
    private func kept(_ next: RimeState, run: Range<Int>) -> [Int: Double] {
        guard let shown = shownSentence, next.input.count > shown.input.count, next.input.hasPrefix(shown.input)
        else { return [:] }
        return ChineseCandidateRanking.kept(shown.text.dropLast(), by: next.candidates, run: run)
    }

    /// What the shown first sentence settled and the letters typed after
    /// it, when none of Rime's sentences keeps all of it.
    private func stitch(_ next: RimeState, run: Range<Int>, kept: [Int: Double]) -> (settled: String, spelling: String)? {
        guard !nineKey, keyed == nil, !traditional, !run.isEmpty, kept.values.allSatisfy({ $0 < 1 }),
              let shown = shownSentence, next.input.count > shown.input.count, next.input.hasPrefix(shown.input),
              next.input.allSatisfy({ ("a"..."z").contains($0) }) else { return nil }
        let settled = shown.text.dropLast()
        guard !settled.isEmpty, settled.unicodeScalars.allSatisfy({ $0.properties.isIdeographic }) else { return nil }
        let syllables = shown.preedit.split(whereSeparator: { $0 == " " || $0 == "'" })
        guard syllables.count > settled.count, syllables.joined() == shown.input else { return nil }
        let letters = syllables.prefix(settled.count).reduce(0) { $0 + $1.count }
        return (String(settled), String(next.input.dropFirst(letters)))
    }

    private func startRound(_ next: RimeState, key: RoundKey) {
        temporalLeadIndex = nil
        round?.cancel()
        round = nil
        dropLate()
        roundKey = key
        let active = exclusionsActive, list = exclusions
        let run = ChineseCandidateRanking.sentenceRun(next.candidates)
        var rimeOrder = ChineseCandidateRanking.order(count: next.candidates.count, sentences: run)
        let personalPrev = personalContext
        let personalInput = negativeFeedbackInputKey
        let cache = rankingCache
        let radical = isRadicalLookup(next.input)
        if radical && !radicalLookupEnabled {
            rimeOrder = []
        } else if radical {
            // 拆字: characters with a reading (in the pinyin dictionary, so
            // fonts likely have them) before the rarest ones, else in Rime's order.
            let reads = { (index: Int) in !(next.candidates[index].comment ?? "").isEmpty }
            // Components and rare extension characters the system fonts lack
            // would show as empty boxes, so they are left out.
            rimeOrder = rimeOrder.filter { SystemGlyphs.draws(next.candidates[$0].text) }
            rimeOrder = rimeOrder.filter(reads) + rimeOrder.filter { !reads($0) }
        }
        let ranks = usesModel && !radical
        let afterText = !modelContext.isEmpty
        func slots(opening lead: String?) -> ChineseCandidateRanking.Slots {
            ranks ? ChineseCandidateRanking.slots(
                next.candidates,
                sentenceLimit: sentenceLimit,
                abbreviated: !nineKey && keyed == nil && next.caret == nil
                    && ChineseCandidateRanking.isShortAbbreviation(next.input) && !hasCapitals,
                afterText: afterText,
                penalized: {
                    $0 == lead
                        || cache.penalty(prevText: personalPrev, input: personalInput, candidate: $0) > 0
                }
            ) {
                LearningExclusionPolicy.allowsLearning($0, active: active, list: list)
            } : ChineseCandidateRanking.Slots()
        }
        let lockedSlots = slots(opening: nil)
        // A learned phrase Rime puts first competes too, but only after text
        // in the same sentence, and keeps its place unless that text clearly
        // asks for another word (`learnedGuard`).
        var learnedLead = ranks && !nineKey && keyed == nil && afterText
            ? ChineseCandidateRanking.learnedLead(next.candidates) : nil
        if let lead = learnedLead, lockedSlots.scoreIndex(of: lead) != nil { learnedLead = nil }
        let opened = learnedLead.map { slots(opening: next.candidates[$0].text) }
        if let opened, let lead = learnedLead,
           opened.scoreIndex(of: lead) == nil || !lockedSlots.all.allSatisfy({ opened.scoreIndex(of: $0) != nil }) {
            learnedLead = nil
        }
        let slots = learnedLead == nil ? lockedSlots : opened!
        let splits = next.isComposing && !nineKey && keyed == nil && !radical ? casedUnchosen.map { ChineseMixedInput.splits(for: $0.rest) } ?? [] : []
        // Reads the message just sent too, as generation does (offline, the
        // first sentence after it: live top 1 +1.5 points full pinyin, +2 nine-key).
        let context = generationContext
        let storage = JapaneseCandidateWorker.LanguageModelStorage.shared
        let warm = usesModel && storage.isReady(for: .chinese) && !storage.isSuspended
        if slots.canReorder {
            KeyboardPerformance.record(.candidateModelEligible, since: KeyboardPerformance.start())
            // A cold model loads for later compositions; this one shows at once.
            if usesModel, !warm {
                ChineseCandidateRanking.warmUp()
            }
        }
        if next.isComposing, !(ranks && warm && slots.canReorder && next.caret == nil) {
            let first = run.isEmpty ? nil : next.candidates[run.lowerBound]
            let reason: KeyboardPerformance.Stage =
                !ranks ? .chineseModelSkipRadical
                : next.caret != nil ? .chineseModelSkipCaret
                : !splits.isEmpty ? .chineseModelSkipMixedOnly
                : !warm ? .chineseModelSkipCold
                : first == nil ? .chineseModelSkipNoSentence
                : slots.sentences.isEmpty && first!.userPhrase ? .chineseModelSkipFirstUserPhrase
                : slots.sentences.isEmpty && !first!.coversInput ? .chineseModelSkipFirstPartial
                : slots.sentences.isEmpty && slots.others.count < 2 ? .chineseModelSkipFirstOther
                : .chineseModelSkipFewCandidates
            KeyboardPerformance.record(reason, since: KeyboardPerformance.start())
        }
        guard next.caret == nil, !splits.isEmpty || (warm && slots.canReorder) else {
            mixed = []
            mixedPlacement = .none
            stitchedLead = false
            return show(next.candidates, order: rimeOrder)
        }
        let kept = kept(next, run: run)
        let stitch = warm && !lockedSlots.sentences.isEmpty && ChineseCandidateRanking.stitchCost.isFinite
            ? stitch(next, run: run, kept: kept) : nil
        let round = Round(candidates: next.candidates, run: run, rimeOrder: rimeOrder, slots: slots,
                          splits: splits, context: context, scores: warm, kept: kept,
                          personal: warm ? ChineseCandidateRanking.personal(next.candidates, slots: slots,
                                                                           before: personalPrev,
                                                                           input: personalInput, cache: cache) : [:],
                          stitch: stitch)
        round.learnedLead = learnedLead
        round.lockedSlots = lockedSlots
        self.round = round
        rankingStartedAt = KeyboardPerformance.start()
        KeyboardPerformance.record(.chineseRoundPreparation, since: roundPreparationStartedAt)
        roundPreparationStartedAt = nil
        if warm {
            DispatchQueue.main.asyncAfter(deadline: .now() + rankingWindow) { [weak self] in
                guard let self, self.round === round else { return }
                round.missedWindow = true
                // A semantic pair check still running: show the model's order without it.
                if let held = round.semanticHeld {
                    return self.finishRound(round, scores: held.scores, reused: held.reused, semantic: .skipped)
                }
                // Still looking up: the list shows once the readings are in.
                if round.options != nil { self.finishRound(round, scores: nil) }
            }
        }
        guard !splits.isEmpty || stitch != nil else {
            round.options = []
            return scoreRound(round)
        }
        let rime = Set(next.candidates.map(\.genuine))
        let words = ChineseMixedInput.words(for: splits).filter { writtenWords[$0] == nil }
        if !words.isEmpty {
            engine.englishWords(words) { [weak self] found in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    if self.writtenWords.count > 500 { self.writtenWords = [:] }
                    for word in words { self.writtenWords[word] = found[word] ?? word }
                }
            }
        }
        engine.lookUp(ChineseMixedInput.spellings(for: splits) + (stitch.map { [$0.spelling] } ?? []), limit: 4,
                      isCancelled: { round.lookup.isCancelled }) { [weak self] converted in
            MainActor.assumeIsolated {
                guard let self, self.round === round else { return }
                round.options = ChineseMixedInput.options(splits, converted: converted, written: self.writtenWords).filter {
                    !rime.contains($0.genuine) && !self.blocklist.matches($0.genuine)
                }
                if let stitch, let rest = converted.last(where: { $0.spelling == stitch.spelling })?.candidates
                    .first(where: { $0.coversInput && $0.genuine.unicodeScalars.contains { $0.properties.isIdeographic } }) {
                    let option = ChineseMixedInput.Option(segments: [], text: stitch.settled + rest.text,
                                                          genuine: stitch.settled + rest.genuine)
                    if !rime.contains(option.genuine), !self.blocklist.matches(option.genuine),
                       !(round.options ?? []).contains(where: { $0.genuine == option.genuine }) {
                        round.stitched = option
                    }
                }
                if round.scores, !round.missedWindow { return self.scoreRound(round) }
                self.finishRound(round, scores: nil)
                // Too late for the window: the model may still refine the list.
                if self.late?.round === round { self.scoreRound(round) }
            }
        }
    }

    /// Scores Rime's candidates the model may reorder and the readings
    /// keeping typed words together, so they compare.
    private func scoreRound(_ round: Round) {
        let texts = round.slots.all.map { round.candidates[$0].genuine } + (round.options ?? []).map(\.genuine)
            + (round.stitched.map { [$0.genuine] } ?? [])
        guard round.scores, texts.count > 1 else { return finishRound(round, scores: nil) }
        let storage = JapaneseCandidateWorker.LanguageModelStorage.shared
        let generation = storage.readyChineseGeneration
        let sequence = sent
        let eligible = received == sent && echo.isEmpty && state.caret == nil && !state.input.isEmpty
            && !english && open.chosen.isEmpty
        let edit = eligible ? scoreEdit : nil
        let reuse = edit == .delete ? scoreHistory.take(input: state.input, context: round.context,
                                                        texts: texts, generation: generation) : nil
        let blank = round.learnedLead == nil ? [] : round.slots.all.map { round.candidates[$0].genuine }
        ChineseCandidateRanking.score(texts, context: round.context, request: round.model, reuse: reuse,
                                      blank: blank) { [weak self] scores in
            guard let self else { return }
            if self.round === round, !round.missedWindow {
                if edit == .append, self.scoreEdit == .append, self.sent == sequence,
                   let scores, !round.model.isCancelled, let generation, storage.readyChineseGeneration == generation {
                    self.scoreHistory.save(input: self.state.input, context: round.context, texts: texts,
                                           batch: .init(generation: generation, scores: Array(scores.prefix(texts.count))))
                }
                return self.finishRound(round, scores: scores, reused: reuse != nil)
            }
            guard let late = self.late, late.round === round else { return }
            self.late = nil
            guard let scores else {
                // Not even late: weigh fewer sentences next time.
                self.weighedSentences = max(ChineseCandidateRanking.fewestSentences, self.weighedSentences / 2)
                return
            }
            guard late.sent == self.sent, self.received == self.sent, self.round == nil, self.echo.isEmpty,
                  self.isComposing else { return }
            self.refine(round, scores: scores)
        }
    }

    /// Stops a late refinement: a key or command came first.
    private func dropLate() {
        late?.round.cancel()
        late = nil
    }

    /// Makes the list of a round still on its way at once, without the model
    /// and without readings not yet looked up.
    private func settleRound() {
        guard let round else { return }
        if round.options == nil { round.options = [] }
        finishRound(round, scores: nil)
    }

    /// Sentences the model weighs next: all of Rime's, halved each time it
    /// missed its window and doubled again when twice as many would have
    /// come in time; half while memory runs low.
    private var sentenceLimit: Int {
        let limit = ProcessMemory.available() < Self.fullSentenceMemory ? weighedSentences / 2 : weighedSentences
        return max(ChineseCandidateRanking.fewestSentences, limit)
    }
    private var weighedSentences = ChineseCandidateRanking.sentenceLimit
    /// Memory left to the process below which fewer sentences are weighed.
    static let fullSentenceMemory = 48 * 1_048_576

    /// Shows a round's list: `scores` (for Rime's slots, then the readings)
    /// when the model came in time, else the order without it.
    private func finishRound(_ round: Round, scores: [Double]?, reused: Bool = false,
                             semantic: SemanticOutcome? = nil) {
        guard self.round === round else { return }
        if semantic == nil, let scores, startSemanticCheck(round, scores: scores, reused: reused) { return }
        self.round = nil
        // Shown without the model in time: its scores may still come late.
        let goesLate = scores == nil && round.missedWindow && round.scores && !round.model.isCancelled
            && round.slots.count + (round.options?.count ?? 0) > 1
        if round.missedWindow { lateUpdates["missedWindow", default: 0] += 1 }
        if goesLate {
            round.lookup.cancel()
            late = (round, sent)
        } else {
            round.cancel()
        }
        KeyboardPerformance.record(.chineseRankingWait, since: rankingStartedAt)
        rankingStartedAt = nil
        let elapsed = ProcessInfo.processInfo.systemUptime - round.startedAt
        let weighed = round.slots.sentences.count
        if round.missedWindow, !goesLate {
            weighedSentences = max(ChineseCandidateRanking.fewestSentences, weighedSentences / 2)
        } else if !reused, scores != nil, weighed >= weighedSentences, elapsed < ChineseCandidateRanking.window * 0.4 {
            // Only actual inference time can justify a larger sentence budget.
            weighedSentences = min(ChineseCandidateRanking.sentenceLimit, weighedSentences * 2)
        }
        var order: [Int]
        (order, mixedPlacement, mixed, stitchedLead) = arrange(round, scores: scores)
        personalization?.semanticSwap = nil
        if case .accepted(let nominee)? = semantic, let personalization {
            let placed = ChineseSemanticNomination.placing(nominee, in: order)
            // The first four are promised to stay; keep the list as it was otherwise.
            if placed.prefix(ChineseSemanticNomination.place) == order.prefix(ChineseSemanticNomination.place) {
                personalization.semanticSwap = (order, placed, nominee.candidate)
                personalization.semanticPending.count(.semanticShown)
                order = placed
            }
        }
        show(round.candidates, order: order)
        if received == sent { announceCandidates() }
        finishPendingSpace()
    }

    enum SemanticOutcome {
        case accepted(ChineseSemanticNomination.Nominee)
        case skipped
    }

    /// The interest suggestion (按兴趣推荐简拼词) for a round whose model scores came in
    /// time: Chinese abbreviated input after text in the current sentence,
    /// the default 60-candidate list, a profile, and a nominee. Holds the
    /// round and asks the model to compare the nominee with fifth place,
    /// within what is left of the window; the list then shows once, with
    /// or without it. False when it does not apply.
    private func startSemanticCheck(_ round: Round, scores: [Double], reused: Bool) -> Bool {
        guard let personalization, personalization.options.semantic, let table = personalization.semanticTable, !round.missedWindow,
              !expanded, !english, !traditional, !hasCapitals, keyed == nil, !nineKey, state.caret == nil,
              open.chosen.isEmpty, spellingFeatures?.initialsOnly == true,
              !modelContext.isEmpty, round.context == modelContext,
              (round.options ?? []).isEmpty, round.stitched == nil,
              let profile = personalization.semanticDirection() else { return false }
        personalization.semanticPending.count(.semanticTriggered)
        let (order, placement, _, stitched) = arrange(round, scores: scores)
        let list = exclusions, blocked = blocklist
        guard placement == .none, !stitched,
              let nominee = ChineseSemanticNomination.nominee(
                  candidates: round.candidates, rimeOrder: round.rimeOrder, order: order, profile: profile,
                  vector: table.vector,
                  allows: { LearningExclusionPolicy.allowsLearning($0, active: true, list: list) && !blocked.matches($0) })
        else { return false }
        personalization.semanticPending.count(.semanticNominated)
        round.semanticHeld = (scores, reused)
        let pair = [round.candidates[nominee.fifth].genuine, round.candidates[nominee.candidate].genuine]
        let request = ChineseCandidateRanking.Request(deadline: round.startedAt + rankingWindow * 0.9)
        ChineseCandidateRanking.score(pair, context: round.context, request: request) { [weak self] result in
            guard let self, self.round === round, round.semanticHeld != nil else { return }
            round.semanticHeld = nil
            let accepted = result.map(ChineseSemanticNomination.accepts) ?? false
            if accepted { self.personalization?.semanticPending.count(.semanticPassed) }
            self.finishRound(round, scores: scores, reused: reused, semantic: accepted ? .accepted(nominee) : .skipped)
        }
        return true
    }

    /// The first-place filter for a round of 26-key full pinyin or
    /// abbreviations; nil where it does not apply (mixed pinyin, a learned
    /// word leads, nine-key, keyed layouts, an edited or partly chosen input).
    private func firstPlaceFilter(_ round: Round) -> ChineseFirstPlaceFilter? {
        guard EvalKnobs.value("zh.firstPlaceFilter", default: 1) != 0, round.learnedLead == nil,
              let features = spellingFeatures else { return nil }
        let style: ChineseFirstPlaceFilter.Style
        switch features.form {
        case .full: style = .full
        case .initials: style = .abbreviated
        case .mixed: return nil
        }
        return .init(candidates: round.candidates, style: style, keys: features.keyCount, context: round.context.count)
    }

    /// A round's display order and readings, with the model's `scores`
    /// (for Rime's slots, then the readings) or without them.
    private func arrange(_ round: Round, scores: [Double]?)
        -> (order: [Int], placement: ChineseCandidateList.MixedPlacement, mixed: [ChineseMixedInput.Option], stitched: Bool) {
        let options = round.options ?? []
        let count = round.slots.count
        let extra = round.stitched == nil ? 0 : 1
        let blankCount = round.learnedLead == nil ? 0 : count
        let blank = scores.map { Array($0.suffix(blankCount)) }
        let scores = scores.flatMap {
            $0.count == count + options.count + extra + blankCount && $0.allSatisfy(\.isFinite)
                ? Array($0.dropLast(blankCount)) : nil
        }
        let rimeScores = scores.map { Array($0.prefix(count)) }
        let mixedScores = scores.map { Array($0.dropFirst(count).prefix(options.count)) }
        var personal = round.personal
        if !nineKey, keyed == nil {
            let costs = ChineseCandidateRanking.ruleSpellingCosts(round.candidates, typed: open.input)
            for (index, cost) in costs { personal[index, default: 0] -= cost }
        }
        temporalLeadIndex = nil
        var temporalBonuses: [Int: Double] = [:]
        if round.learnedLead == nil, let rimeScores, let temporalPrior, !round.slots.abbreviated,
           !nineKey, keyed == nil, !hasCapitals, state.caret == nil, round.run.isEmpty,
           let target = ChineseTemporalPrior.targets[state.input],
           let index = round.slots.others.first(where: { round.candidates[$0].genuine == target }),
           !round.candidates[index].correction, !round.candidates[index].userPhrase,
           let modelVer = round.model.temporalModelVersion {
            let eval = temporalPrior.evaluate(
                candidates: round.candidates,
                slots: round.slots,
                scores: rimeScores,
                context: round.context,
                modelVersion: modelVer,
                date: temporalPriorDateProvider()
            )
            if let bonus = eval.bonuses[index] { temporalBonuses[index] = bonus }
        }
        let filter = firstPlaceFilter(round)
        var order = rimeScores.map {
            ChineseCandidateRanking.order(count: round.candidates.count, sentences: round.run, slots: round.slots, scores: $0,
                                          kept: round.kept, personal: personal, temporal: temporalBonuses, filter: filter)
        } ?? round.rimeOrder
        if !temporalBonuses.isEmpty, let rimeScores, let newLead = order.first {
            let baseOrder = ChineseCandidateRanking.order(count: round.candidates.count, sentences: round.run,
                                                          slots: round.slots, scores: rimeScores,
                                                          kept: round.kept, personal: personal, filter: filter)
            if baseOrder.first != newLead {
                temporalLeadIndex = newLead
            }
        }
        if let lead = round.learnedLead, let rimeScores, let blank, let rival = order.first, rival != lead,
           ChineseCandidateRanking.keepsLearned(lead, against: rival, slots: round.slots, scores: rimeScores, blank: blank) {
            // The learned phrase stays: order the rest as if it had never competed.
            let locked = round.lockedSlots.all.compactMap { round.slots.scoreIndex(of: $0).map { rimeScores[$0] } }
            order = ChineseCandidateRanking.order(count: round.candidates.count, sentences: round.run,
                                                  slots: round.lockedSlots, scores: locked,
                                                  kept: round.kept, personal: personal)
        }
        if scores != nil {
            KeyboardPerformance.record(.candidateModelUsed, since: KeyboardPerformance.start())
            if order != round.rimeOrder { KeyboardPerformance.record(.candidateModelOrderChanged, since: KeyboardPerformance.start()) }
        }
        let lead = order.first
        let rival = lead.flatMap { lead in round.slots.scoreIndex(of: lead).flatMap { rimeScores?[$0] } }
        let placement = ChineseCandidateList.placement(
            readings: options.count, capitals: hasCapitals,
            rimeShort: lead.map { !round.candidates[$0].coversInput } ?? true,
            best: mixedScores?.max(), rival: rival)
        if let stitched = round.stitched, let stitchedScore = scores?.last, let rimeScores,
           placement == .none, let lead, round.slots.sentences.contains(lead),
           let best = ChineseCandidateRanking.bestSentenceValue(slots: round.slots, scores: rimeScores,
                                                                kept: round.kept, personal: personal),
           ChineseCandidateRanking.stitchLeads(stitched: stitchedScore, best: best) {
            return (order, .overRime, [stitched], true)
        }
        let mixed = Array(ChineseMixedInput.ranked(options, scores: mixedScores)
            .prefix(placement == .overRime ? 1 : ChineseMixedInput.shownOptions))
        return (order, placement, mixed, false)
    }

    /// The model's scores for a list shown without them, come late: the list
    /// takes their order once, when they change it. A sentence correction
    /// weighed against the old first sentence is weighed again.
    private func refine(_ round: Round, scores: [Double]) {
        let (order, placement, mixed, stitched) = arrange(round, scores: scores)
        guard order != self.order || placement != mixedPlacement || mixed.map(\.genuine) != self.mixed.map(\.genuine)
        else { return }
        guard allowsLateUpdate("refine") else { return }
        if order.first != self.order.first || stitched != stitchedLead {
            sentenceRequest?.cancel()
            sentenceRequest = nil
            sentenceCorrection = nil
            sentenceLeads = false
            sentenceInput = ""
            clearGeneration()
            collectCorrections()
        }
        (mixedPlacement, self.mixed, stitchedLead) = (placement, mixed, stitched)
        show(round.candidates, order: order, late: true)
        onCandidatesChange?()
    }

    /// Tells the keyboard; once the latest key's candidates are final, it
    /// measures from that key until they can be chosen.
    private func announceCandidates() {
        if candidatesAreCurrent, let typedAt {
            candidateInitialRequestStartedAt = typedAt
            self.typedAt = nil
        }
        defer { candidateInitialRequestStartedAt = nil }
        onCandidatesChange?()
    }

    private func show(_ candidates: [RimeCandidate], order: [Int], pauseUpdate: Bool = false, late: Bool = false) {
        if !pauseUpdate && !late { listShownAt = ProcessInfo.processInfo.systemUptime }
        generation += 1
        self.order = order
        shownCandidates = candidates
        // With the caret inside, the list is Rime's for the input before it;
        // the other sources read the whole input.
        let whole = state.caret == nil
        lexiconRevision = ChineseSystemLexicon.revision
        phrases = whole ? userPhrases() : []
        specials = whole ? specialConversionCandidates() : []
        contactCandidates = whole ? systemContactCandidates() : []
        let words = ChineseCandidateList.slots(
            rime: candidates.map(\.text), order: order, corrections: corrections.map(\.candidate.text),
            correctionLeads: correctionLeads, mixed: mixed.count, placement: mixedPlacement,
            phrases: phrases.map(\.text), specials: specials.map(\.text), contacts: contactCandidates,
            generated: generatedCandidates, generatedLeads: generatedLeads)
        emojiCandidates = whole ? wordEmoji(words.prefix(Self.emojiWords), candidates: candidates) : []
        var slots = ChineseCandidateList.inserting(emoji: emojiCandidates.count, into: words)
        if pauseUpdate {
            ChineseCandidateList.stabilizePauseUpdate(&slots, previous: self.slots) { slot in
                let text: String
                switch slot {
                case .correction(let i): text = corrections[i].candidate.text
                case .generated(let i): text = generatedCandidates[i]
                default: return true
                }
                return presentations.prefix(5).contains { $0.text == text }
            }
        }
        personalization?.deferred = false
        if let personalization, personalization.options.corrections, !english, !traditional, spellingFeatures != nil {
            let second = slots.dropFirst().first
            personalization.placeCorrection(&slots, candidates: shownCandidates) { source in
                sentenceCorrection?.candidate.text == corrections[source].candidate.text ? .sentence : .spelling
            }
            personalization.deferred = second != slots.dropFirst().first
        }
        if let heldLead, heldLead.key == openKey {
            ChineseCandidateList.hold(heldLead.texts, in: &slots) { text(of: $0, in: candidates) }
        } else {
            heldLead = nil
        }
        self.slots = slots
        // Keep the continuity/stitch anchor aligned with the actual displayed lead
        // so pause-generated, corrected, or phrase leads do not snap back to the old Rime lead on the next key.
        shownSentence = slots.first.flatMap { slot -> (input: String, text: String, preedit: String)? in
            switch slot {
            case .rime(let source):
                return candidates[source].sentence ? (state.input, candidates[source].genuine, state.preedit) : nil
            case .generated(let source):
                return (state.input, generatedCandidates[source], state.preedit)
            case .correction(let source):
                return (state.input, corrections[source].candidate.genuine, state.preedit)
            case .phrase(let source):
                return (state.input, phrases[source].text, state.preedit)
            case .mixed(let source) where stitchedLead && source == 0:
                return (state.input, mixed[source].genuine, state.preedit)
            default:
                return nil
            }
        }
        presentations = slots.enumerated().map { index, slot in
            let token = CandidateSelectionToken(sessionID: sessionID, generation: generation, index: index, kind: .composition)
            switch slot {
            case .rime(let source):
                let candidate = candidates[source]
                let comment = candidate.comment.flatMap { text -> String? in
                    guard !text.isEmpty else { return nil }
                    return (keyed as? ChineseShapeLayout)?.display(code: text) ?? text
                }
                return CandidatePresentation(text: candidate.text, source: .conversion, consumedInputCount: 0, correction: nil,
                    selectionToken: token, detailAnnotation: nineKey ? nil : comment)
            case .phrase(let source):
                return CandidatePresentation(text: phrases[source].text, source: .conversion, consumedInputCount: 0,
                    correction: nil, selectionToken: token)
            case .contact(let source):
                return CandidatePresentation(text: contactCandidates[source], source: .conversion, consumedInputCount: 0,
                    correction: nil, selectionToken: token)
            case .correction(let source):
                let (spelling, candidate) = corrections[source]
                return CandidatePresentation(text: candidate.text, source: .typoCorrection, consumedInputCount: 0, correction: nil,
                    selectionToken: token, detailAnnotation: (spellingHints || glideWords.last?.input == state.input) ? spelling : nil)
            case .generated(let source):
                return CandidatePresentation(text: generatedCandidates[source], source: .conversion, consumedInputCount: 0,
                    correction: nil, selectionToken: token)
            case .mixed(let source):
                return CandidatePresentation(text: mixed[source].text, source: .conversion, consumedInputCount: 0,
                    correction: nil, selectionToken: token)
            case .special(let source):
                let item = specials[source]
                return CandidatePresentation(text: item.text, source: .specialConversion, consumedInputCount: 0,
                    correction: nil, selectionToken: token, detailAnnotation: item.annotation)
            case .emoji(let source):
                return CandidatePresentation(text: emojiCandidates[source], source: .emoji, consumedInputCount: 0,
                    correction: nil, selectionToken: token)
            }
        }
        markLateCorrection()
        schedulePauseWork()
    }

    private func text(of slot: Slot, in candidates: [RimeCandidate]) -> String {
        switch slot {
        case .rime(let i): candidates[i].text
        case .correction(let i): corrections[i].candidate.text
        case .generated(let i): generatedCandidates[i]
        case .phrase(let i): phrases[i].text
        case .contact(let i): contactCandidates[i]
        case .mixed(let i): mixed[i].text
        case .special(let i): specials[i].text
        case .emoji(let i): emojiCandidates[i]
        }
    }

    /// Starts the corrections and the generation the open input has not had yet.
    private func schedulePauseWork() {
        guard schedulesPauseWork, glideWords.last?.input != state.input, !isRadicalLookup, state.caret == nil else { return }
        scheduleCorrections()
        scheduleSentenceCorrection()
        scheduleSentenceGeneration()
    }

    /// Stops what still runs for the last key as soon as the next one comes,
    /// before Rime answers, so its ranking does not wait behind it for the
    /// model. Results already shown stay; what was stopped counts as not
    /// started, so `schedulePauseWork` can start it again.
    private func stopPauseWork() {
        if let correctionRequest {
            correctionRequest.cancel()
            self.correctionRequest = nil
            correctionInput = ""
        }
        if let sentenceRequest {
            sentenceRequest.cancel()
            self.sentenceRequest = nil
            sentenceInput = ""
        }
        if generationRequest != nil {
            cancelSentenceGeneration()
            generationInput = ""
        }
    }

    #if VIME_EVAL
    /// Where the first candidate came from, for the eval's records: its
    /// path (rime, sentenceCorrection, wordCorrection, generated, phrase,
    /// mixed, other), Rime's place for it, and whether a correction rule
    /// spelled it.
    var leadOrigin: [String: Any] {
        guard isComposing, let slot = slots.first else { return [:] }
        switch slot {
        case .rime(let source):
            guard shownCandidates.indices.contains(source) else { return ["path": "rime"] }
            let candidate = shownCandidates[source]
            return ["path": candidate.sentence ? "rimeSentence" : "rime", "rank": source, "rule": candidate.correction]
        case .correction(let source):
            let entry = corrections[source]
            let sentence = sentenceCorrection?.candidate.text == entry.candidate.text
            return ["path": sentence ? "sentenceCorrection" : "wordCorrection", "rule": entry.candidate.correction]
        case .generated: return ["path": "generated"]
        case .phrase: return ["path": "phrase"]
        case .mixed: return ["path": "mixed"]
        default: return ["path": "other"]
        }
    }
    #endif

    /// Marks the lead when a late correction replaced it with enough change,
    /// and keeps the mark on it while the list is rebuilt for the same input.
    private func markLateCorrection() {
        if let previous = leadBeforeLateCorrection {
            leadBeforeLateCorrection = nil
            if let lead = presentations.first?.text, lead != previous {
                let changed = LateCorrectionMark.changedCharacters(from: previous, to: lead)
                if changed.count >= LateCorrectionMark.minimumChanges {
                    Self.lateMarkCount += 1
                    lateMark = (openKey, lead, LateCorrectionMark(id: Self.lateMarkCount, changed: changed))
                }
            }
        }
        if let lateMark, presentations.first?.text == lateMark.text {
            presentations[0].lateCorrection = lateMark.mark
        }
    }

    // MARK: Caret inside the composition

    /// A place the caret may stand in the marked text: its UTF-16 offset
    /// there and the offset in Rime's input it stands for.
    struct CaretStop: Equatable {
        let display: Int
        let key: Int
    }

    public func moveCaret(toPreeditOffset offset: Int) -> [KeyboardEdit]? {
        cancelGlides()
        guard !english, literalBuffer == nil, vBuffer.isEmpty, state.isComposing || !echo.isEmpty else { return nil }
        let edits = settle()
        guard state.isComposing, echo.isEmpty, let layout = caretLayout else { return nil }
        let bounded = min(max(offset, 0), layout.text.utf16.count)
        guard let stop = layout.stops.min(by: { abs($0.display - bounded) < abs($1.display - bounded) }) else { return nil }
        let end = state.input.count
        let target = min(stop.key, end)
        guard target != (state.caret ?? end) else { return edits }
        // What read the whole input no longer fits the list.
        clearCorrections()
        clearGeneration()
        var result = edits + run(.setCaret(target))
        // A caret the marked text cannot show goes back to the end.
        if state.caret != nil, caretLayout == nil { result += run(.setCaret(end)) }
        return result
    }

    /// The marked text and where the caret may stand in it: after the text
    /// chosen so far, never inside it; between letters where the display
    /// shows the keys one for one; and between syllables where it reads
    /// them (双拼). Nil when no caret can be placed: literal and `v`
    /// buffers, letters Rime has yet to process, or a display the keys
    /// cannot be lined up with.
    private var caretLayout: (text: String, stops: [CaretStop])? {
        guard literalBuffer == nil, vBuffer.isEmpty, echo.isEmpty, !english, state.isComposing,
              let (chosen, rest) = Self.unchosen(state, digits: nineKey, keys: keyed != nil) else { return nil }
        let keys = Array(state.input)
        let firstKey = keys.count - Self.suffix(of: state.input, spelling: rest.count).count
        guard firstKey >= 0 else { return nil }
        let start = chosen.utf16.count
        if let keyed, shuangpinTypedKeys.map({ (keyed as? ShuangpinScheme)?.syllables(ofKeys: $0.rest.lowercased()) != nil }) ?? true {
            return keyedCaretLayout(keyed, chosen: chosen, keys: keys, firstKey: firstKey)
        }
        guard let text = plainMarkedText?.text, text.hasPrefix(chosen) else { return nil }
        let matches: (Character, Character) -> Bool = { shown, key in
            if NineKeyPinyin.isDigit(key) { return shown.isLetter }
            let (a, b) = (shown.lowercased(), String(key).lowercased())
            return a == b || (["u", "v", "ü"].contains(a) && ["u", "v"].contains(b))
        }
        guard let stops = Self.alignedCaretStops(String(text.dropFirst(chosen.count)), keys: keys[firstKey...],
                                                 start: start, firstKey: firstKey, matches: matches) else { return nil }
        return (text, stops)
    }

    /// Stops for a display that shows each key as one character, syllables
    /// apart: a key and the character shown for it move on together, a gap
    /// stands between keys, and a break typed may show as a gap or not at all.
    static func alignedCaretStops(_ display: String, keys: ArraySlice<Character>, start: Int, firstKey: Int,
                                  matches: (Character, Character) -> Bool) -> [CaretStop]? {
        var stops = [CaretStop(display: start, key: firstKey)]
        var offset = start
        var key = keys.startIndex
        for shown in display {
            if shown == " " || String(shown) == syllableGap {
                if key < keys.endIndex, keys[key] == "'" { key += 1 }
            } else {
                if key < keys.endIndex, keys[key] == "'", shown != "'" { key += 1 }
                guard key < keys.endIndex, shown == keys[key] || matches(shown, keys[key]) else { return nil }
                key += 1
            }
            offset += shown.utf16.count
            stops.append(CaretStop(display: offset, key: key))
        }
        while key < keys.endIndex, keys[key] == "'" { key += 1 }
        guard key == keys.endIndex else { return nil }
        return stops
    }

    /// 双拼, 注音, 粵拼 and shape codes: Rime's preedit spells the codes
    /// syllable by syllable, each shown as its reading. With the caret inside,
    /// Rime spells only the input before it; the keys after it are read here.
    private func keyedCaretLayout(_ keyed: any ChineseKeyedLayout, chosen: String, keys: [Character],
                                  firstKey: Int) -> (text: String, stops: [CaretStop])? {
        let preedit = state.preedit.isEmpty ? state.input : state.preedit
        let separators: (Character) -> Bool = { $0 == " " || $0 == "'" }
        let codes = preedit.dropFirst(chosen.count).split(whereSeparator: separators).map(String.init)
        // Where each code's keys start in the input.
        var key = firstKey
        var pieces: [(code: String, start: Int)] = []
        for code in codes {
            while key < keys.count, keys[key] == "'" { key += 1 }
            pieces.append((code, key))
            key += code.count
        }
        guard key == keys.count || (key < keys.count && keys[key...].allSatisfy { $0 == "'" }) else { return nil }
        if let caret = state.caret {
            // Rime runs the keys after the caret into the code before them.
            var split: [(code: String, start: Int)] = []
            for piece in pieces {
                let end = piece.start + piece.code.count
                guard piece.start < caret, caret < end else { split.append(piece); continue }
                let cut = piece.code.index(piece.code.startIndex, offsetBy: caret - piece.start)
                split += [(String(piece.code[..<cut]), piece.start), (String(piece.code[cut...]), caret)]
            }
            // 双拼 keys go two to a syllable.
            if keyed is ShuangpinScheme {
                split = split.flatMap { piece -> [(code: String, start: Int)] in
                    guard piece.start >= caret, piece.code.count > 2 else { return [piece] }
                    return stride(from: 0, to: piece.code.count, by: 2).map { offset in
                        let from = piece.code.index(piece.code.startIndex, offsetBy: offset)
                        let to = piece.code.index(from, offsetBy: min(2, piece.code.count - offset))
                        return (String(piece.code[from..<to]), piece.start + offset)
                    }
                }
            }
            pieces = split
        }
        var text = chosen
        var stops = [CaretStop(display: text.utf16.count, key: firstKey)]
        for (index, piece) in pieces.enumerated() {
            if index > 0 {
                text += Self.syllableGap
                stops.append(CaretStop(display: text.utf16.count, key: piece.start))
            }
            let reading = keyed.readings(ofPreedit: piece.code).joined(separator: Self.syllableGap)
            if reading.count == piece.code.count, !reading.contains(Self.syllableGap) {
                for offset in 1..<max(1, reading.count) {
                    stops.append(CaretStop(display: text.utf16.count + reading.prefix(offset).utf16.count, key: piece.start + offset))
                }
            }
            text += reading
            stops.append(CaretStop(display: text.utf16.count, key: piece.start + piece.code.count))
        }
        if let last = stops.last, last.key < keys.count { stops.append(CaretStop(display: last.display, key: keys.count)) }
        // At the end, the display is the one shown without a caret.
        if state.caret == nil, text != plainMarkedText?.text { return nil }
        return (text, stops)
    }

    // MARK: The open input

    /// The text chosen from the start of the composition, and the input left
    /// after it, which every source reads; the chosen text goes out in front
    /// of whatever is chosen for the rest.
    private var open: (chosen: String, input: String) {
        guard let (chosen, rest) = Self.unchosen(state, digits: nineKey, keys: keyed != nil), !chosen.isEmpty else { return ("", state.input) }
        // Nine-key input keeps its breaks, which end picked syllables.
        return (chosen, nineKey ? Self.suffix(of: state.input, spelling: rest.count) : rest)
    }

    private var openKey: String {
        let (chosen, input) = open
        return chosen + "\u{0}" + input
    }

    /// The text before the caret with the text chosen so far, as the
    /// personal ranking recorded what followed it (`receive`).
    private var personalContext: String { (leftContextProvider?() ?? "") + open.chosen }

    /// The sentence before the caret, with the text chosen so far.
    private var modelContext: String {
        VimeLanguageModel.sentenceContext((leftContextProvider?() ?? "") + open.chosen)
    }

    /// Generation's left context: `modelContext`, or at the start of an empty
    /// field the message just sent from it (offline, +2 points full pinyin and
    /// +3.5 abbreviations on adjacent chat messages). The live ranking reads it
    /// too, and suggestions after the first word, and the sentence correction at
    /// a pause, so its score stays comparable with generation's lead.
    private var generationContext: String {
        let left = (leftContextProvider?() ?? "") + open.chosen
        guard left.allSatisfy(\.isWhitespace), let message = sentMessageProvider() else { return modelContext }
        return KeyboardSentMessage.generationContext(after: message)
    }

    /// Commits `text` (for the open input) after the chosen text, in place
    /// of the composition; Rime learns nothing from it.
    private func commitInstead(_ text: String) -> [KeyboardEdit] {
        let chosen = open.chosen
        let edits = run(.clear)
        clearSuggestions()
        commitIsForgettable = false
        pendingCommitInput = ""
        lastCommitUndo = nil
        return edits + [.insert(chosen + text)]
    }

    // MARK: User phrases

    /// Phrases for the whole open input (user dictionary + iOS text replacements).
    private func userPhrases() -> [ChineseUserPhrase] {
        guard let letters = openPinyin else { return [] }
        var combined = userDictionary.phrases(spelledBy: letters)
        var seen = Set(combined.map(\.text))
        for text in ChineseSystemLexicon.replacements(for: letters) where seen.insert(text).inserted {
            combined.append(ChineseUserPhrase(pinyin: letters, text: text))
        }
        return combined
    }

    private func systemContactCandidates() -> [String] {
        guard let letters = openPinyin else { return [] }
        return ChineseSystemLexicon.contacts(for: letters)
    }

    /// The open input's pinyin letters, which phrases and contacts are
    /// spelled by: 双拼 keys read as pinyin. Nil unless it is all letters.
    private var openPinyin: String? {
        guard !hasCapitals else { return nil }
        let input = open.input
        if let keyed { return keyed.pinyin(ofKeys: input).flatMap { $0.isEmpty ? nil : $0 } }
        let letters = input.lowercased().filter { ("a"..."z").contains($0) }
        guard !letters.isEmpty, letters.count == input.filter({ $0 != "'" }).count else { return nil }
        return letters
    }

    private func chooseContact(_ index: Int) -> [KeyboardEdit] {
        guard contactCandidates.indices.contains(index) else { return [] }
        return commitInstead(contactCandidates[index])
    }

    private func choosePhrase(_ index: Int) -> [KeyboardEdit] {
        guard phrases.indices.contains(index) else { return [] }
        return commitInstead(phrases[index].text)
    }

    // MARK: Special conversions (date/time/weekday/lunar/RMB)

    private func specialConversionCandidates() -> [ChineseSpecialConversions.Candidate] {
        // 双拼 keys spell no conversion keywords.
        guard !hasCapitals, keyed == nil else { return [] }
        if isRadicalLookup {
            // The letters as typed: choosing a 拆字 character leaves the u out, this keeps it.
            return [ChineseSpecialConversions.Candidate(text: state.input.replacingOccurrences(of: "'", with: ""), annotation: nil)]
        }
        let options = ChineseSpecialConversions.Options(
            dateFormat: specialDateFormat,
            timeFormat: specialTimeFormat,
            traditional: traditional
        )
        return ChineseSpecialConversions.candidates(for: open.input, now: specialConversionsNow(), options: options)
    }

    /// Words whose emoji are offered: yan shows 眼 first, but 烟 a little
    /// further on still brings 🚬.
    static let emojiWords = 3

    /// At most three emoji: the lead word's, then those of the typed pinyin
    /// (yan → 🧂, wherever 盐 sits), then the next few words'. Words count
    /// only when they read the whole open input: choosing an emoji replaces
    /// that input, as the word itself would.
    private func wordEmoji(_ words: ArraySlice<ChineseCandidateList.Slot>, candidates: [RimeCandidate]) -> [String] {
        guard vBuffer.isEmpty, !isRadicalLookup else { return [] }
        var lists = words.map { slot in emojiWord(slot, candidates: candidates).map(emoji(for:)) ?? [] }
        // A syllable boundary the user set (a picked first syllable, a typed ')
        // reads the letters otherwise: the pinyin table would undo the pick.
        // Shuangpin's breaks are the scheme's, not the user's.
        let pinyin = generationPinyinKeys.flatMap { (keyed as? ShuangpinScheme)?.pinyin(ofKeys: open.input) ?? $0 }
        if let typed = pinyin?.lowercased(), !typed.contains("'"),
           case let keys = typed.filter({ $0.isASCII && $0.isLetter }), !keys.isEmpty {
            lists.insert(ChineseEmoji.pinyin.emoji(for: keys), at: min(1, lists.count))
        }
        let tones = emojiTonesProvider()
        var found: [String] = []
        for plain in lists.joined() {
            let item = tones[plain] ?? plain
            guard !found.contains(item), KeyboardEmojiAvailability.supports(item) else { continue }
            found.append(item)
            if found.count == ChineseCandidateList.emojiLimit { break }
        }
        return found
    }

    /// Traditional words read the traditional table, then the simplified one.
    private func emoji(for word: (shown: String, simplified: String)) -> [String] {
        let simplified = ChineseEmoji.simplified.emoji(for: word.simplified)
        guard traditional else { return simplified }
        let shown = ChineseEmoji.traditional.emoji(for: word.shown)
        return shown + simplified.filter { !shown.contains($0) }
    }

    private func emojiWord(_ slot: ChineseCandidateList.Slot, candidates: [RimeCandidate]) -> (shown: String, simplified: String)? {
        switch slot {
        case .rime(let index) where candidates.indices.contains(index) && candidates[index].coversInput:
            return (candidates[index].text, candidates[index].genuine)
        case .phrase(let index) where phrases.indices.contains(index):
            return (phrases[index].text, phrases[index].text)
        case .generated(let index) where generatedCandidates.indices.contains(index):
            return (generatedCandidates[index], generatedCandidates[index])
        case .correction(let index) where corrections.indices.contains(index) && corrections[index].candidate.coversInput:
            return (corrections[index].candidate.text, corrections[index].candidate.genuine)
        default:
            return nil
        }
    }

    private func chooseEmoji(_ index: Int) -> [KeyboardEdit] {
        guard emojiCandidates.indices.contains(index) else { return [] }
        return commitInstead(emojiCandidates[index])
    }

    private func chooseSpecial(_ index: Int) -> [KeyboardEdit] {
        guard specials.indices.contains(index) else { return [] }
        let text = specials[index].text
        if !vBuffer.isEmpty {
            vBuffer = ""
            specials = []
            slots = []
            presentations = []
            generation += 1
            commitIsForgettable = false
        pendingCommitInput = ""
        lastCommitUndo = nil
            return [.insert(text)]
        }
        return commitInstead(text)
    }

    private func refreshVBufferCandidates() {
        generation += 1
        if vBuffer.isEmpty {
            specials = []
            slots = []
            presentations = []
            return
        }
        specials = ChineseSpecialConversions.vModeCandidates(for: vBuffer, traditional: traditional)
        slots = specials.indices.map(ChineseCandidateList.Slot.special)
        presentations = specials.enumerated().map { index, item in
            let token = CandidateSelectionToken(sessionID: sessionID, generation: generation, index: index, kind: .composition)
            return CandidatePresentation(text: item.text, source: .specialConversion, consumedInputCount: 0,
                correction: nil, selectionToken: token, detailAnnotation: item.annotation)
        }
    }

    private func commitVBuffer(lead: Bool) -> [KeyboardEdit] {
        let text: String
        if lead, let first = specials.first {
            text = first.text
        } else {
            let digits = String(vBuffer.dropFirst())
            text = digits.isEmpty ? vBuffer : digits
        }
        vBuffer = ""
        specials = []
        slots = []
        presentations = []
        generation += 1
        commitIsForgettable = false
        pendingCommitInput = ""
        lastCommitUndo = nil
        return [.insert(text)]
    }

    // MARK: Letters no pinyin takes

    private func chooseMixed(_ index: Int) -> [KeyboardEdit] {
        guard mixed.indices.contains(index) else { return [] }
        return commitInstead(mixed[index].text)
    }

    /// Mixed readings change when the input does, its case included, and
    /// when part of it is chosen.
    private var mixedKey: String {
        casedInput + "\u{0}" + (Self.unchosen(state, keys: keyed != nil)?.chosen ?? "")
    }

    /// The input's letters as typed (cased without the echo's).
    private var casedInput: String { String(cased.prefix(Self.letters(state.input).count)) }

    /// Some letter of the composition was typed as a capital.
    private var hasCapitals: Bool {
        isComposing && cased.contains(where: \.isUppercase)
    }

    /// `unchosen` with the letters as typed.
    private var casedUnchosen: (chosen: String, rest: String)? {
        guard let (chosen, rest) = Self.unchosen(state, keys: keyed != nil) else { return nil }
        let typed = casedInput
        guard typed.count >= rest.count else { return (chosen, rest) }
        return (chosen, String(typed.suffix(rest.count)))
    }

    private static func letters(_ text: String) -> String { text.filter { $0 != "'" && $0 != " " } }

    /// `text` (a preedit or input) with its trailing letters cased as `typed`
    /// ends, so the capitals typed show; text already chosen stays.
    static func recased(_ text: String, as typed: String) -> String {
        var typed = Array(typed)
        var result: [Character] = []
        for character in text.reversed() {
            if character.isASCII, character.isLetter, let last = typed.last, last.lowercased() == String(character) {
                result.append(last)
                typed.removeLast()
            } else {
                result.append(character)
            }
        }
        return String(result.reversed())
    }

    /// Commits the letters as typed, capitals kept, after any chosen text.
    private func refreshLiteralBufferCandidates() {
        generation += 1
        guard let text = literalText else {
            slots = []
            presentations = []
            return
        }
        slots = []
        let token = CandidateSelectionToken(sessionID: sessionID, generation: generation, index: 0, kind: .composition)
        presentations = [
            CandidatePresentation(text: text, source: .conversion, consumedInputCount: 0,
                                  correction: nil, selectionToken: token)
        ]
    }

    private func commitLiteralBuffer() -> [KeyboardEdit] {
        guard let text = literalText else { return [] }
        literalBuffer = nil
        let cleared = run(.clear)
        clearSuggestions()
        commitIsForgettable = false
        pendingCommitInput = ""
        lastCommitUndo = nil
        return cleared + [.insert(text)]
    }

    /// 双拼: the text chosen so far and the keys typed after it, cased as
    /// typed. Rime's preedit may respell keys (jv as ju), so only its count
    /// of keys is taken.
    private var shuangpinTypedKeys: (chosen: String, rest: String)? {
        guard keyed is ShuangpinScheme else { return nil }
        let preedit = state.preedit.isEmpty ? state.input : state.preedit
        let chosen = String(preedit.prefix { !$0.isASCII })
        let count = preedit.dropFirst(chosen.count).filter { $0.isASCII && $0 != " " && $0 != "'" }.count
        return (chosen, String(casedInput.suffix(count)))
    }

    private var typedLiteralBase: String {
        // Return commits the 双拼 keys as typed: mixed with English, the
        // pinyin they read as was rarely what was meant.
        if let typed = shuangpinTypedKeys { return typed.chosen + typed.rest }
        if let keyed {
            let chosen = Self.unchosen(state, keys: true)?.chosen ?? ""
            let rest = String((state.preedit.isEmpty ? state.input : state.preedit).dropFirst(chosen.count))
            // Return commits the raw ASCII codes in Cangjie/Quick, not radical glyphs.
            if isShapeCode { return chosen + rest.filter { $0 != " " && $0 != "'" } }
            return chosen + keyed.readings(ofPreedit: rest).joined()
        }
        return (Self.unchosen(state, keys: keyed != nil)?.chosen ?? "") + (casedUnchosen?.rest ?? Self.recased(state.input, as: casedInput))
    }

    private func commitTyped() -> [KeyboardEdit] {
        let edits = settle()
        guard isComposing else { return edits }
        let text = nineKey
            ? open.chosen + NineKeyPinyin.letters(of: open.input, hint: state.candidates.first?.comment)
            : typedLiteralBase
        let cleared = run(.clear)
        clearSuggestions()
        commitIsForgettable = false
        pendingCommitInput = ""
        lastCommitUndo = nil
        return edits + cleared + [.insert(text)]
    }

    /// Text chosen from the start of the input (为什么这 of wsm|zhegeshurufavime)
    /// and the letters after it, which Rime's preedit spells with spaces.
    /// Nil unless those letters are what the input ends with.
    /// With `digits`, nine-key digits stand for letters.
    /// With `keys`, every ASCII character is a typed key: 注音 types ㄅ as 1 and ㄝ as a comma.
    static func unchosen(_ state: RimeState, digits: Bool = false, keys: Bool = false) -> (chosen: String, rest: String)? {
        let chosen = String(state.preedit.prefix {
            !$0.isASCII || (!keys && !($0.isLetter || $0 == " " || $0 == "'" || (digits && NineKeyPinyin.isDigit($0))))
        })
        let rest = String(state.preedit.dropFirst(chosen.count).filter {
            keys ? $0.isASCII && $0 != " " && $0 != "'"
                : ("a"..."z").contains($0) || (digits && NineKeyPinyin.isDigit($0))
        })
        guard !rest.isEmpty else { return nil }
        let typed = state.input.filter { $0 != "'" }
        if typed.hasSuffix(rest) { return (chosen, rest) }
        // The preedit spells lue and nue as lve and nve; the input keeps what was typed.
        let u: (String) -> String = { $0.replacingOccurrences(of: "v", with: "u") }
        guard !keys, u(typed).hasSuffix(u(rest)) else { return nil }
        return (chosen, String(typed.suffix(rest.count)))
    }

    /// The end of `input` holding its last `count` letters and digits, with
    /// the breaks among them.
    static func suffix(of input: String, spelling count: Int) -> String {
        var remaining = count
        var start = input.endIndex
        while remaining > 0, start > input.startIndex {
            start = input.index(before: start)
            if input[start] != "'" && input[start] != " " { remaining -= 1 }
        }
        return String(input[start...])
    }

    // MARK: Leading syllable

    /// The open input before a syllable was picked, Rime's first syllable
    /// for it, and the input the pick made; kept while that input stands.
    private var leadingPick: (original: String, natural: String?, picked: String)?

    /// The input the syllable column reads: from before a pick while it stands.
    private var leadingBase: (input: String, natural: String?) {
        if let leadingPick, leadingPick.picked == state.input, Self.unchosen(state, keys: keyed != nil)?.chosen.isEmpty != false {
            return (leadingPick.original, leadingPick.natural)
        }
        return (open.input, currentLeadingSyllable)
    }

    /// The input's own readings of its start, then other spellings of the
    /// one in use (fuzzy sounds, neighbouring keys) as corrections.
    private var leadingColumn: (exact: [String], corrections: [String], anchor: String?) {
        if nineKey {
            guard isComposing, echo.isEmpty, let digits = NineKeyPinyin.openDigits(open.input) else { return ([], [], nil) }
            let options = NineKeyPinyin.options(for: digits, preferring: nineKeyNatural)
            return (options, [], options.first)
        }
        guard isComposing, echo.isEmpty, !hasCapitals, keyed == nil else { return ([], [], nil) }
        let base = leadingBase
        // A single option still shows, so the column stays put while the
        // input is chosen piece by piece.
        let exact = PinyinLeadingSyllable.options(for: Self.letters(base.input))
        guard let anchor = base.natural.flatMap({ exact.contains($0) ? $0 : nil }) ?? exact.first else { return ([], [], nil) }
        return (exact, PinyinLeadingSyllable.alternatives(to: anchor, excluding: Set(exact)), anchor)
    }

    public var leadingSyllables: [String] {
        let column = leadingColumn
        return column.exact + column.corrections
    }

    public var correctedLeadingSyllables: Set<String> { Set(leadingColumn.corrections) }

    /// The syllable Rime reads the first digits of the open input as.
    private var nineKeyNatural: String? {
        let input = open.input
        let picked = NineKeyPinyin.segments(input).prefix { if case .letters = $0 { true } else { false } }.count
        let reading = NineKeyPinyin.reading(of: input, hint: state.candidates.first?.comment)
        return reading.indices.contains(picked) ? reading[picked] : nil
    }

    public var currentLeadingSyllable: String? {
        guard isComposing else { return nil }
        if nineKey { return nineKeyNatural }
        if keyed != nil { return nil }
        if let picked = pickedSyllables(state).first { return picked }
        let chosen = Self.unchosen(state, keys: keyed != nil)?.chosen ?? ""
        return PinyinLeadingSyllable.first(ofPreedit: String(state.preedit.dropFirst(chosen.count)))
    }

    /// Reads the open input as starting with `syllable`, so the list shows
    /// what starts with it; a correction respells the syllable in use.
    /// Text chosen before it is committed first, since Rime takes a new input
    /// whole.
    public func chooseLeadingSyllable(_ syllable: String) -> [KeyboardEdit] {
        cancelGlides()
        clearScoreHistory()
        if nineKey { return chooseNineKeySyllable(syllable) }
        let column = leadingColumn
        guard candidatesAreCurrent, let anchor = column.anchor,
              column.exact.contains(syllable) || column.corrections.contains(syllable) else { return [] }
        let base = leadingBase
        // Rime's own syllable is spelled out too, so the whole list follows it.
        let input = column.exact.contains(syllable) ? PinyinLeadingSyllable.input(base.input, leadingWith: syllable)
            : PinyinLeadingSyllable.input(base.input, replacing: anchor.count, with: syllable)
        let chosen = open.chosen
        leadingPick = (base.input, base.natural, input)
        guard !chosen.isEmpty else {
            if input != state.input { enqueue(.setInput(input)) }
            return []
        }
        // The new input goes in before returning, so the keyboard sees the
        // composition go on and keeps the panel open.
        let edits = run(.clear) + [.insert(chosen)]
        clearSuggestions()
        commitIsForgettable = false
        pendingCommitInput = ""
        lastCommitUndo = nil
        return edits + run(.setInput(input))
    }

    /// The syllables picked from the column that still stand at the start of
    /// the open input: the leading pick in full pinyin, every picked syllable
    /// before the digits in nine-key.
    private func pickedSyllables(_ next: RimeState) -> [String] {
        if nineKey {
            return NineKeyPinyin.segments(nineKeyOpenInput(next)).prefix { if case .letters = $0 { true } else { false } }.compactMap {
                if case .letters(let syllable) = $0 { syllable } else { nil }
            }
        }
        guard let leadingPick, leadingPick.picked == next.input, Self.unchosen(next, keys: keyed != nil)?.chosen.isEmpty != false,
              let syllable = next.input.split(separator: "'").first else { return [] }
        return [String(syllable)]
    }

    /// Rime still reads a picked syllable as the start of a longer one (xia
    /// as xian or xiao) or across a break (xia as xi + a), so after a pick
    /// the list keeps only candidates whose characters read as the picked
    /// syllables; anything the lexicon cannot read stays.
    private func nineKeyOpenInput(_ next: RimeState) -> String {
        if let (chosen, rest) = Self.unchosen(next, digits: true), !chosen.isEmpty {
            return Self.suffix(of: next.input, spelling: rest.count)
        }
        return next.input
    }

    /// The first syllable the column highlights for `next` before any pick.
    private func naturalSyllable(_ next: RimeState) -> String? {
        if nineKey {
            let input = nineKeyOpenInput(next)
            guard NineKeyPinyin.segments(input).first.map({ if case .letters = $0 { false } else { true } }) ?? false else { return nil }
            return NineKeyPinyin.reading(of: input, hint: next.candidates.first?.comment).first
        }
        guard keyed == nil, !next.input.contains(where: \.isUppercase) else { return nil }
        let chosen = Self.unchosen(next, keys: keyed != nil)?.chosen ?? ""
        return PinyinLeadingSyllable.first(ofPreedit: String(next.preedit.dropFirst(chosen.count)))
    }

    /// Before a pick the column highlights Rime's first syllable, but the
    /// shorter candidates may start with a longer one (xin for xi'nan); those
    /// reading as the highlighted syllable move ahead of the rest, behind the
    /// candidates that cover the whole input.
    private func followingNaturalSyllable(_ next: RimeState) -> [RimeCandidate] {
        guard let natural = naturalSyllable(next), let lexicon = ChinesePinyinLexicon.bundled else { return next.candidates }
        let lead = next.candidates.prefix { $0.coversInput }
        var following: [RimeCandidate] = [], others: [RimeCandidate] = []
        for candidate in next.candidates.dropFirst(lead.count) {
            if let first = candidate.genuine.unicodeScalars.first, let readings = lexicon.readings[first], !readings.contains(natural) {
                others.append(candidate)
            } else {
                following.append(candidate)
            }
        }
        return Array(lead) + following + others
    }

    /// Where each listed candidate sits in Rime's own list, once the list is
    /// filtered or reordered; nil while it is Rime's.
    private var rimeOrder: (indices: [Int], rimeCount: Int)?

    /// Rime's index for the candidate listed at `index`; past the list, the
    /// engine's split candidates, which follow Rime's whole list.
    private func rimeIndex(_ index: Int) -> Int {
        guard let rimeOrder else { return index }
        return rimeOrder.indices.indices.contains(index) ? rimeOrder.indices[index]
            : index - rimeOrder.indices.count + rimeOrder.rimeCount
    }

    private static func order(of candidates: [RimeCandidate], in rime: [RimeCandidate]) -> (indices: [Int], rimeCount: Int) {
        var unused = Array(rime.indices)
        let indices = candidates.map { candidate in
            let at = unused.firstIndex { rime[$0] == candidate } ?? 0
            return unused.isEmpty ? 0 : unused.remove(at: at)
        }
        return (indices, rime.count)
    }

    private func keepingPickedSyllables(_ next: RimeState) -> [RimeCandidate] {
        let picked = pickedSyllables(next)
        guard !picked.isEmpty else { return followingNaturalSyllable(next) }
        guard let lexicon = ChinesePinyinLexicon.bundled else { return next.candidates }
        let kept = next.candidates.filter { candidate in
            for (character, syllable) in zip(candidate.genuine.unicodeScalars, picked) {
                guard let readings = lexicon.readings[character] else { return true }
                if !readings.contains(syllable) { return false }
            }
            return true
        }
        return kept.isEmpty ? next.candidates : kept
    }

    /// Spells the open input's first digits as `syllable`, so the list
    /// shows what starts with it; Backspace takes the pick back.
    private func chooseNineKeySyllable(_ syllable: String) -> [KeyboardEdit] {
        guard candidatesAreCurrent, leadingColumn.exact.contains(syllable),
              let input = NineKeyPinyin.input(open.input, picking: syllable) else { return [] }
        let chosen = open.chosen
        guard !chosen.isEmpty else {
            enqueue(.setInput(input))
            return []
        }
        let edits = run(.clear) + [.insert(chosen)]
        clearSuggestions()
        commitIsForgettable = false
        pendingCommitInput = ""
        lastCommitUndo = nil
        return edits + run(.setInput(input))
    }

    // MARK: Spelling corrections

    private func clearCorrections() {
        correctionRequest?.cancel()
        correctionRequest = nil
        correctionInput = ""
        corrections = []
        wordCorrections = []
        sentenceCorrection = nil
        sentenceLeads = false
        sentenceRequest?.cancel()
        sentenceRequest = nil
        sentenceInput = ""
        correctionLeads = false
        clearGeneration()
    }

    /// A correction is for the open input: with nothing chosen Rime takes
    /// its spelling and learns it; after a chosen start both go out together.
    private func chooseCorrection(_ index: Int) -> [KeyboardEdit] {
        guard corrections.indices.contains(index) else { return [] }
        let (spelling, candidate) = corrections[index]
        // A Shuangpin correction was looked up as pinyin, so it goes in as is.
        guard open.chosen.isEmpty, keyed == nil else { return commitInstead(candidate.text) }
        enqueue(.selectSpelling(input: spelling, text: candidate.genuine))
        return []
    }

    /// Looks other spellings of the open input up when
    /// Rime reads it poorly; a key typed meanwhile cancels it.
    private func scheduleCorrections() {
        let input = open.input, key = openKey
        guard !nineKey, keyed == nil, correctionInput != key, isComposing, echo.isEmpty, !hasCapitals,
              PinyinSpellingCorrection.wantsCorrection(input, top: state.candidates.first) else { return }
        let request = ChineseCandidateRanking.Request(deadline: .infinity)
        correctionRequest = request
        correctionInput = key
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.pauseDelay) { [weak self] in
            guard let self, self.correctionRequest === request, !request.isCancelled else { return }
            let spellings = PinyinSpellingCorrection.spellings(for: input)
            guard !spellings.isEmpty else { self.correctionRequest = nil; return }
            self.engine.lookUp(spellings, limit: 4, isCancelled: { request.isCancelled }) { [weak self] found in
                MainActor.assumeIsolated { self?.finishCorrections(found, key: key, request: request) }
            }
        }
    }

    private func finishCorrections(_ found: [(spelling: String, candidates: [RimeCandidate])], key: String,
                                   request: ChineseCandidateRanking.Request) {
        guard correctionRequest === request, !request.isCancelled, openKey == key else { return }
        correctionRequest = nil
        let active = exclusionsActive
        var seen: Set<String> = []
        let phrases = found.compactMap { item -> (spelling: String, candidate: RimeCandidate)? in
            guard let phrase = PinyinSpellingCorrection.phrase(in: item.candidates),
                  seen.insert(phrase.text).inserted,
                  LearningExclusionPolicy.allowsLearning(phrase.genuine, active: active, list: exclusions),
                  !blocklist.matches(phrase.genuine) else { return nil }
            return (item.spelling, phrase)
        }
        guard !phrases.isEmpty, correctionArrival("word") != .dropped else { return }
        // Commoner words first; equal ones keep the order of their edits.
        wordCorrections = phrases.enumerated().sorted {
            $0.element.candidate.quality == $1.element.candidate.quality
                ? $0.offset < $1.offset : $0.element.candidate.quality > $1.element.candidate.quality
        }.prefix(Self.shownCorrections).map(\.element)
        guard !wordCorrections.isEmpty else { return }
        refreshCorrections()
    }

    /// The sentence correction first, then the word ones, each phrase once.
    /// They come after the list shows, so they go after its first unless the
    /// model clearly prefers the sentence correction.
    private func refreshCorrections() {
        collectCorrections()
        guard round == nil else { return }
        show(shownCandidates, order: order, pauseUpdate: true)
        if received == sent { onCandidatesChange?() }
    }

    private func collectCorrections() {
        var seen: Set<String> = []
        let all = (sentenceCorrection.map { [$0] } ?? []) + wordCorrections
        corrections = Array(all.filter { seen.insert($0.candidate.text).inserted }.prefix(Self.shownCorrections))
        correctionLeads = sentenceLeads && sentenceCorrection != nil
    }

    // MARK: Sentence correction

    /// After a short pause, scores the shown sentence token by token, looks
    /// up spellings one edit away around its weakest tokens, and weighs what
    /// Rime makes of them against it (ChineseSentenceCorrection). Shuangpin
    /// keys get key slips that keep every pair a syllable. A key typed
    /// meanwhile cancels it.
    private func scheduleSentenceCorrection() {
        let input = open.input, key = openKey
        let storage = JapaneseCandidateWorker.LanguageModelStorage.shared
        let shuangpin = keyed as? ShuangpinScheme
        let bopomofo = keyed is Bopomofo
        let nineKey = self.nineKey
        // Full pinyin: letters whose touch landed near a neighbour are searched
        // even where the sentence reads well, and open two or three letters,
        // too short to search otherwise, to the slips there alone.
        let borders = keyed == nil && !nineKey ? touchEvidence.borderIndices(input: input) : []
        let touchOpened = !borders.isEmpty && (2...3).contains(input.count) && input.allSatisfy { ("a"..."z").contains($0) }
        guard keyed == nil || shuangpin != nil || bopomofo, sentenceInput != key, isComposing, echo.isEmpty, round == nil,
              usesModel, !hasCapitals, ChineseSentenceCorrection.isEnabled,
              nineKey ? ChineseSentenceCorrection.wantsNineKey(input)
                  : bopomofo ? ChineseSentenceCorrection.wantsBopomofo(input)
                  : ChineseSentenceCorrection.wants(input, semicolon: shuangpin?.usesSemicolon == true) || touchOpened,
              storage.isReady(for: .chinese), !storage.isSuspended else { return }
        let literal = order.first.flatMap { shownCandidates.indices.contains($0) ? shownCandidates[$0] : nil }
        let covers = literal.map { $0.coversInput && $0.genuine.unicodeScalars.contains(where: { $0.properties.isIdeographic }) } ?? false
        // Shuangpin, 注音, or full-pinyin keys that are no valid syllable sequence
        // (e.g. a stray i/u/v) leave Rime no full sentence; the corrections are
        // weighed among themselves.
        let unspelled = shuangpin.map { $0.syllables(ofKeys: input) == nil }
            ?? (bopomofo ? Bopomofo.shared.syllables(ofKeys: input) == nil
                : (!nineKey && !covers && PinyinSpellingCorrection.abbreviationCount(Array(input)) == nil))
        guard covers || unspelled, literal != nil || bopomofo else { return }
        // On keys a dictionary word keeps rank 1, as generation's lead does.
        let protected = (keyed != nil || nineKey) && literal.map { $0.userPhrase || !$0.sentence } == true
        let hint = literal?.comment
        let request = ChineseCandidateRanking.Request(deadline: .infinity)
        sentenceRequest?.cancel()
        sentenceRequest = request
        sentenceInput = key
        let context = generationContext
        let text = covers ? literal?.genuine ?? "" : ""
        let allowPhonetic = !bopomofo && !nineKey && shuangpin == nil
            && !fuzzyPinyin.contains(.initials) && ChinesePhoneticCorrection.isEnabled
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.pauseDelay) { [weak self] in
            guard let self, self.sentenceRequest === request, !request.isCancelled else { return }
            JapaneseCandidateWorker.modelQueue.async {
                let ranAt = KeyboardPerformance.start()
                defer { KeyboardPerformance.record(.chineseModelCorrection, since: ranAt) }
                VimeKVBatchLanguageModel.interruptCalls { request.isCancelled || storage.isSuspended }
                defer { VimeKVBatchLanguageModel.interruptCalls(when: nil) }
                var found: (score: Double?, spellings: [(spelling: String, edit: ChineseSentenceCorrection.Edit)])?
                if !request.isCancelled, !storage.isSuspended, let model = storage.chineseModel {
                    if bopomofo, !covers {
                        found = (nil, ChineseSentenceCorrection.bopomofoSpellings(
                            for: input, windows: ChineseSentenceCorrection.bopomofoUnspelledWindows(input: input)))
                    } else if bopomofo {
                        if let tokens = try? model.tokenScores(context: context, text: text) {
                            let windows = ChineseSentenceCorrection.bopomofoWindows(tokens: tokens, input: input)
                            found = (tokens.reduce(0) { $0 + $1.logProbability },
                                     ChineseSentenceCorrection.bopomofoSpellings(for: input, windows: windows))
                        }
                    } else if nineKey {
                        if let tokens = try? model.tokenScores(context: context, text: text) {
                            let windows = ChineseSentenceCorrection.nineKeyWindows(
                                tokens: tokens, input: input, reading: NineKeyPinyin.reading(of: input, hint: hint))
                            found = (tokens.reduce(0) { $0 + $1.logProbability },
                                     ChineseSentenceCorrection.nineKeySpellings(for: input, windows: windows))
                        }
                    } else if !covers, let shuangpin {
                        found = (nil, ChineseSentenceCorrection.shuangpinSpellings(for: input, scheme: shuangpin, windows: nil))
                    } else if !covers {
                        var list = ChineseSentenceCorrection.spellings(for: input, windows: nil, touched: Set(borders))
                        if allowPhonetic {
                            list += ChinesePhoneticCorrection.spellings(
                                for: input, windows: nil, excluding: Set(list.map(\.spelling)))
                        }
                        found = (nil, list)
                    } else if let lexicon = ChinesePinyinLexicon.bundled,
                              let tokens = try? model.tokenScores(context: context, text: text) {
                        let score = tokens.reduce(0) { $0 + $1.logProbability }
                        if let shuangpin {
                            let windows = ChineseSentenceCorrection.shuangpinWindows(tokens: tokens, input: input)
                            found = (score, ChineseSentenceCorrection.shuangpinSpellings(for: input, scheme: shuangpin, windows: windows))
                        } else {
                            var windows = ChineseSentenceCorrection.windows(tokens: tokens, text: text, input: input, lexicon: lexicon)
                            let touched = borders.map { $0...$0 }
                            if touchOpened { windows = touched } else if !touched.isEmpty, let weak = windows { windows = weak + touched }
                            var list = ChineseSentenceCorrection.spellings(for: input, windows: windows, touched: Set(borders))
                            if allowPhonetic {
                                list += ChinesePhoneticCorrection.spellings(
                                    for: input, windows: windows, excluding: Set(list.map(\.spelling)))
                            }
                            found = (score, list)
                        }
                    }
                }
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        self.lookUpSentenceSpellings(found, literal: text, protected: protected,
                                                     syllables: shuangpin.map { scheme in { scheme.syllables(ofKeys: $0) } }
                                                         ?? (bopomofo ? { Bopomofo.shared.syllables(ofKeys: $0) } : nil),
                                                     nineKey: nineKey, key: key, context: context, request: request)
                    }
                }
            }
        }
    }

    private func lookUpSentenceSpellings(_ found: (score: Double?, spellings: [(spelling: String, edit: ChineseSentenceCorrection.Edit)])?,
                                         literal: String, protected: Bool, syllables: ((String) -> [String]?)?,
                                         nineKey: Bool = false, key: String, context: String,
                                         request: ChineseCandidateRanking.Request) {
        guard sentenceRequest === request, !request.isCancelled, openKey == key else { return }
        guard let found, !found.spellings.isEmpty else { sentenceRequest = nil; return }
        let edits = Dictionary(found.spellings.map { ($0.spelling, $0.edit) }, uniquingKeysWith: { first, _ in first })
        // Lookups run on the pinyin schema: Shuangpin and 注音 keys go as
        // their syllables, apart, and come back under their keys.
        var keysOf: [String: String] = [:]
        let lookups = found.spellings.map { item -> String in
            guard let spelled = syllables?(item.spelling) else { return item.spelling }
            let pinyin = spelled.joined(separator: "'")
            keysOf[pinyin] = item.spelling
            return pinyin
        }
        engine.lookUp(lookups, limit: ChineseSentenceCorrection.lookupLimit, nineKey: nineKey, yieldsToTyping: nineKey,
                      isCancelled: { request.isCancelled }) { [weak self] looked in
            MainActor.assumeIsolated {
                guard let self, self.sentenceRequest === request, !request.isCancelled, self.openKey == key else { return }
                let converted = looked.map { (spelling: keysOf[$0.spelling] ?? $0.spelling, candidates: $0.candidates) }
                let active = self.exclusionsActive, list = self.exclusions, blocklist = self.blocklist
                let typedKeys = key.components(separatedBy: "\u{0}").last ?? ""
                let evidence = self.touchEvidence
                let options = ChineseSentenceCorrection.options(converted, edits: edits, literal: literal,
                                                                touch: { evidence.neighbourPenalty(input: typedKeys, spelling: $0) }) {
                    LearningExclusionPolicy.allowsLearning($0, active: active, list: list) && !blocklist.matches($0)
                }
                guard ChineseSentenceCorrection.needsScoring(options, literal: found.score) else {
                    self.sentenceRequest = nil
                    return
                }
                self.scoreSentenceOptions(options, literal: found.score, text: literal, protected: protected,
                                          context: context, key: key, request: request)
            }
        }
    }

    private func scoreSentenceOptions(_ options: [ChineseSentenceCorrection.Option], literal: Double?, text: String, protected: Bool,
                                      context: String, key: String, request: ChineseCandidateRanking.Request) {
        let storage = JapaneseCandidateWorker.LanguageModelStorage.shared
        JapaneseCandidateWorker.modelQueue.async { [weak self] in
            let ranAt = KeyboardPerformance.start()
            defer { KeyboardPerformance.record(.chineseModelCorrection, since: ranAt) }
            let stop = { request.isCancelled || storage.isSuspended }
            VimeKVBatchLanguageModel.interruptCalls(when: stop)
            defer { VimeKVBatchLanguageModel.interruptCalls(when: nil) }
            var scores: [Double]?
            if !stop(), let model = storage.chineseModel {
                scores = try? ChinesePrefixScoring.scores(
                    context: context, candidates: options.map(\.candidate.genuine),
                    model: model.batch, tokenizer: model.tokenizer, cancelled: stop)
            }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, self.sentenceRequest === request, !request.isCancelled, self.openKey == key else { return }
                    self.sentenceRequest = nil
                    // Only pinyin keys say whether they are full syllables;
                    // Shuangpin keys read as pinyin would almost never be.
                    let typed = self.keyed == nil && !self.nineKey ? key.components(separatedBy: "\u{0}").last : nil
                    guard let scores,
                          let decision = ChineseSentenceCorrection.decide(literal: literal, text: text, options: options,
                                                                          scores: scores, protected: protected, typed: typed,
                                                                          lexicon: typed == nil ? nil : ChinesePinyinLexicon.bundled)
                    else { return }
                    let arrival = self.correctionArrival("sentence")
                    guard arrival != .dropped else { return }
                    self.sentenceCorrection = (decision.option.spelling, decision.option.candidate)
                    // It was weighed against Rime's sentence: a generated
                    // sentence that took the lead meanwhile keeps it, rather
                    // than the lead changing twice in a row.
                    self.sentenceLeads = decision.leads && arrival == .onTime && (!self.generatedLeads || (self.keyed == nil
                        && ChineseSentenceCorrection.overtakesGenerated(decision, typed: typed ?? "",
                                                                        generatedScore: self.generatedLeadScore)))
                    if self.sentenceLeads { self.leadBeforeLateCorrection = self.presentations.first?.text }
                    self.refreshCorrections()
                }
            }
        }
    }

    // MARK: Sentence generation

    private func cancelSentenceGeneration() {
        generationRequest?.cancel()
        generationRequest = nil
    }

    private func clearGeneration() {
        cancelSentenceGeneration()
        generationInput = ""
        personalization?.extraIndex = nil
        findsMore = false
        generatedCandidates = []
        generatedLeads = false
        generatedLeadScore = nil
    }

    /// Commits a generated whole sentence and records it in the contextual
    /// learning cache just like a Rime-selected candidate.
    private func chooseGenerated(_ index: Int) -> [KeyboardEdit] {
        guard generatedCandidates.indices.contains(index) else { return [] }
        let text = generatedCandidates[index]
        let prevText = leftContextProvider?() ?? ""
        let inputForCommit = negativeFeedbackInputKey
        let committed = open.chosen + text
        let spelling = pendingSpelling, field = pendingField, skip = pendingSkip, metrics = pendingMetrics
        let edits = commitInstead(text)
        if !english, !committed.isEmpty {
            let trackUndo = !inputForCommit.isEmpty
            learningCache?.record(
                prevText: prevText,
                committed: committed,
                input: inputForCommit,
                clearsPenalty: !trackUndo,
                exclusionsActive: exclusionsActive,
                exclusionList: exclusions
            )
            if trackUndo {
                lastCommitUndo = (document: learningContextProvider?()?.document,
                                  prevText: prevText, input: inputForCommit, text: committed,
                                  at: ProcessInfo.processInfo.systemUptime, deletes: 0, spelling: spelling, field: field, skip: skip, metrics: metrics)
            }
        }
        return edits
    }

    /// Full pinyin keys eligible for whole-sentence generation: plain pinyin as
    /// typed, Shuangpin complete syllables only (no trailing half-syllable), or
    /// Bopomofo complete syllables (tones ignored), either ending on an initial. Shape layouts (Cangjie/Quick)
    /// return nil and never trigger generation.
    private var generationPinyinKeys: String? {
        guard !hasCapitals else { return nil }
        let input = open.input
        guard let keyed else { return input }
        if let shuangpin = keyed as? ShuangpinScheme {
            // A last lone key reads as its initial, as a pause in full pinyin
            // ends on one (ni'hao'sh); a break after each syllable keeps two
            // keys one character.
            return shuangpin.separatedPinyin(ofKeys: input)
        }
        if let bopomofo = keyed as? Bopomofo {
            return bopomofo.pinyin(ofKeys: input, endingInitial: true)
        }
        return nil
    }

    /// Returns the current lead candidate in simplified form (nil when Rime's lead stops
    /// short of the input), its display form (traditional when traditional output is active),
    /// and whether it is protected from being displaced (user phrase, learned word, or
    /// whole-input Rime dictionary word).
    private func currentGenerationLead() -> (simplified: String?, display: String?, protected: Bool)? {
        guard let firstSlot = slots.first else { return nil }
        switch firstSlot {
        case .rime(let index):
            guard shownCandidates.indices.contains(index) else { return nil }
            let candidate = shownCandidates[index]
            if candidate.coversInput {
                guard candidate.genuine.unicodeScalars.contains(where: { $0.properties.isIdeographic }) else { return nil }
                return (candidate.genuine, candidate.text, candidate.userPhrase || !candidate.sentence)
            }
            return (nil, candidate.text, candidate.userPhrase)
        case .phrase(let index):
            guard phrases.indices.contains(index) else { return nil }
            let text = phrases[index].text
            return (text, text, true)
        case .contact(let index):
            guard contactCandidates.indices.contains(index) else { return nil }
            let text = contactCandidates[index]
            return (text, text, true)
        case .correction(let index):
            guard corrections.indices.contains(index) else { return nil }
            let candidate = corrections[index].candidate
            return (candidate.genuine, candidate.text, true)
        case .mixed(let index):
            guard mixed.indices.contains(index) else { return nil }
            // A stitched sentence is a reading like Rime's, open to generation.
            return (mixed[index].genuine, mixed[index].text, !(stitchedLead && index == 0))
        case .special(let index):
            guard specials.indices.contains(index) else { return nil }
            let text = specials[index].text
            return (text, text, true)
        case .generated, .emoji:
            return nil
        }
    }

    /// After the same short pause as sentence correction, runs v2 task-mode
    /// whole-sentence generation and weighs its candidates against the current
    /// lead. Any new keystroke, candidate change, or commit cancels it immediately.
    private func scheduleSentenceGeneration() {
        let key = openKey
        let storage = JapaneseCandidateWorker.LanguageModelStorage.shared
        guard generationInput != key, isComposing, echo.isEmpty, round == nil, usesModel,
              ChineseSentenceGeneration.isEnabled else { return }
        let usesDigits = nineKey
        let keys: String
        if usesDigits {
            guard open.chosen.isEmpty, ChineseSentenceGeneration.NineKey.wants(open.input) else { return }
            keys = open.input
        } else {
            guard !hasCapitals, let pinyin = generationPinyinKeys,
                  ChineseSentenceGeneration.wants(pinyin) else { return }
            keys = pinyin
        }
        guard storage.isReady(for: .chinese), !storage.isSuspended,
              storage.chineseModelVersion == .v3,
              let lead = currentGenerationLead(), !usesDigits || lead.simplified != nil else { return }

        let scheduledTraditional = traditional
        let transform: (@Sendable (String) -> String?)?
        if scheduledTraditional {
            guard let config = engine.activeOpenCCConfig else { return }
            transform = { text in RimeEngine.convertOpenCC(text, config: config) }
        } else {
            transform = nil
        }

        let request = ChineseCandidateRanking.Request(deadline: .infinity)
        generationRequest?.cancel()
        generationRequest = request
        generationInput = key
        let scheduledSent = sent
        let context = generationContext
        let personalPrev = personalContext
        let personalInput = negativeFeedbackInputKey
        let active = exclusionsActive, list = exclusions, blocklist = blocklist
        let allows: @Sendable (String) -> Bool = { text in
            LearningExclusionPolicy.allowsLearning(text, active: active, list: list) && !blocklist.matches(text)
        }
        // Rime's whole-input words, in the order shown, weighed with the generated sentences.
        let rimePool = order.compactMap { index -> String? in
            guard shownCandidates.indices.contains(index), shownCandidates[index].coversInput else { return nil }
            return shownCandidates[index].genuine
        }

        DispatchQueue.main.asyncAfter(deadline: .now() + Self.pauseDelay) { [weak self] in
            guard let self, self.generationRequest === request, !request.isCancelled,
                  self.openKey == key, self.sent == scheduledSent, self.round == nil,
                  self.traditional == scheduledTraditional else { return }
            let timedRequest = ChineseCandidateRanking.Request(
                deadline: ProcessInfo.processInfo.systemUptime + self.generationWindow)
            self.generationRequest = timedRequest
            let finish: @MainActor (ChineseSentenceGeneration.Decision?) -> Void = { [weak self] decision in
                self?.finishSentenceGeneration(decision, key: key, scheduledSent: scheduledSent,
                                               scheduledTraditional: scheduledTraditional, request: timedRequest)
            }
            self.findsMore = false
            if usesDigits, let text = lead.simplified {
                ChineseSentenceGeneration.generateAndWeighNineKey(
                    digits: keys, leftContext: context, personalContext: personalPrev, personalInput: personalInput, cache: self.rankingCache,
                    currentLead: text, currentLeadDisplay: lead.display, leadProtected: lead.protected,
                    rimeCandidates: rimePool, request: timedRequest, allows: allows, transform: transform,
                    completion: finish)
            } else {
                self.findsMore = self.spellingFeatures.map {
                    self.personalization?.findsMore($0, day: Date().timeIntervalSince1970 / 86400) == true
                } ?? false
                ChineseSentenceGeneration.generateAndWeigh(
                    findsMore: self.findsMore,
                    keys: keys, leftContext: context, personalContext: personalPrev, personalInput: personalInput, cache: self.rankingCache,
                    currentLead: lead.simplified, currentLeadDisplay: lead.display, leadProtected: lead.protected,
                    rimeCandidates: rimePool, wholePieces: self.keyed is ShuangpinScheme, request: timedRequest,
                    allows: allows, transform: transform, completion: finish)
            }
        }
    }

    private func finishSentenceGeneration(_ decision: ChineseSentenceGeneration.Decision?, key: String,
                                          scheduledSent: Int, scheduledTraditional: Bool,
                                          request: ChineseCandidateRanking.Request) {
        guard generationRequest === request, !request.isCancelled,
              openKey == key, sent == scheduledSent, round == nil,
              traditional == scheduledTraditional,
              generatedCandidates.isEmpty else { return }
        generationRequest = nil
        guard let decision else { return }
        if !decision.candidates.isEmpty, !allowsLateUpdate("generation") { return }
        personalization?.extraIndex = decision.supplemented ? decision.candidates.indices.last : nil
        generatedCandidates = decision.candidates.map(\.text)
        generatedLeads = decision.leads && !sentenceLeads
        // Scored under generationContext, as the sentence correction is.
        generatedLeadScore = generatedLeads ? decision.candidate.modelScore : nil
        if generatedLeads { leadBeforeLateCorrection = presentations.first?.text }
        show(shownCandidates, order: order, pauseUpdate: true)
        if received == sent { onCandidatesChange?() }
        KeyboardPerformance.record(generatedLeads ? .chineseGenerationLeads : .chineseGenerationShown,
                                   since: KeyboardPerformance.start())
    }
}

/// Results handed from the engine's queue to the main thread, in order.
nonisolated final class RimeResultInbox: @unchecked Sendable {
    struct Ticket: Sendable {
        let sequence: Int
        let era: Int
        /// Echoed letters this command consumes.
        let echo: Int
        // The displayed lead can change before Rime delivers the commit.
        var skipCollocation = false
    }

    private let lock = NSLock()
    private var items: [(Ticket, RimeState)] = []

    func append(_ ticket: Ticket, _ state: RimeState) {
        lock.lock(); defer { lock.unlock() }
        items.append((ticket, state))
    }

    func take() -> [(Ticket, RimeState)] {
        lock.lock(); defer { lock.unlock() }
        defer { items.removeAll() }
        return items.sorted { $0.0.sequence < $1.0.sequence }
    }
}

/// Whether the system font cascade draws every character of a text, as
/// Scripts/ios_han_glyphs.swift decides it for the dictionaries: the font
/// picked for it is not LastResort and has a glyph. Cached per text.
@MainActor
enum SystemGlyphs {
    #if canImport(CoreText)
    private static let base = CTFontCreateUIFontForLanguage(.system, 17, "zh-Hans" as CFString)
    #endif
    private static var cache: [String: Bool] = [:]

    static func draws(_ text: String) -> Bool {
        if let known = cache[text] { return known }
        let value = text.unicodeScalars.allSatisfy { scalar in
            scalar.isASCII || draws(scalar)
        }
        if cache.count >= 4096 { cache = [:] }
        cache[text] = value
        return value
    }

    /// Without CoreText (Android) every character counts as drawn.
    private static func draws(_ scalar: Unicode.Scalar) -> Bool {
        #if canImport(CoreText)
        guard let base else { return true }
        let text = String(Character(scalar))
        let font = CTFontCreateForString(base, text as CFString, CFRange(location: 0, length: text.utf16.count))
        if (CTFontCopyPostScriptName(font) as String).hasPrefix("LastResort") { return false }
        var units = Array(text.utf16)
        var glyphs = [CGGlyph](repeating: 0, count: units.count)
        return CTFontGetGlyphsForCharacters(font, &units, &glyphs, units.count) && glyphs[0] != 0
        #else
        return true
        #endif
    }
}
