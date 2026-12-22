import Foundation

/// Correction category tracked independently so a user who welcomes spelling edits
/// while disliking fuzzy-pinyin suggestions is never conflated into a single global rate.
public enum BehaviorCorrectionKind: String, Codable, CaseIterable, Hashable, Sendable {
    case spellingEdit = "spelling_edit"
    case fuzzyPinyin = "fuzzy_pinyin"
    case sentenceCorrection = "sentence_correction"
    case abbreviationExpansion = "abbreviation_expansion"
}

/// Coarse input-length bucket (low-dimensional to avoid sparse fragmentation).
public enum BehaviorInputLengthBucket: String, Codable, CaseIterable, Hashable, Sendable {
    case short = "short_1_3"
    case medium = "medium_4_5"
    case long = "long_6_plus"

    public static func from(syllableCount: Int) -> BehaviorInputLengthBucket {
        if syllableCount <= 3 { return .short }
        if syllableCount <= 5 { return .medium }
        return .long
    }
}

/// Position-agnostic spelling form of an input sequence (never tied to fixed syllable indices).
public enum BehaviorSpellingForm: String, Codable, CaseIterable, Hashable, Sendable {
    case fullPinyin = "full_pinyin"
    case mixedPinyin = "mixed_pinyin"
    case abbreviated = "abbreviated"
}

/// Hard invariant: personal behavior output may only target back slots (rank 2 or rank 3).
/// Rank 1 (index 0) is structurally unrepresentable in this type.
public enum BehaviorBackSlot: Int, Codable, CaseIterable, Hashable, Sendable {
    case second = 1
    case third = 2
}

/// Reason a feedback event must abstain from updating preference posteriors.
public enum BehaviorAbstentionReason: String, Codable, Hashable, Sendable {
    case unexposed
    case defaultSpaceUninformative
    case candidateListJumped
    case unalignedOrPolyphonic
    case externalOrPastedEdit
    case privateField
    case userDisabled
}

/// Observable outcome of a typing/selection transaction.
public enum BehaviorFeedbackOutcome: Codable, Hashable, Sendable {
    /// User explicitly selected the exposed back-slot suggestion and did not undo.
    case accepted
    /// User explicitly chose a standard candidate or revised past the exposed suggestion.
    case explicitDismiss
    /// User selected the suggestion then immediately undid via backspace.
    case undone
    /// User attempted an abbreviated/mixed input, failed to find the target, deleted,
    /// and fell back to full pinyin. Never treated as dislike of abbreviation.
    case retreatToFullPinyin
    /// Event cannot be reliably attributed; must abstain without polluting denominators.
    case abstain(BehaviorAbstentionReason)
}

/// Read-only context passed into `PersonalBehaviorModel.predict(for:)`.
public struct BehaviorPredictionContext: Equatable, Sendable {
    public let correctionKind: BehaviorCorrectionKind
    public let lengthBucket: BehaviorInputLengthBucket
    public let spellingForm: BehaviorSpellingForm
    public let slot: BehaviorBackSlot
    /// Public probability q = P(suggestion is right | input, context) from engine + LM.
    public let publicCorrectProb: Double
    /// Probability mass of the original standard candidate that this back slot would displace.
    public let displacedStandardMass: Double
    /// Whether the public baseline policy itself would display this back-slot suggestion.
    /// When false, reduce-only invariant guarantees zero suppression/activation change.
    public let publicWouldShow: Bool
    /// Optional client-provided typing-speed signal (nil when unavailable).
    public let isRushed: Bool?
    /// Monotonic relative timestamp in days for deterministic time decay and replay.
    public let timestampDays: Double

    public init(
        correctionKind: BehaviorCorrectionKind,
        lengthBucket: BehaviorInputLengthBucket,
        spellingForm: BehaviorSpellingForm,
        slot: BehaviorBackSlot,
        publicCorrectProb: Double,
        displacedStandardMass: Double,
        publicWouldShow: Bool,
        isRushed: Bool? = nil,
        timestampDays: Double
    ) {
        self.correctionKind = correctionKind
        self.lengthBucket = lengthBucket
        self.spellingForm = spellingForm
        self.slot = slot
        self.publicCorrectProb = publicCorrectProb
        self.displacedStandardMass = displacedStandardMass
        self.publicWouldShow = publicWouldShow
        self.isRushed = isRushed
        self.timestampDays = timestampDays
    }
}

