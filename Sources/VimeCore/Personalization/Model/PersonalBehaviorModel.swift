import Foundation

/// Compact, Codable, auditable snapshot of `PersonalBehaviorModel`.
/// Designed to stay well under 2 KB serialized JSON for encrypted backup and deterministic replay.
public struct BehaviorModelSnapshot: Codable, Equatable, Sendable {
    public static let currentSchemaVersion = 1

    public struct ProbeTracker: Codable, Equatable, Sendable {
        public var lastProbeDay: Double
        public var suppressedSinceProbe: Int

        public init(lastProbeDay: Double = -1000.0, suppressedSinceProbe: Int = 0) {
            self.lastProbeDay = lastProbeDay
            self.suppressedSinceProbe = suppressedSinceProbe
        }
    }

    public var schemaVersion: Int
    public var acceptanceByKind: [BehaviorCorrectionKind: BehaviorDiscountedBeta]
    public var aversionByKind: [BehaviorCorrectionKind: BehaviorDiscountedBeta]
    public var acceptanceByLength: [BehaviorInputLengthBucket: BehaviorDiscountedBeta]
    /// Keyed by `lengthBucket.rawValue` -> `[spellingForm: Beta]` (9 compact buckets total).
    public var formUsageByLength: [BehaviorInputLengthBucket: [BehaviorSpellingForm: BehaviorDiscountedBeta]]
    public var retreatCountByLength: [BehaviorInputLengthBucket: Int]
    public var lastRetreatDayByLength: [BehaviorInputLengthBucket: Double]
    public var probeTrackers: [BehaviorCorrectionKind: ProbeTracker]

    public init(
        schemaVersion: Int = currentSchemaVersion,
        acceptanceByKind: [BehaviorCorrectionKind: BehaviorDiscountedBeta] = [:],
        aversionByKind: [BehaviorCorrectionKind: BehaviorDiscountedBeta] = [:],
        acceptanceByLength: [BehaviorInputLengthBucket: BehaviorDiscountedBeta] = [:],
        formUsageByLength: [BehaviorInputLengthBucket: [BehaviorSpellingForm: BehaviorDiscountedBeta]] = [:],
        retreatCountByLength: [BehaviorInputLengthBucket: Int] = [:],
        lastRetreatDayByLength: [BehaviorInputLengthBucket: Double] = [:],
        probeTrackers: [BehaviorCorrectionKind: ProbeTracker] = [:]
    ) {
        self.schemaVersion = schemaVersion
        self.acceptanceByKind = acceptanceByKind
        self.aversionByKind = aversionByKind
        self.acceptanceByLength = acceptanceByLength
        self.formUsageByLength = formUsageByLength
        self.retreatCountByLength = retreatCountByLength
        self.lastRetreatDayByLength = lastRetreatDayByLength
        self.probeTrackers = probeTrackers
    }

    public func validate() throws {
        guard schemaVersion == Self.currentSchemaVersion else {
            throw BehaviorSnapshotError.unsupportedVersion(schemaVersion)
        }
        for beta in acceptanceByKind.values { try beta.validate() }
        for beta in aversionByKind.values { try beta.validate() }
        for beta in acceptanceByLength.values { try beta.validate() }
        for inner in formUsageByLength.values {
            for beta in inner.values { try beta.validate() }
        }
        for count in retreatCountByLength.values {
            guard count >= 0 else { throw BehaviorSnapshotError.negativeCounts }
        }
        for day in lastRetreatDayByLength.values {
            guard day.isFinite else { throw BehaviorSnapshotError.corruptedNumbers }
        }
        for tracker in probeTrackers.values {
            guard tracker.lastProbeDay.isFinite else { throw BehaviorSnapshotError.corruptedNumbers }
            guard tracker.suppressedSinceProbe >= 0 else { throw BehaviorSnapshotError.negativeCounts }
        }
    }

    private enum CodingKeys: String, CodingKey {
        case schemaVersion
        case acceptanceByKind
        case aversionByKind
        case acceptanceByLength
        case formUsageByLength
        case retreatCountByLength
        case lastRetreatDayByLength
        case probeTrackers
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.schemaVersion = try container.decode(Int.self, forKey: .schemaVersion)

