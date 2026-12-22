import Foundation

/// Only constructed by the opt-in extension build. No keys or candidate
/// strings are written to the preference store.
@MainActor final class ChineseActiveTrial {
    struct Options: Equatable {
        let cache, spelling, corrections: Bool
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
    let cache: ChinesePersonalRankingCache?
    let directory: URL
    var ranking: (actual: [Int], baseline: [Int]?)?
    var deferred = false
    var extraIndex: Int?
    let defaults: UserDefaults
    var field: () -> String?
    private var model: PersonalBehaviorModel
    private var nextID: UInt64 = 0
    private var skipped: [ChineseCorrectionKind: Set<Int>] = [:]
    private let key = "m8.active.forms.v1"
    var selection: (CandidateSelectionToken, Skip)?
    /// Semantic nomination: the table (nil when missing or built for another
    /// model), the profile, and this round's swap for the metrics.
    let semanticTable: ChineseSemanticTable?
    private(set) var semanticProfile: ChineseSemanticProfile?
    /// Words learned today in this process, so a repeated word counts once.
    private var semanticSeen: Set<UInt64> = []
    private var semanticSeenDay = 0
    /// Counts of rounds since the last append: triggered, nominated, passed, shown.
    var semanticPending = M8TrialMetrics()
    /// The last shown swap: the order before and after, and the nominee.
    var semanticSwap: (before: [Int], after: [Int], nominee: Int)?

    init(options: Options, defaults: UserDefaults, directory: URL, field: @escaping () -> String?) {
        self.directory = directory
        self.options = options
        self.defaults = defaults
        self.field = field
        cache = options.cache ? .init(directory: directory, parameters: .init(capacity: .probation)) : nil
        cache?.applyResetIfNeeded(resetID: options.resetID)
        let epoch = "m8.active.reset"
        if defaults.string(forKey: epoch) != options.resetID {
            defaults.removeObject(forKey: key)
            defaults.set(options.resetID, forKey: epoch)
        }
        model = defaults.data(forKey: key).flatMap { try? PersonalBehaviorModel.decodeSnapshot($0) }
            ?? PersonalBehaviorModel()
        // A learning reset, or the app's clear button, removes the profile.
        let semanticEpoch = "m8.semantic.reset", semanticReset = "\(options.resetID ?? "")|\(options.semanticClearID ?? "")"
        if defaults.string(forKey: semanticEpoch) != semanticReset {
            ChineseSemanticProfileStore.clear(in: defaults)
            defaults.set(semanticReset, forKey: semanticEpoch)
        }
        semanticTable = options.semantic ? Self.tableProvider() : nil
        if let semanticTable {
            semanticProfile = ChineseSemanticProfileStore.load(from: defaults, fingerprint: semanticTable.fingerprint,
                                                               day: ChineseSemanticProfile.dayNumber())
        }
    }

    /// The table the trial reads; tests replace it.
    nonisolated(unsafe) static var tableProvider: () -> ChineseSemanticTable? = { ChineseSemanticTable.bundled() }

    /// The profile direction to nominate with, or nil (off, no table, short evidence).
    func semanticDirection(day: Int = ChineseSemanticProfile.dayNumber()) -> [Float]? {
        guard options.semantic, field() != nil else { return nil }
        return semanticProfile?.direction(day: day)
    }

    /// Learns a kept, explicitly confirmed word. The caller has checked the
    /// field, the learning permission and the exclusion list.
    func learnSemantic(_ word: String, day: Int = ChineseSemanticProfile.dayNumber()) {
        guard options.semantic, let table = semanticTable, var profile = semanticProfile,
              (2...4).contains(word.count), word.unicodeScalars.allSatisfy({ $0.properties.isIdeographic }),
              let vector = table.vector(word) else { return }
        // Cleared in the app since this trial began: learn nothing until the
        // keyboard reads its options again and starts afresh.
        guard defaults.string(forKey: ChineseInputSession.semanticClearKey) == options.semanticClearID else {
            semanticProfile = nil
            return
        }
        if day != semanticSeenDay { semanticSeen = []; semanticSeenDay = day }
        guard semanticSeen.insert(ChineseSemanticTable.hash(word)).inserted else { return }
        profile.learn(vector, day: day)
        semanticProfile = profile
        ChineseSemanticProfileStore.save(profile, to: defaults)
    }

    /// Writes the round counts gathered since the last write.
    func flushSemantic() {
        guard semanticPending[.semanticTriggered] > 0 else { return }
        semanticPending.append(to: directory)
        semanticPending = M8TrialMetrics()
    }

    func kept(_ features: ChineseBehaviorFeatures, day: Double) {
        guard options.spelling, field() != nil, features.syllableCount > 0 else { return }
        nextID &+= 1
        model.recordSpellingCommit(eventID: nextID, length: .from(syllableCount: features.syllableCount),
            form: features.fullSyllables ? .fullPinyin : (features.initialsOnly ? .abbreviated : .mixedPinyin), day: day)
        if let data = try? model.encodeSnapshot() { defaults.set(data, forKey: key) }
    }

    func budget(_ features: ChineseBehaviorFeatures, day: Double) -> ChineseSearchBudget {
        guard options.spelling, field() != nil, !features.fullSyllables, features.syllableCount > 0 else { return .standard }
        let prediction = model.predict(for: .init(correctionKind: .abbreviationExpansion,
            lengthBucket: .from(syllableCount: features.syllableCount),
            spellingForm: features.initialsOnly ? .abbreviated : .mixedPinyin, slot: .third,
            publicCorrectProb: 0, displacedStandardMass: 0, publicWouldShow: false, timestampDays: day))
        return prediction.searchBudgetPreference.multiplier > 1 ? .reusePool : .standard
    }

    // No calibrated public probabilities on device. Only consecutive explicit
    // preferences for literal conversions count, once per distinct composition.
    // Never persist fingerprints. Accepting that correction class cancels deferral.
    private var minimum: Int { Int(model.config.minEffectiveExposureToSuppress.rounded(.up)) }

    @discardableResult func keptSkip(_ skip: Skip, text: String) -> Bool {
        guard options.corrections, field() == skip.document, text == skip.expected,
              (skipped[skip.kind]?.count ?? 0) < minimum else { return false }
        return skipped[skip.kind, default: []].insert(skip.fingerprint).inserted
    }

    func accepted(_ kind: ChineseCorrectionKind) { skipped[kind] = nil }

    func shouldSwap(_ kind: ChineseCorrectionKind) -> Bool {
        options.corrections && (skipped[kind]?.count ?? 0) >= minimum && field() != nil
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