/// Bounded search-budget preference emitted by the behavior model.
/// Strictly limited to relative budget allocation; never rewrites keys or elevates rank 1.
public struct BehaviorSearchBudgetPreference: Equatable, Sendable {
    /// Multiplier relative to public neutral budget (1.0 when cold-started).
    /// Clamped to `[config.minBudgetMultiplier, config.maxBudgetMultiplier]`.
    public let multiplier: Double
    /// Normalized spelling-form share weights summing to 1.0, each >= `config.minFormFloor`.
    public let formWeights: [BehaviorSpellingForm: Double]

    public init(multiplier: Double, formWeights: [BehaviorSpellingForm: Double]) {
        self.multiplier = multiplier
        self.formWeights = formWeights
    }
}

/// Read-only diagnostics for offline replay inspection and shadow auditing.
public struct BehaviorPredictionDiagnostics: Equatable, Sendable {
    public let estimatedAcceptance: Double
    public let estimatedAversion: Double
    public let estimatedFormRate: Double
    public let effectiveExposureCount: Double
    public let conflictScore: Double

    public init(
        estimatedAcceptance: Double,
        estimatedAversion: Double,
        estimatedFormRate: Double,
        effectiveExposureCount: Double,
        conflictScore: Double
    ) {
        self.estimatedAcceptance = estimatedAcceptance
        self.estimatedAversion = estimatedAversion
        self.estimatedFormRate = estimatedFormRate
        self.effectiveExposureCount = effectiveExposureCount
        self.conflictScore = conflictScore
    }
}

/// Strictly bounded output of `PersonalBehaviorModel.predict(for:)`.
/// Contains ONLY back-slot correction suppression intent and search-budget preference.
/// Structurally cannot express key rewriting or rank-1 elevation.
public struct BehaviorPrediction: Equatable, Sendable {
    /// Willingness to suppress a back-slot correction in `[0.0, 1.0]`.
    /// `0.0` matches public baseline strictly; higher values indicate stronger restraint.
    public let backSlotSuppressionIntent: Double
    /// Binary suppression recommendation for the queried back slot.
    /// Always `false` when `publicWouldShow == false` or under cold start.
    public let shouldSuppressBackSlot: Bool
    /// True only when a suppressed channel is eligible for a cooldown-gated high-q recovery probe.
    public let isRecoveryProbe: Bool
    /// Bounded search-budget preference across spelling forms for the queried length bucket.
    public let searchBudgetPreference: BehaviorSearchBudgetPreference
    /// True when insufficient personal evidence caused an exact fallback to public policy.
    public let usedColdStartFallback: Bool
    /// Non-mutating read-only diagnostic estimates.
    public let diagnostics: BehaviorPredictionDiagnostics

    public init(
        backSlotSuppressionIntent: Double,
        shouldSuppressBackSlot: Bool,
        isRecoveryProbe: Bool,
        searchBudgetPreference: BehaviorSearchBudgetPreference,
        usedColdStartFallback: Bool,
        diagnostics: BehaviorPredictionDiagnostics
    ) {
        self.backSlotSuppressionIntent = backSlotSuppressionIntent
        self.shouldSuppressBackSlot = shouldSuppressBackSlot
        self.isRecoveryProbe = isRecoveryProbe
        self.searchBudgetPreference = searchBudgetPreference
        self.usedColdStartFallback = usedColdStartFallback
        self.diagnostics = diagnostics
    }
}