        let rawAccKind = try container.decode([String: BehaviorDiscountedBeta].self, forKey: .acceptanceByKind)
        self.acceptanceByKind = try Self.decodeEnumDict(rawAccKind)

        let rawAvKind = try container.decode([String: BehaviorDiscountedBeta].self, forKey: .aversionByKind)
        self.aversionByKind = try Self.decodeEnumDict(rawAvKind)

        let rawAccLen = try container.decode([String: BehaviorDiscountedBeta].self, forKey: .acceptanceByLength)
        self.acceptanceByLength = try Self.decodeEnumDict(rawAccLen)

        let rawFormLen = try container.decode([String: [String: BehaviorDiscountedBeta]].self, forKey: .formUsageByLength)
        var parsedForms: [BehaviorInputLengthBucket: [BehaviorSpellingForm: BehaviorDiscountedBeta]] = [:]
        for (lenKey, inner) in rawFormLen {
            guard let bucket = BehaviorInputLengthBucket(rawValue: lenKey) else {
                throw BehaviorSnapshotError.invalidPayload
            }
            parsedForms[bucket] = try Self.decodeEnumDict(inner)
        }
        self.formUsageByLength = parsedForms

        let rawRetreats = try container.decode([String: Int].self, forKey: .retreatCountByLength)
        self.retreatCountByLength = try Self.decodeEnumDict(rawRetreats)

        let rawRetreatDays = try container.decode([String: Double].self, forKey: .lastRetreatDayByLength)
        self.lastRetreatDayByLength = try Self.decodeEnumDict(rawRetreatDays)

        let rawProbes = try container.decode([String: ProbeTracker].self, forKey: .probeTrackers)
        self.probeTrackers = try Self.decodeEnumDict(rawProbes)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(schemaVersion, forKey: .schemaVersion)
        try container.encode(Self.encodeEnumDict(acceptanceByKind), forKey: .acceptanceByKind)
        try container.encode(Self.encodeEnumDict(aversionByKind), forKey: .aversionByKind)
        try container.encode(Self.encodeEnumDict(acceptanceByLength), forKey: .acceptanceByLength)

        var encodedForms: [String: [String: BehaviorDiscountedBeta]] = [:]
        for (bucket, inner) in formUsageByLength {
            encodedForms[bucket.rawValue] = Self.encodeEnumDict(inner)
        }
        try container.encode(encodedForms, forKey: .formUsageByLength)
        try container.encode(Self.encodeEnumDict(retreatCountByLength), forKey: .retreatCountByLength)
        try container.encode(Self.encodeEnumDict(lastRetreatDayByLength), forKey: .lastRetreatDayByLength)
        try container.encode(Self.encodeEnumDict(probeTrackers), forKey: .probeTrackers)
    }

    private static func encodeEnumDict<K: RawRepresentable, V>(_ dict: [K: V]) -> [String: V] where K.RawValue == String {
        var out: [String: V] = [:]
        out.reserveCapacity(dict.count)
        for (k, v) in dict {
            out[k.rawValue] = v
        }
        return out
    }

    private static func decodeEnumDict<K: RawRepresentable & Hashable, V>(_ raw: [String: V]) throws -> [K: V] where K.RawValue == String {
        var out: [K: V] = [:]
        out.reserveCapacity(raw.count)
        for (k, v) in raw {
            guard let key = K(rawValue: k) else {
                throw BehaviorSnapshotError.invalidPayload
            }
            out[key] = v
        }
        return out
    }
}

/// Low-dimensional on-device personal behavior model (M8).
///
/// Key guarantees:
/// 1. Cross-platform pure Swift (`Foundation` only; iOS, macOS, Android/Linux compatible).
/// 2. Separates exposure/visibility (`wasExposed`, `slot`, `isRushed`) and public suggestion
///    correctness (`publicCorrectProb`) from user acceptance & disruption aversion.
/// 3. Learns across correction kind, input length bucket, and position-agnostic spelling form.
/// 4. Pure read-only `predict(for:)` — never mutates internal state during prediction.
/// 5. Exact cold-start equality with `publicBaselinePrediction(for:config:)`.
/// 6. Bounded output: ONLY back-slot suppression intent (`[0, 1]`, reduce-only) and
///    search-budget preference. Never rewrites keys or elevates rank 1.
public struct PersonalBehaviorModel: Equatable, Sendable {
    private struct UndoRecord: Equatable, Sendable {
        let event: BehaviorFeedbackEvent
        let previousState: BehaviorModelSnapshot
    }

