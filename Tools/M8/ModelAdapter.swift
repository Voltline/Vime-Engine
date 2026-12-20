import Foundation
@testable import VimeCore

/// Offline integration of the two experimental modules. Only the caller
/// with a calibrated public estimate can authorize a suppression.
@MainActor final class ModelAdapter: ChineseBehaviorPolicy {
    struct Estimate {
        let correct: Double
        let displaced: Double
    }
    var model = PersonalBehaviorModel()
    var day: Double = 1
    var estimate: (ChineseCorrectionKind, Int, ChineseBehaviorFeatures) -> Estimate? = { _,_,_ in nil }

    func searchBudget(for features: ChineseBehaviorFeatures) -> ChineseSearchBudget {
        guard !features.fullSyllables, features.syllableCount > 0 else { return .standard }
        // Search uses only the spelling-form posterior. No actual suggestion is exposed.
        let context = BehaviorPredictionContext(correctionKind: .abbreviationExpansion,
            lengthBucket: .from(syllableCount: features.syllableCount),
            spellingForm: features.initialsOnly ? .abbreviated : .mixedPinyin, slot: .third,
            publicCorrectProb: 0, displacedStandardMass: 0, publicWouldShow: false, timestampDays: day)
        let result = model.predict(for: context)
        guard !result.usedColdStartFallback, result.searchBudgetPreference.multiplier > 1 else { return .standard }
        return .reusePool
    }

    func deferSuggestion(_ kind: ChineseCorrectionKind, position: Int, features: ChineseBehaviorFeatures) -> Bool {
        guard let slot = BehaviorBackSlot(rawValue: position), features.syllableCount > 0,
              let q = estimate(kind,position,features),
              (0...1).contains(q.correct), (0...1).contains(q.displaced) else { return false }
        let context = BehaviorPredictionContext(
            correctionKind: kind == .sentence ? .sentenceCorrection : .spellingEdit,
            lengthBucket: .from(syllableCount: features.syllableCount),
            spellingForm: features.fullSyllables ? .fullPinyin : (features.initialsOnly ? .abbreviated : .mixedPinyin),
            slot: slot, publicCorrectProb: q.correct, displacedStandardMass: q.displaced,
            publicWouldShow: true, timestampDays: day)
        let result = model.predict(for: context)
        return !result.usedColdStartFallback && !result.isRecoveryProbe && result.shouldSuppressBackSlot
    }
}