/// Explicit post-interaction feedback event fed to `recordFeedback(_:)`.
public struct BehaviorFeedbackEvent: Codable, Equatable, Sendable {
    /// Caller-supplied monotonic transaction ID supporting idempotency and exact undo.
    public let eventID: UInt64
    public let correctionKind: BehaviorCorrectionKind
    public let lengthBucket: BehaviorInputLengthBucket
    public let spellingForm: BehaviorSpellingForm
    /// Visible back slot if exposed; `nil` when unexposed.
    public let slot: BehaviorBackSlot?
    /// Whether the suggestion was actually visible to the user.
    public let wasExposed: Bool
    /// Public probability q = P(suggestion is right | X, C) at decision time.
    public let publicCorrectProb: Double
    public let outcome: BehaviorFeedbackOutcome
    public let isRushed: Bool?
    public let candidateListJumped: Bool
    public let timestampDays: Double
    /// Clamped internally to `(0, 1.0]` so one long composition never inflates effective N.
    public let transactionWeight: Double

    public init(
        eventID: UInt64,
        correctionKind: BehaviorCorrectionKind,
        lengthBucket: BehaviorInputLengthBucket,
        spellingForm: BehaviorSpellingForm,
        slot: BehaviorBackSlot?,
        wasExposed: Bool,
        publicCorrectProb: Double,
        outcome: BehaviorFeedbackOutcome,
        isRushed: Bool? = nil,
        candidateListJumped: Bool = false,
        timestampDays: Double,
        transactionWeight: Double = 1.0
    ) {
        self.eventID = eventID
        self.correctionKind = correctionKind
        self.lengthBucket = lengthBucket
        self.spellingForm = spellingForm
        self.slot = slot
        self.wasExposed = wasExposed
        self.publicCorrectProb = publicCorrectProb
        self.outcome = outcome
        self.isRushed = isRushed
        self.candidateListJumped = candidateListJumped
        self.timestampDays = timestampDays
        self.transactionWeight = transactionWeight
    }
}

/// Result of attempting to apply a feedback event.
public enum BehaviorUpdateResult: Equatable, Sendable {
    case applied
    case duplicateIgnored
    case abstained(BehaviorAbstentionReason)
}

/// Errors thrown during snapshot decoding or validation.
public enum BehaviorSnapshotError: Error, Equatable, Sendable {
    case unsupportedVersion(Int)
    case corruptedNumbers
    case negativeCounts
    case invalidPayload
}

/// Configuration for `PersonalBehaviorModel`. Defaults align with public neutral priors.
public struct BehaviorModelConfig: Codable, Equatable, Sendable {
    public static let `default` = BehaviorModelConfig()

    // Public neutral priors
    public var publicAcceptancePrior: Double
    public var publicAversionPrior: Double
    public var acceptancePriorStrength: Double
    public var aversionPriorStrength: Double
    public var formPriorStrength: Double
    public var publicFormPriors: [BehaviorSpellingForm: Double]

    // Visibility propensities separating exposure from preference
    public var visibilitySlotSecond: Double
    public var visibilitySlotThird: Double
    public var rushedVisibilityScale: Double

    // Decay and capacity limits
    public var acceptanceLongHalfLifeDays: Double
    public var acceptanceShortHalfLifeDays: Double
    public var acceptanceLongCap: Double
    public var acceptanceShortCap: Double
    public var formHalfLifeDays: Double
    public var formCap: Double

    // Cold-start & reduce-only restraint thresholds
    public var minEffectiveExposureToSuppress: Double
    public var minEffectiveFormEvents: Double
    public var suppressionDecisionThreshold: Double
    public var gainPerAcceptedHit: Double
    public var baseDisplaceCost: Double
    public var baseVisualDistraction: Double
    public var publicMinUtility: Double

    // Anti-lock-in recovery probe parameters
    public var probeMinPublicCorrectProb: Double
    public var probeCooldownDays: Double
    public var probeMinSuppressedGap: Int

    // Search budget hard bounds
    public var minBudgetMultiplier: Double
    public var maxBudgetMultiplier: Double
    public var minFormFloor: Double

    // Retreat protection & undo stack
    public var retreatProtectionWeight: Double
    public var maxUndoHistory: Int