    public let config: BehaviorModelConfig
    private var state: BehaviorModelSnapshot
    private var undoStack: [UndoRecord]

    public init(config: BehaviorModelConfig = .default) {
        self.config = config
        self.state = BehaviorModelSnapshot()
        self.undoStack = []
    }

    public init(snapshot: BehaviorModelSnapshot, config: BehaviorModelConfig = .default) throws {
        try snapshot.validate()
        self.config = config
        self.state = snapshot
        self.undoStack = []
    }

    /// Current compact snapshot (excludes transient undo history for minimal storage footprint).
    public var snapshot: BehaviorModelSnapshot { state }

    /// Exact public baseline prediction with zero personal evidence.
    public static func publicBaselinePrediction(
        for context: BehaviorPredictionContext,
        config: BehaviorModelConfig = .default
    ) -> BehaviorPrediction {
        let publicWeights = config.normalizedPublicFormPriors()
        let formRate = publicWeights[context.spellingForm] ?? (1.0 / Double(BehaviorSpellingForm.allCases.count))
        return BehaviorPrediction(
            backSlotSuppressionIntent: 0.0,
            shouldSuppressBackSlot: false,
            isRecoveryProbe: false,
            searchBudgetPreference: BehaviorSearchBudgetPreference(
                multiplier: 1.0,
                formWeights: publicWeights
            ),
            usedColdStartFallback: true,
            diagnostics: BehaviorPredictionDiagnostics(
                estimatedAcceptance: config.publicAcceptancePrior,
                estimatedAversion: config.publicAversionPrior,
                estimatedFormRate: formRate,
                effectiveExposureCount: 0.0,
                conflictScore: 0.0
            )
        )
    }

    // MARK: - Read-Only Prediction

