import Foundation

/// The options in 个性化, made while one of them is on. No keys or candidate
/// strings are written to the preference store. The stored names (`m8.…`)
/// predate the options' names and stay, so nothing learned is lost.
@MainActor final class ChinesePersonalization {
    struct Options: Equatable {
        let spelling, corrections: Bool
        var semantic = false
        let resetID: String?
        /// Changed by the app's "clear" button: clears the semantic profile only.
        var semanticClearID: String? = nil
    }
    struct Skip {
        let kind: ChineseCorrectionKind
        let fingerprint: Int
        let document: String
        let expected: String
    }

    let options: Options
    let directory: URL
    var deferred = false
    var extraIndex: Int?
    let defaults: UserDefaults
    var field: () -> String?
    private var habit: ChineseSpellingHabit
    private var skipped: [ChineseCorrectionKind: Set<Int>] = [:]
    private let key = "m8.active.forms.v1"
    private static let epoch = "m8.active.reset"
    private static let semanticEpoch = "m8.semantic.reset"

    // A reset may arrive while a keyboard still holds an old profile, or
    // between taking a settings snapshot and constructing this instance.
    private static func matchesRequests(_ options: Options, in defaults: UserDefaults) -> Bool {
        let requests = KeyboardLearningResetRequests(defaults: defaults)
        let global = requests.requestID, chinese = requests.chinese.requestID
        guard global != nil || chinese != nil else { return true }
        return options.resetID == [global ?? "", chinese ?? ""].joined(separator: "|")
    }

    private var current: Bool {
        defaults.string(forKey: Self.epoch) == options.resetID && Self.matchesRequests(options, in: defaults)
    }

    private var currentSemantic: Bool {
        current && defaults.string(forKey: ChineseInputSession.semanticClearKey) == options.semanticClearID
    }
    var selection: (CandidateSelectionToken, Skip)?
    /// Semantic nomination: the table (nil when missing or built for another
    /// model), the profile, and this round's swap for the metrics.
    let semanticTable: ChineseSemanticTable?
    private(set) var semanticProfile: ChineseSemanticProfile?
    /// Words learned today in this process, so a repeated word counts once.
    private var semanticSeen: Set<UInt64> = []
    private var semanticSeenDay = 0
    /// Counts of rounds since the last append: triggered, nominated, passed, shown.
    var semanticPending = PersonalizationMetrics()
    /// The last shown swap: the order before and after, and the nominee.
    var semanticSwap: (before: [Int], after: [Int], nominee: Int)?

    init(options: Options, defaults: UserDefaults, directory: URL, field: @escaping () -> String?) {
        self.directory = directory
        self.options = options
        self.defaults = defaults
        self.field = field
        guard Self.matchesRequests(options, in: defaults) else {
            habit = ChineseSpellingHabit()
            semanticTable = nil
            return
        }
        if defaults.string(forKey: Self.epoch) != options.resetID {
            defaults.removeObject(forKey: key)
            defaults.set(options.resetID, forKey: Self.epoch)
        }
        habit = defaults.data(forKey: key).flatMap(ChineseSpellingHabit.init(data:)) ?? ChineseSpellingHabit()
        // A learning reset, or the app's clear button, removes the profile.
        guard defaults.string(forKey: ChineseInputSession.semanticClearKey) == options.semanticClearID else {
            semanticTable = nil
            return
        }
        let semanticReset = "\(options.resetID ?? "")|\(options.semanticClearID ?? "")"
        if defaults.string(forKey: Self.semanticEpoch) != semanticReset {
            ChineseSemanticProfileStore.clear(in: defaults)
            defaults.set(semanticReset, forKey: Self.semanticEpoch)
        }
        semanticTable = options.semantic ? Self.tableProvider() : nil
        if let semanticTable {
            semanticProfile = ChineseSemanticProfileStore.load(from: defaults, fingerprint: semanticTable.fingerprint,
                                                               day: ChineseSemanticProfile.dayNumber())
        }
    }