    public init(
        publicAcceptancePrior: Double = 0.72,
        publicAversionPrior: Double = 0.35,
        acceptancePriorStrength: Double = 6.0,
        aversionPriorStrength: Double = 5.0,
        formPriorStrength: Double = 12.0,
        publicFormPriors: [BehaviorSpellingForm: Double] = [
            .fullPinyin: 0.62,
            .mixedPinyin: 0.24,
            .abbreviated: 0.14,
        ],
        visibilitySlotSecond: Double = 0.82,
        visibilitySlotThird: Double = 0.60,
        rushedVisibilityScale: Double = 0.35,
        acceptanceLongHalfLifeDays: Double = 21.0,
        acceptanceShortHalfLifeDays: Double = 5.0,
        acceptanceLongCap: Double = 60.0,
        acceptanceShortCap: Double = 16.0,
        formHalfLifeDays: Double = 28.0,
        formCap: Double = 70.0,
        minEffectiveExposureToSuppress: Double = 6.0,
        minEffectiveFormEvents: Double = 4.0,
        suppressionDecisionThreshold: Double = 0.50,
        gainPerAcceptedHit: Double = 1.50,
        baseDisplaceCost: Double = 1.10,
        baseVisualDistraction: Double = 0.14,
        publicMinUtility: Double = 0.06,
        probeMinPublicCorrectProb: Double = 0.75,
        probeCooldownDays: Double = 2.5,
        probeMinSuppressedGap: Int = 10,
        minBudgetMultiplier: Double = 0.25,
        maxBudgetMultiplier: Double = 1.50,
        minFormFloor: Double = 0.05,
        retreatProtectionWeight: Double = 0.65,
        maxUndoHistory: Int = 64
    ) {
        self.publicAcceptancePrior = publicAcceptancePrior
        self.publicAversionPrior = publicAversionPrior
        self.acceptancePriorStrength = acceptancePriorStrength
        self.aversionPriorStrength = aversionPriorStrength
        self.formPriorStrength = formPriorStrength
        self.publicFormPriors = publicFormPriors
        self.visibilitySlotSecond = visibilitySlotSecond
        self.visibilitySlotThird = visibilitySlotThird
        self.rushedVisibilityScale = rushedVisibilityScale
        self.acceptanceLongHalfLifeDays = acceptanceLongHalfLifeDays
        self.acceptanceShortHalfLifeDays = acceptanceShortHalfLifeDays
        self.acceptanceLongCap = acceptanceLongCap
        self.acceptanceShortCap = acceptanceShortCap
        self.formHalfLifeDays = formHalfLifeDays
        self.formCap = formCap
        self.minEffectiveExposureToSuppress = minEffectiveExposureToSuppress
        self.minEffectiveFormEvents = minEffectiveFormEvents
        self.suppressionDecisionThreshold = suppressionDecisionThreshold
        self.gainPerAcceptedHit = gainPerAcceptedHit
        self.baseDisplaceCost = baseDisplaceCost
        self.baseVisualDistraction = baseVisualDistraction
        self.publicMinUtility = publicMinUtility
        self.probeMinPublicCorrectProb = probeMinPublicCorrectProb
        self.probeCooldownDays = probeCooldownDays
        self.probeMinSuppressedGap = probeMinSuppressedGap
        self.minBudgetMultiplier = minBudgetMultiplier
        self.maxBudgetMultiplier = maxBudgetMultiplier
        self.minFormFloor = minFormFloor
        self.retreatProtectionWeight = retreatProtectionWeight
        self.maxUndoHistory = maxUndoHistory
    }

    /// Returns normalized public form weights guaranteed to sum to 1.0 while strictly preserving `minFormFloor`.
    public func normalizedPublicFormPriors() -> [BehaviorSpellingForm: Double] {
        let count = Double(BehaviorSpellingForm.allCases.count)
        let floor = min(max(0.0, minFormFloor), 1.0 / count)
        let remaining = max(0.0, 1.0 - floor * count)
        var excess: [BehaviorSpellingForm: Double] = [:]
        var sumExcess = 0.0
        for form in BehaviorSpellingForm.allCases {
            let v = max(floor, publicFormPriors[form] ?? (1.0 / count))
            let e = max(0.0, v - floor)
            excess[form] = e
            sumExcess += e
        }
        var out: [BehaviorSpellingForm: Double] = [:]
        for form in BehaviorSpellingForm.allCases {
            let share = sumExcess > 1e-12 ? (excess[form] ?? 0.0) / sumExcess : (1.0 / count)
            out[form] = floor + remaining * share
        }
        return out
    }
}