    /// Pure read-only prediction at `context.timestampDays`. Does not mutate `self`.
    public func predict(for context: BehaviorPredictionContext) -> BehaviorPrediction {
        let baseline = Self.publicBaselinePrediction(for: context, config: config)
        let nowDays = context.timestampDays

        // 1. Evaluate search-budget preference (length bucket x spelling form).
        let (budgetPref, formRate, formColdStart) = computeSearchBudgetPreference(
            lengthBucket: context.lengthBucket,
            spellingForm: context.spellingForm,
            at: nowDays
        )

        // 2. Evaluate reduce-only back-slot suppression intent (exposure/preference decoupled).
        let kindAccBeta = state.acceptanceByKind[context.correctionKind] ?? BehaviorDiscountedBeta()
        let kindAvBeta = state.aversionByKind[context.correctionKind] ?? BehaviorDiscountedBeta()
        let lenAccBeta = state.acceptanceByLength[context.lengthBucket] ?? BehaviorDiscountedBeta()

        let accAlpha = config.acceptancePriorStrength * config.publicAcceptancePrior
        let accBetaPrior = config.acceptancePriorStrength * (1.0 - config.publicAcceptancePrior)
        let avAlpha = config.aversionPriorStrength * config.publicAversionPrior
        let avBetaPrior = config.aversionPriorStrength * (1.0 - config.publicAversionPrior)

        let kindAcc = kindAccBeta.posterior(
            priorAlpha: accAlpha,
            priorBeta: accBetaPrior,
            at: nowDays,
            longHalfLifeDays: config.acceptanceLongHalfLifeDays,
            shortHalfLifeDays: config.acceptanceShortHalfLifeDays
        )
        let kindAv = kindAvBeta.posterior(
            priorAlpha: avAlpha,
            priorBeta: avBetaPrior,
            at: nowDays,
            longHalfLifeDays: config.acceptanceLongHalfLifeDays,
            shortHalfLifeDays: config.acceptanceShortHalfLifeDays
        )
        let lenAcc = lenAccBeta.posterior(
            priorAlpha: accAlpha,
            priorBeta: accBetaPrior,
            at: nowDays,
            longHalfLifeDays: config.acceptanceLongHalfLifeDays,
            shortHalfLifeDays: config.acceptanceShortHalfLifeDays
        )

        // Hierarchical Empirical Bayes blend: borrow light strength from length bucket when
        // kind evidence is modest, shrinking smoothly as per-kind effectiveN grows.
        let lenWeight = lenAcc.effectiveN >= config.minEffectiveExposureToSuppress
            ? (0.20 / (1.0 + kindAcc.effectiveN / 8.0))
            : 0.0
        let rawAccMean = (1.0 - lenWeight) * kindAcc.mean + lenWeight * lenAcc.mean
        let rawAccUCB = (1.0 - lenWeight) * kindAcc.upperBound + lenWeight * lenAcc.upperBound
        let conflictScore = max(kindAcc.conflictScore, kindAv.conflictScore)

        let exposureColdStart = kindAcc.effectiveN < config.minEffectiveExposureToSuppress
        if exposureColdStart && formColdStart {
            return baseline
        }

        // Reduce-only invariant: if public policy does not show or exposure is cold-started,
        // suppression intent is strictly 0.0.
        var suppressionIntent = 0.0
        var shouldSuppress = false
        var isRecoveryProbe = false
        var diagAcc = config.publicAcceptancePrior
        var diagAv = config.publicAversionPrior

        if !exposureColdStart {
            // Uncertainty guard: blend toward UCB when effectiveN is modest to avoid hurting
            // stable-accept users on short unlucky streaks.
            let maturity = min(1.0, max(0.0, (kindAcc.effectiveN - config.minEffectiveExposureToSuppress) / 10.0))
            let guardedAcc = (1.0 - maturity) * (0.45 * rawAccMean + 0.55 * rawAccUCB) + maturity * rawAccMean

            // Hard reduce-only clamps: never push acceptance above public prior; never lower aversion below prior.
            let clampedAcc = min(config.publicAcceptancePrior, max(0.0, guardedAcc))
            let clampedAv = max(config.publicAversionPrior, min(1.0, kindAv.mean))
            diagAcc = clampedAcc
            diagAv = clampedAv

            if context.publicWouldShow {
                let q = min(0.99, max(0.01, context.publicCorrectProb))
                let v = visibility(slot: context.slot, isRushed: context.isRushed)
                let dispMass = min(1.0, max(0.0, context.displacedStandardMass))

                let pubUtility = computeUtility(
                    q: q, v: v, dispMass: dispMass,
                    acceptance: config.publicAcceptancePrior,
                    aversionMult: 1.0
                )
                let aversionMult = max(1.0, 1.0 + max(0.0, clampedAv - config.publicAversionPrior) * 2.2)
                let personalUtility = computeUtility(
                    q: q, v: v, dispMass: dispMass,
                    acceptance: clampedAcc,
                    aversionMult: aversionMult
                )

                // Map utility drop below public threshold into continuous suppression intent in [0, 1].
                // A public decision below its own modeled threshold cannot be
                // attributed to this user's feedback.
                if pubUtility >= config.publicMinUtility && personalUtility < config.publicMinUtility {
                    let deficit = config.publicMinUtility - personalUtility
                    let scale = max(0.15, pubUtility - config.publicMinUtility + 0.30)
                    suppressionIntent = min(1.0, max(0.50, 0.50 + 0.50 * (deficit / scale)))
                    shouldSuppress = suppressionIntent >= config.suppressionDecisionThreshold
                } else if pubUtility >= config.publicMinUtility && personalUtility < pubUtility {
                    let ratio = (pubUtility - personalUtility) / max(pubUtility - config.publicMinUtility, 0.05)
                    suppressionIntent = min(0.49, max(0.0, 0.49 * ratio))
                    shouldSuppress = false
                }

                // Anti-lock-in recovery probe: allow occasional high-q suggestion after cooldown
                // so a user whose preference reversed from reject -> accept can recover cleanly.
                if shouldSuppress {
                    let tracker = state.probeTrackers[context.correctionKind] ?? BehaviorModelSnapshot.ProbeTracker()
                    let cooldownElapsed = (nowDays - tracker.lastProbeDay) >= config.probeCooldownDays
                    let enoughGap = tracker.suppressedSinceProbe >= config.probeMinSuppressedGap
                    if q >= config.probeMinPublicCorrectProb && cooldownElapsed && enoughGap && rawAccUCB >= 0.10 {
                        isRecoveryProbe = true
                        shouldSuppress = false
                    }
                }
            }
        }

        return BehaviorPrediction(
            backSlotSuppressionIntent: suppressionIntent,
            shouldSuppressBackSlot: shouldSuppress,
            isRecoveryProbe: isRecoveryProbe,
            searchBudgetPreference: budgetPref,
            usedColdStartFallback: exposureColdStart && formColdStart,
            diagnostics: BehaviorPredictionDiagnostics(
                estimatedAcceptance: diagAcc,
                estimatedAversion: diagAv,
                estimatedFormRate: formRate,
                effectiveExposureCount: kindAcc.effectiveN,
                conflictScore: conflictScore
            )
        )
    }