    /// The table the option reads; tests replace it.
    nonisolated(unsafe) static var tableProvider: () -> ChineseSemanticTable? = { ChineseSemanticTable.bundled() }

    /// The profile direction to nominate with, or nil (off, no table, short evidence).
    func semanticDirection(day: Int = ChineseSemanticProfile.dayNumber()) -> [Float]? {
        guard options.semantic, field() != nil, currentSemantic else { return nil }
        return semanticProfile?.direction(day: day)
    }

    /// Learns a kept, explicitly confirmed word. The caller has checked the
    /// field, the learning permission and the exclusion list.
    func learnSemantic(_ word: String, day: Int = ChineseSemanticProfile.dayNumber()) {
        guard options.semantic, field() != nil, currentSemantic, let table = semanticTable,
              (2...4).contains(word.count), word.unicodeScalars.allSatisfy({ $0.properties.isIdeographic }),
              let vector = table.vector(word) else { return }
        if day != semanticSeenDay { semanticSeen = []; semanticSeenDay = day }
        guard semanticSeen.insert(ChineseSemanticTable.hash(word)).inserted else { return }
        // Another live session may have learned since this one opened.
        // Rebase only at confirmation, keeping per-key scoring in memory.
        guard var profile = ChineseSemanticProfileStore.loadForUpdate(from: defaults, fingerprint: table.fingerprint,
                                                                      day: day) else { return }
        profile.learn(vector, day: day)
        semanticProfile = profile
        ChineseSemanticProfileStore.save(profile, to: defaults)
    }

    /// Writes the round counts gathered since the last write.
    func flushSemantic() {
        guard semanticPending[.semanticTriggered] > 0 else { return }
        semanticPending.append(to: directory)
        semanticPending = PersonalizationMetrics()
    }

    func kept(_ features: ChineseSpellingFeatures, day: Double) {
        guard options.spelling, field() != nil, features.syllableCount > 0, current else { return }
        if let stored = defaults.data(forKey: key) {
            guard let latest = ChineseSpellingHabit(data: stored) else { return }
            habit = latest
        }
        habit.record(features.form, syllables: features.syllableCount, day: day)
        if let data = habit.data { defaults.set(data, forKey: key) }
    }

    func findsMore(_ features: ChineseSpellingFeatures, day: Double) -> Bool {
        guard options.spelling, field() != nil, !features.fullSyllables, features.syllableCount > 0, current else { return false }
        return habit.favors(features.form, syllables: features.syllableCount, day: day)
    }

    // No calibrated public probabilities on device. Only consecutive explicit
    // preferences for literal conversions count, once per distinct composition.
    // Never persist fingerprints. Accepting that correction class cancels deferral.
    private let minimum = 6

    @discardableResult func keptSkip(_ skip: Skip, text: String) -> Bool {
        guard options.corrections, field() == skip.document, text == skip.expected,
              (skipped[skip.kind]?.count ?? 0) < minimum, current else { return false }
        return skipped[skip.kind, default: []].insert(skip.fingerprint).inserted
    }

    func accepted(_ kind: ChineseCorrectionKind) { skipped[kind] = nil }

    func shouldSwap(_ kind: ChineseCorrectionKind) -> Bool {
        options.corrections && (skipped[kind]?.count ?? 0) >= minimum && field() != nil && current
    }

    func placeCorrection(_ slots: inout [ChineseCandidateList.Slot], candidates: [RimeCandidate],
                         kind: (Int) -> ChineseCorrectionKind) {
        guard slots.count >= 3, case .correction(let source) = slots[1],
              case .rime(let literal) = slots[2], candidates.indices.contains(literal),
              candidates[literal].coversInput, !candidates[literal].completion,
              shouldSwap(kind(source)) else { return }
        for (index, slot) in slots.enumerated() {
            switch slot {
            case .correction where index != 1: return
            case .rime(let i) where !candidates.indices.contains(i) || candidates[i].correction: return
            default: break
            }
        }
        slots.swapAt(1, 2)
    }
}
