import Foundation

/// Only constructed by the opt-in extension build. No keys or candidate
/// strings are written to the preference store.
@MainActor final class ChineseActiveTrial {
    struct Options: Equatable {
        let cache, spelling, corrections: Bool
        let resetID: String?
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