    // MARK: - Explicit Feedback Update & Probe Bookkeeping

    /// Records that a back-slot suggestion was actually suppressed or shown as a recovery probe.
    /// Kept separate from `predict(for:)` so `predict(for:)` remains strictly read-only.
    public mutating func recordDecisionAudit(
        correctionKind: BehaviorCorrectionKind,
        wasSuppressed: Bool,
        wasRecoveryProbe: Bool,
        timestampDays: Double
    ) {
        guard timestampDays.isFinite else { return }
        var tracker = state.probeTrackers[correctionKind] ?? BehaviorModelSnapshot.ProbeTracker()
        if wasRecoveryProbe {
            tracker.lastProbeDay = timestampDays
            tracker.suppressedSinceProbe = 0
        } else if wasSuppressed {
            tracker.suppressedSinceProbe += 1
        } else {
            tracker.suppressedSinceProbe = 0
        }
        state.probeTrackers[correctionKind] = tracker
    }

    /// A kept composition is independent of suggestion exposure. Use the
    /// same ordered undo journal, without updating any correction posterior.
    @discardableResult
    public mutating func recordSpellingCommit(eventID: UInt64, length: BehaviorInputLengthBucket,
                                              form: BehaviorSpellingForm, day: Double) -> BehaviorUpdateResult {
        recordFeedback(.init(eventID: eventID, correctionKind: .abbreviationExpansion,
                             lengthBucket: length, spellingForm: form, slot: nil, wasExposed: false,
                             publicCorrectProb: 0, outcome: .accepted, timestampDays: day))
    }

    /// Updates internal posteriors from an explicit post-interaction feedback event.
    @discardableResult
    public mutating func recordFeedback(_ event: BehaviorFeedbackEvent) -> BehaviorUpdateResult {
        guard event.timestampDays.isFinite, event.publicCorrectProb.isFinite, event.transactionWeight.isFinite else {
            return .abstained(.unalignedOrPolyphonic)
        }
        if event.candidateListJumped {
            return .abstained(.candidateListJumped)
        }
        if case .abstain(let reason) = event.outcome {
            return .abstained(reason)
        }
        if undoStack.contains(where: { $0.event.eventID == event.eventID }) {
            return .duplicateIgnored
        }

        // Save pre-update snapshot for exact undo.
        let priorSnapshot = state
        let applied = applyFeedbackUnchecked(event)
        guard applied else {
            state = priorSnapshot
            return .abstained(.unexposed)
        }

        undoStack.append(UndoRecord(event: event, previousState: priorSnapshot))
        if undoStack.count > max(1, config.maxUndoHistory) {
            undoStack.removeFirst(undoStack.count - max(1, config.maxUndoHistory))
        }
        return .applied
    }

    // MARK: - Exact Undo

    /// Undoes the most recently recorded feedback event and returns its eventID, if any.
    @discardableResult
    public mutating func undoLast() -> UInt64? {
        guard let last = undoStack.popLast() else { return nil }
        state = last.previousState
        return last.event.eventID
    }

    /// Precisely undoes the event matching `eventID`, deterministically replaying any later events.
    @discardableResult
    public mutating func undo(eventID: UInt64) -> Bool {
        guard let index = undoStack.firstIndex(where: { $0.event.eventID == eventID }) else {
            return false
        }
        let tailEvents = undoStack[(index + 1)...].map(\.event)
        state = undoStack[index].previousState
        undoStack.removeSubrange(index...)

        for subsequent in tailEvents {
            let before = state
            if applyFeedbackUnchecked(subsequent) {
                undoStack.append(UndoRecord(event: subsequent, previousState: before))
            }
        }
        return true
    }

    // MARK: - Snapshot Encode / Decode

    /// Encodes the compact model state into deterministic JSON bytes.
    public func encodeSnapshot() throws -> Data {
        try state.validate()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(state)
    }

    /// Decodes and validates a previously encoded snapshot.
    public static func decodeSnapshot(
        _ data: Data,
        config: BehaviorModelConfig = .default
    ) throws -> PersonalBehaviorModel {
        let decoder = JSONDecoder()
        let decoded: BehaviorModelSnapshot
        do {
            decoded = try decoder.decode(BehaviorModelSnapshot.self, from: data)
        } catch {
            throw BehaviorSnapshotError.invalidPayload
        }
        return try PersonalBehaviorModel(snapshot: decoded, config: config)
    }

    // MARK: - Internal Math

    private mutating func applyFeedbackUnchecked(_ event: BehaviorFeedbackEvent) -> Bool {
        let w = min(1.0, max(0.05, event.transactionWeight))
        let q = min(0.99, max(0.01, event.publicCorrectProb))
        let nowDays = event.timestampDays
        var touchedAny = false

        // A. P0 Exposure-separated preference update (ONLY when suggestion was actually exposed).
        if event.wasExposed, let slot = event.slot {
            let v = visibility(slot: slot, isRushed: event.isRushed)
            var kindAcc = state.acceptanceByKind[event.correctionKind] ?? BehaviorDiscountedBeta()
            var kindAv = state.aversionByKind[event.correctionKind] ?? BehaviorDiscountedBeta()
            var lenAcc = state.acceptanceByLength[event.lengthBucket] ?? BehaviorDiscountedBeta()

            switch event.outcome {
            case .accepted:
                kindAcc.update(
                    positive: w, negative: 0.0, at: nowDays,
                    longHalfLifeDays: config.acceptanceLongHalfLifeDays,
                    shortHalfLifeDays: config.acceptanceShortHalfLifeDays,
                    longCap: config.acceptanceLongCap, shortCap: config.acceptanceShortCap
                )
                lenAcc.update(
                    positive: w, negative: 0.0, at: nowDays,
                    longHalfLifeDays: config.acceptanceLongHalfLifeDays,
                    shortHalfLifeDays: config.acceptanceShortHalfLifeDays,
                    longCap: config.acceptanceLongCap, shortCap: config.acceptanceShortCap
                )
                kindAv.update(
                    positive: 0.0, negative: 0.5 * w, at: nowDays,
                    longHalfLifeDays: config.acceptanceLongHalfLifeDays,
                    shortHalfLifeDays: config.acceptanceShortHalfLifeDays,
                    longCap: config.acceptanceLongCap, shortCap: config.acceptanceShortCap
                )
                // Accepted suggestion resets probe suppression gap.
                var tracker = state.probeTrackers[event.correctionKind] ?? BehaviorModelSnapshot.ProbeTracker()
                tracker.suppressedSinceProbe = 0
                state.probeTrackers[event.correctionKind] = tracker
                touchedAny = true

            case .explicitDismiss:
                // Three-factor decoupling: scale negative acceptance by P(right & seen) = q * v.
                let negAcc = q * v * w
                let posAv = (1.0 - q) * v * 0.6 * w
                kindAcc.update(
                    positive: 0.0, negative: negAcc, at: nowDays,
                    longHalfLifeDays: config.acceptanceLongHalfLifeDays,
                    shortHalfLifeDays: config.acceptanceShortHalfLifeDays,
                    longCap: config.acceptanceLongCap, shortCap: config.acceptanceShortCap
                )
                lenAcc.update(
                    positive: 0.0, negative: negAcc, at: nowDays,
                    longHalfLifeDays: config.acceptanceLongHalfLifeDays,
                    shortHalfLifeDays: config.acceptanceShortHalfLifeDays,
                    longCap: config.acceptanceLongCap, shortCap: config.acceptanceShortCap
                )
                kindAv.update(
                    positive: posAv, negative: 0.0, at: nowDays,
                    longHalfLifeDays: config.acceptanceLongHalfLifeDays,
                    shortHalfLifeDays: config.acceptanceShortHalfLifeDays,
                    longCap: config.acceptanceLongCap, shortCap: config.acceptanceShortCap
                )
                touchedAny = true

            case .undone:
                kindAv.update(
                    positive: 2.0 * w, negative: 0.0, at: nowDays,
                    longHalfLifeDays: config.acceptanceLongHalfLifeDays,
                    shortHalfLifeDays: config.acceptanceShortHalfLifeDays,
                    longCap: config.acceptanceLongCap, shortCap: config.acceptanceShortCap
                )
                kindAcc.update(
                    positive: 0.0, negative: 1.2 * q * w, at: nowDays,
                    longHalfLifeDays: config.acceptanceLongHalfLifeDays,
                    shortHalfLifeDays: config.acceptanceShortHalfLifeDays,
                    longCap: config.acceptanceLongCap, shortCap: config.acceptanceShortCap
                )
                lenAcc.update(
                    positive: 0.0, negative: 1.2 * q * w, at: nowDays,
                    longHalfLifeDays: config.acceptanceLongHalfLifeDays,
                    shortHalfLifeDays: config.acceptanceShortHalfLifeDays,
                    longCap: config.acceptanceLongCap, shortCap: config.acceptanceShortCap
                )
                touchedAny = true

            case .retreatToFullPinyin, .abstain:
                break
            }

            if touchedAny {
                state.acceptanceByKind[event.correctionKind] = kindAcc
                state.aversionByKind[event.correctionKind] = kindAv
                state.acceptanceByLength[event.lengthBucket] = lenAcc
            }
        }

        // B. P1 Spelling-form & length search-budget preference update (with retreat guard).
        var bucketMap = state.formUsageByLength[event.lengthBucket] ?? [:]

        switch event.outcome {
        case .retreatToFullPinyin:
            // User attempted abbreviation/mixed-pinyin, failed, and retreated to full pinyin.
            // NEVER treat this as negative evidence against abbreviation!
            state.retreatCountByLength[event.lengthBucket, default: 0] += 1
            state.lastRetreatDayByLength[event.lengthBucket] = nowDays
            let targetForm: BehaviorSpellingForm = event.spellingForm == .fullPinyin ? .mixedPinyin : event.spellingForm
            var formBeta = bucketMap[targetForm] ?? BehaviorDiscountedBeta()
            formBeta.update(
                positive: config.retreatProtectionWeight * w, negative: 0.0, at: nowDays,
                longHalfLifeDays: config.formHalfLifeDays, shortHalfLifeDays: 7.0,
                longCap: config.formCap, shortCap: 16.0
            )
            bucketMap[targetForm] = formBeta
            state.formUsageByLength[event.lengthBucket] = bucketMap
            touchedAny = true

        case .accepted, .explicitDismiss:
            guard !event.wasExposed, event.slot == nil, event.outcome == .accepted else { return touchedAny }
            // Determine whether recent repeated retreats are active on this length bucket;
            // if so, dampen negative pull of silent full-pinyin commits on abbreviation forms
            // to prevent feedback-retreat loop poisoning.
            let retreats = state.retreatCountByLength[event.lengthBucket] ?? 0
            let lastRetreatDay = state.lastRetreatDayByLength[event.lengthBucket] ?? -1000.0
            let retreatGuardActive = retreats >= 3 && (nowDays - lastRetreatDay) <= 7.0

            for form in BehaviorSpellingForm.allCases {
                var beta = bucketMap[form] ?? BehaviorDiscountedBeta()
                if form == event.spellingForm {
                    beta.update(
                        positive: w, negative: 0.0, at: nowDays,
                        longHalfLifeDays: config.formHalfLifeDays, shortHalfLifeDays: 7.0,
                        longCap: config.formCap, shortCap: 16.0
                    )
                } else {
                    let negScale = (retreatGuardActive && event.spellingForm == .fullPinyin && form != .fullPinyin)
                        ? 0.25
                        : 1.0
                    beta.update(
                        positive: 0.0, negative: negScale * w, at: nowDays,
                        longHalfLifeDays: config.formHalfLifeDays, shortHalfLifeDays: 7.0,
                        longCap: config.formCap, shortCap: 16.0
                    )
                }
                bucketMap[form] = beta
            }
            state.formUsageByLength[event.lengthBucket] = bucketMap
            touchedAny = true

        case .undone, .abstain:
            break
        }

        return touchedAny
    }

    private func computeSearchBudgetPreference(
        lengthBucket: BehaviorInputLengthBucket,
        spellingForm: BehaviorSpellingForm,
        at nowDays: Double
    ) -> (BehaviorSearchBudgetPreference, Double, Bool) {
        let publicPriors = config.normalizedPublicFormPriors()
        let bucketMap = state.formUsageByLength[lengthBucket] ?? [:]

        var maxEffN = 0.0
        var rawPosteriors: [BehaviorSpellingForm: Double] = [:]
        for form in BehaviorSpellingForm.allCases {
            let priorRate = publicPriors[form] ?? (1.0 / Double(BehaviorSpellingForm.allCases.count))
            let beta = bucketMap[form] ?? BehaviorDiscountedBeta()
            let post = beta.posterior(
                priorAlpha: config.formPriorStrength * priorRate,
                priorBeta: config.formPriorStrength * (1.0 - priorRate),
                at: nowDays,
                longHalfLifeDays: config.formHalfLifeDays,
                shortHalfLifeDays: 7.0
            )
            maxEffN = max(maxEffN, post.effectiveN)
            rawPosteriors[form] = max(config.minFormFloor, post.mean)
        }

        if maxEffN < config.minEffectiveFormEvents {
            let publicRate = publicPriors[spellingForm] ?? (1.0 / Double(BehaviorSpellingForm.allCases.count))
            return (
                BehaviorSearchBudgetPreference(multiplier: 1.0, formWeights: publicPriors),
                publicRate,
                true
            )
        }

        // Normalize form weights so they sum to 1.0 while strictly preserving `minFormFloor` per form.
        let floor = min(config.minFormFloor, 1.0 / Double(BehaviorSpellingForm.allCases.count))
        let remaining = max(0.0, 1.0 - floor * Double(BehaviorSpellingForm.allCases.count))
        var excess: [BehaviorSpellingForm: Double] = [:]
        var sumExcess = 0.0
        for form in BehaviorSpellingForm.allCases {
            let e = max(0.0, (rawPosteriors[form] ?? floor) - floor)
            excess[form] = e
            sumExcess += e
        }
        var weights: [BehaviorSpellingForm: Double] = [:]
        for form in BehaviorSpellingForm.allCases {
            let share = sumExcess > 1e-12
                ? (excess[form] ?? 0.0) / sumExcess
                : (1.0 / Double(BehaviorSpellingForm.allCases.count))
            weights[form] = floor + remaining * share
        }

        // Relative search budget multiplier for the queried spellingForm, clamped strictly to [min, max].
        let publicRate = publicPriors[spellingForm] ?? (1.0 / Double(BehaviorSpellingForm.allCases.count))
        let learnedRate = weights[spellingForm] ?? publicRate
        let rawMultiplier = learnedRate / max(publicRate, 1e-6)
        let clampedMultiplier = min(config.maxBudgetMultiplier, max(config.minBudgetMultiplier, rawMultiplier))

        return (
            BehaviorSearchBudgetPreference(multiplier: clampedMultiplier, formWeights: weights),
            learnedRate,
            false
        )
    }

    private func visibility(slot: BehaviorBackSlot, isRushed: Bool?) -> Double {
        let base = slot == .second ? config.visibilitySlotSecond : config.visibilitySlotThird
        if isRushed == true {
            return base * config.rushedVisibilityScale
        }
        return base
    }

    private func computeUtility(
        q: Double,
        v: Double,
        dispMass: Double,
        acceptance: Double,
        aversionMult: Double
    ) -> Double {
        let gain = q * v * acceptance * config.gainPerAcceptedHit
        let displaceCost = (1.0 - q * acceptance) * dispMass * config.baseDisplaceCost * aversionMult
        let visualCost = v * config.baseVisualDistraction * aversionMult
        return gain - displaceCost - visualCost
    }
}
