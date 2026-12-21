import Foundation
import XCTest
@testable import VimeCore

final class PersonalBehaviorModelTests: XCTestCase {

    func testAcceptingUsersKeepPublicBackSlotsAndSeparateFormHistory() {
        var m = PersonalBehaviorModel()
        for i in 0..<80 {
            m.recordFeedback(.init(eventID: UInt64(i), correctionKind: .fuzzyPinyin, lengthBucket: .medium,
                spellingForm: .mixedPinyin, slot: .second, wasExposed: true,
                publicCorrectProb: 0.3, outcome: .accepted, timestampDays: Double(i)))
        }
        for (q, d) in [(0.3, 0.2), (0.5, 0.4), (0.8, 0.1)] {
            let prediction = m.predict(for: makeContext(q: q, displacedMass: d, day: 80))
            XCTAssertFalse(prediction.shouldSuppressBackSlot)
            XCTAssertEqual(prediction.backSlotSuppressionIntent, 0)
        }
        XCTAssertTrue(m.snapshot.formUsageByLength.isEmpty)
        let before = m.snapshot
        XCTAssertEqual(m.recordSpellingCommit(eventID: 101, length: .long, form: .abbreviated, day: 81), .applied)
        XCTAssertEqual(m.snapshot.acceptanceByKind, before.acceptanceByKind)
        XCTAssertNotNil(m.snapshot.formUsageByLength[.long]?[.abbreviated])
        _ = m.undo(eventID: 101)
        XCTAssertEqual(m.snapshot, before)
    }

    // Deterministic lightweight PRNG so all synthetic simulations are 100% reproducible across platforms.
    private struct SplitMix64 {
        private var state: UInt64
        init(seed: UInt64) { self.state = seed }
        mutating func nextUInt64() -> UInt64 {
            state &+= 0x9e3779b97f4a7c15
            var z = state
            z = (z ^ (z >> 30)) &* 0xbf58476d1ce4e5b9
            z = (z ^ (z >> 27)) &* 0x94d049bb133111eb
            return z ^ (z >> 31)
        }
        mutating func nextDouble() -> Double {
            Double(nextUInt64() >> 11) / Double(1 << 53)
        }
    }

    private func makeContext(
        kind: BehaviorCorrectionKind = .fuzzyPinyin,
        length: BehaviorInputLengthBucket = .medium,
        form: BehaviorSpellingForm = .mixedPinyin,
        slot: BehaviorBackSlot = .second,
        q: Double = 0.65,
        displacedMass: Double = 0.22,
        publicWouldShow: Bool = true,
        isRushed: Bool? = nil,
        day: Double = 1.0
    ) -> BehaviorPredictionContext {
        BehaviorPredictionContext(
            correctionKind: kind,
            lengthBucket: length,
            spellingForm: form,
            slot: slot,
            publicCorrectProb: q,
            displacedStandardMass: displacedMass,
            publicWouldShow: publicWouldShow,
            isRushed: isRushed,
            timestampDays: day
        )
    }

    // MARK: - 1. Cold-Start Exact Equality With Public Strategy

    func testColdStartStrictlyMatchesPublicBaseline() {
        let model = PersonalBehaviorModel()
        for kind in BehaviorCorrectionKind.allCases {
            for len in BehaviorInputLengthBucket.allCases {
                for form in BehaviorSpellingForm.allCases {
                    for slot in BehaviorBackSlot.allCases {
                        let ctx = makeContext(kind: kind, length: len, form: form, slot: slot, day: 0.0)
                        let pred = model.predict(for: ctx)
                        let pub = PersonalBehaviorModel.publicBaselinePrediction(for: ctx, config: model.config)
                        XCTAssertEqual(pred, pub)
                        XCTAssertTrue(pred.usedColdStartFallback)
                        XCTAssertEqual(pred.backSlotSuppressionIntent, 0.0)
                        XCTAssertFalse(pred.shouldSuppressBackSlot)
                        XCTAssertEqual(pred.searchBudgetPreference.multiplier, 1.0)
                    }
                }
            }
        }

        // Below cold-start evidence threshold (e.g. only 2 events) must also remain at public suppression baseline.
        var sparse = PersonalBehaviorModel()
        for i: UInt64 in 1...2 {
            let res = sparse.recordFeedback(BehaviorFeedbackEvent(
                eventID: i, correctionKind: .fuzzyPinyin, lengthBucket: .short,
                spellingForm: .fullPinyin, slot: .second, wasExposed: true,
                publicCorrectProb: 0.60, outcome: .explicitDismiss, timestampDays: Double(i)
            ))
            XCTAssertEqual(res, .applied)
        }
        let ctx = makeContext(kind: .fuzzyPinyin, length: .short, form: .fullPinyin, day: 3.0)
        let pred = sparse.predict(for: ctx)
        XCTAssertEqual(pred.backSlotSuppressionIntent, 0.0)
        XCTAssertFalse(pred.shouldSuppressBackSlot)
    }

    // MARK: - 2. Reduce-Only & Read-Only Invariants

    func testReduceOnlyAndReadOnlyInvariants() {
        var model = PersonalBehaviorModel()
        // Even with 100% acceptance across 30 exposures, suppression intent stays 0.0
        // and publicWouldShow == false never turns into an activation.
        for i: UInt64 in 1...30 {
            model.recordFeedback(BehaviorFeedbackEvent(
                eventID: i, correctionKind: .spellingEdit, lengthBucket: .medium,
                spellingForm: .fullPinyin, slot: .second, wasExposed: true,
                publicCorrectProb: 0.80, outcome: .accepted, timestampDays: Double(i) * 0.5
            ))
        }
        let beforeSnapshot = model.snapshot

        let pubOffCtx = makeContext(kind: .spellingEdit, publicWouldShow: false, day: 16.0)
        let predOff = model.predict(for: pubOffCtx)
        XCTAssertEqual(predOff.backSlotSuppressionIntent, 0.0)
        XCTAssertFalse(predOff.shouldSuppressBackSlot)
        XCTAssertFalse(predOff.isRecoveryProbe)

        let pubOnCtx = makeContext(kind: .spellingEdit, publicWouldShow: true, day: 16.0)
        let predOn = model.predict(for: pubOnCtx)
        XCTAssertEqual(predOn.backSlotSuppressionIntent, 0.0)
        XCTAssertFalse(predOn.shouldSuppressBackSlot)
        XCTAssertLessThanOrEqual(predOn.diagnostics.estimatedAcceptance, model.config.publicAcceptancePrior + 1e-9)

        // Read-only guarantee: predicting at far-future timestamp never mutates internal state.
        _ = model.predict(for: makeContext(kind: .spellingEdit, day: 120.0))
        XCTAssertEqual(model.snapshot, beforeSnapshot)
    }

    // MARK: - 3. Separation of Exposure, Visibility, Correctness, and Preference

    func testExposureVisibilityAndCorrectnessDecoupling() {
        var rushedModel = PersonalBehaviorModel()
        // Rushed user hitting blind default space or unexposed events must NEVER trigger suppression.
        for i: UInt64 in 1...40 {
            let r1 = rushedModel.recordFeedback(BehaviorFeedbackEvent(
                eventID: i, correctionKind: .spellingEdit, lengthBucket: .medium,
                spellingForm: .fullPinyin, slot: .second, wasExposed: true,
                publicCorrectProb: 0.70, outcome: .abstain(.defaultSpaceUninformative),
                isRushed: true, timestampDays: Double(i) * 0.2
            ))
            XCTAssertEqual(r1, .abstained(.defaultSpaceUninformative))
        }
        let rushedPred = rushedModel.predict(for: makeContext(kind: .spellingEdit, day: 9.0))
        XCTAssertEqual(rushedPred.backSlotSuppressionIntent, 0.0)
        XCTAssertFalse(rushedPred.shouldSuppressBackSlot)

        // Unexposed events update spelling form only and NEVER pollute exposure acceptance denominator.
        var unexposedModel = PersonalBehaviorModel()
        for i: UInt64 in 1...20 {
            let res = unexposedModel.recordFeedback(BehaviorFeedbackEvent(
                eventID: i, correctionKind: .fuzzyPinyin, lengthBucket: .long,
                spellingForm: .mixedPinyin, slot: nil, wasExposed: false,
                publicCorrectProb: 0.70, outcome: .accepted, timestampDays: Double(i) * 0.5
            ))
            XCTAssertEqual(res, .applied)
        }
        let unexpPred = unexposedModel.predict(for: makeContext(kind: .fuzzyPinyin, length: .long, form: .mixedPinyin, day: 11.0))
        XCTAssertEqual(unexpPred.diagnostics.effectiveExposureCount, 0.0)
        XCTAssertEqual(unexpPred.backSlotSuppressionIntent, 0.0)
        // Yet search budget preference DID learn the user's mixed-pinyin preference on long inputs!
        XCTAssertGreaterThan(unexpPred.searchBudgetPreference.multiplier, 1.15)

        // Low-q wrong suggestions dismissed explicitly penalize acceptance much less than high-q dismissals.
        var lowQModel = PersonalBehaviorModel()
        var highQModel = PersonalBehaviorModel()
        for i: UInt64 in 1...15 {
            lowQModel.recordFeedback(BehaviorFeedbackEvent(
                eventID: i, correctionKind: .sentenceCorrection, lengthBucket: .medium,
                spellingForm: .fullPinyin, slot: .third, wasExposed: true,
                publicCorrectProb: 0.15, outcome: .explicitDismiss, timestampDays: Double(i) * 0.5
            ))
            highQModel.recordFeedback(BehaviorFeedbackEvent(
                eventID: i, correctionKind: .sentenceCorrection, lengthBucket: .medium,
                spellingForm: .fullPinyin, slot: .third, wasExposed: true,
                publicCorrectProb: 0.85, outcome: .explicitDismiss, timestampDays: Double(i) * 0.5
            ))
        }
        let lowQPred = lowQModel.predict(for: makeContext(kind: .sentenceCorrection, q: 0.65, day: 8.5))
        let highQPred = highQModel.predict(for: makeContext(kind: .sentenceCorrection, q: 0.65, day: 8.5))
        XCTAssertGreaterThan(highQPred.backSlotSuppressionIntent, lowQPred.backSlotSuppressionIntent)
    }

    // MARK: - 4. Differentiation by Correction Kind, Input Length, and Spelling Form

    func testPerKindLengthAndFormDifferentiation() {
        var model = PersonalBehaviorModel()
        var eid: UInt64 = 1
        // User welcomes spellingEdit on short full-pinyin, strongly rejects fuzzyPinyin,
        // and heavily uses mixed/abbreviated pinyin on long inputs.
        for day in 1...20 {
            model.recordFeedback(BehaviorFeedbackEvent(
                eventID: eid, correctionKind: .spellingEdit, lengthBucket: .short,
                spellingForm: .fullPinyin, slot: .second, wasExposed: true,
                publicCorrectProb: 0.72, outcome: .accepted, timestampDays: Double(day) * 0.5
            ))
            eid += 1
            model.recordFeedback(BehaviorFeedbackEvent(
                eventID: eid, correctionKind: .fuzzyPinyin, lengthBucket: .short,
                spellingForm: .fullPinyin, slot: .second, wasExposed: true,
                publicCorrectProb: 0.68, outcome: .undone, timestampDays: Double(day) * 0.5 + 0.1
            ))
            eid += 1
            model.recordFeedback(BehaviorFeedbackEvent(
                eventID: eid, correctionKind: .abbreviationExpansion, lengthBucket: .long,
                spellingForm: .abbreviated, slot: .second, wasExposed: true,
                publicCorrectProb: 0.70, outcome: .accepted, timestampDays: Double(day) * 0.5 + 0.2
            ))
            eid += 1
            model.recordSpellingCommit(eventID: eid, length: .short, form: .fullPinyin, day: Double(day) * 0.5 + 0.2)
            eid += 1
            model.recordSpellingCommit(eventID: eid, length: .long, form: .abbreviated, day: Double(day) * 0.5 + 0.2)
            eid += 1
        }

        let spellPred = model.predict(for: makeContext(kind: .spellingEdit, length: .short, form: .fullPinyin, q: 0.65, day: 11.0))
        let fuzzyPred = model.predict(for: makeContext(kind: .fuzzyPinyin, length: .short, form: .fullPinyin, q: 0.65, day: 11.0))
        let longAbbrPred = model.predict(for: makeContext(kind: .abbreviationExpansion, length: .long, form: .abbreviated, q: 0.65, day: 11.0))
        let shortAbbrPred = model.predict(for: makeContext(kind: .abbreviationExpansion, length: .short, form: .abbreviated, q: 0.65, day: 11.0))

        XCTAssertFalse(spellPred.shouldSuppressBackSlot)
        XCTAssertTrue(fuzzyPred.shouldSuppressBackSlot)
        XCTAssertGreaterThan(fuzzyPred.backSlotSuppressionIntent, 0.50)

        // Long input learned abbreviated preference while short input stayed full-pinyin dominant.
        XCTAssertGreaterThan(longAbbrPred.searchBudgetPreference.multiplier, 1.25)
        XCTAssertLessThan(shortAbbrPred.searchBudgetPreference.multiplier, 0.85)
    }

    // MARK: - 5. Preference Reversal (Reject -> Accept Recovery & Accept -> Reject Conflict)

    func testPreferenceReversalRecoveryAndDownwardShift() {
        var model = PersonalBehaviorModel()
        var eid: UInt64 = 1

        // Phase 1 (days 0..10): User strongly rejects fuzzyPinyin via dismissals and undos.
        for i in 0..<18 {
            model.recordFeedback(BehaviorFeedbackEvent(
                eventID: eid, correctionKind: .fuzzyPinyin, lengthBucket: .medium,
                spellingForm: .fullPinyin, slot: .second, wasExposed: true,
                publicCorrectProb: 0.78, outcome: i % 2 == 0 ? .undone : .explicitDismiss,
                timestampDays: Double(i) * 0.5
            ))
            eid += 1
        }
        let ctxSuppressed = makeContext(kind: .fuzzyPinyin, q: 0.78, day: 9.5)
        XCTAssertTrue(model.predict(for: ctxSuppressed).shouldSuppressBackSlot)

        // Simulate suppressed encounters accumulating past probeMinSuppressedGap + cooldown.
        for i in 0..<model.config.probeMinSuppressedGap {
            model.recordDecisionAudit(
                correctionKind: .fuzzyPinyin, wasSuppressed: true, wasRecoveryProbe: false,
                timestampDays: 10.0 + Double(i) * 0.2
            )
        }
        // High-q suggestion after cooldown triggers recovery probe instead of staying permanently locked!
        let probePred = model.predict(for: makeContext(kind: .fuzzyPinyin, q: 0.82, day: 13.0))
        XCTAssertTrue(probePred.isRecoveryProbe)
        XCTAssertFalse(probePred.shouldSuppressBackSlot)
        model.recordDecisionAudit(correctionKind: .fuzzyPinyin, wasSuppressed: false, wasRecoveryProbe: true, timestampDays: 13.0)

        // Phase 2 (days 13..25): User's preference reverses and they accept exposed suggestions.
        for i in 0..<14 {
            model.recordFeedback(BehaviorFeedbackEvent(
                eventID: eid, correctionKind: .fuzzyPinyin, lengthBucket: .medium,
                spellingForm: .fullPinyin, slot: .second, wasExposed: true,
                publicCorrectProb: 0.78, outcome: .accepted, timestampDays: 13.0 + Double(i) * 0.8
            ))
            eid += 1
        }
        let recoveredPred = model.predict(for: makeContext(kind: .fuzzyPinyin, q: 0.72, day: 25.0))
        XCTAssertFalse(recoveredPred.shouldSuppressBackSlot)
        XCTAssertLessThan(recoveredPred.backSlotSuppressionIntent, 0.35)

        // Phase 3 (days 26..32): Downward shift (Accept -> Reject) must trigger dual-scale conflict
        // and suppress quickly without being locked by stale positive history.
        for i in 0..<12 {
            model.recordFeedback(BehaviorFeedbackEvent(
                eventID: eid, correctionKind: .fuzzyPinyin, lengthBucket: .medium,
                spellingForm: .fullPinyin, slot: .second, wasExposed: true,
                publicCorrectProb: 0.78, outcome: i % 2 == 0 ? .undone : .explicitDismiss,
                timestampDays: 26.0 + Double(i) * 0.4
            ))
            eid += 1
        }
        let shiftedPred = model.predict(for: makeContext(kind: .fuzzyPinyin, q: 0.72, day: 31.0))
        XCTAssertTrue(shiftedPred.shouldSuppressBackSlot)
        XCTAssertGreaterThan(shiftedPred.diagnostics.conflictScore, 0.0)
    }

    // MARK: - 6. Synthetic Mismatched History vs Own History Benchmark

    func testOwnHistoryBeatsMismatchedOtherHistoryOnSyntheticUsers() {
        var rng = SplitMix64(seed: 20261220)
        // User A: welcomes spellingEdit (88%), rejects fuzzyPinyin (10%), uses mixedPinyin on long inputs.
        // User B (mismatched other): rejects spellingEdit (10%), welcomes fuzzyPinyin (88%), uses fullPinyin.
        func simulateHistory(acceptSpell: Double, acceptFuzzy: Double, longForm: BehaviorSpellingForm) -> PersonalBehaviorModel {
            var m = PersonalBehaviorModel()
            var eid: UInt64 = 1
            for step in 0..<60 {
                let day = Double(step) * 0.3
                let isSpell = step % 2 == 0
                let kind: BehaviorCorrectionKind = isSpell ? .spellingEdit : .fuzzyPinyin
                let accP = isSpell ? acceptSpell : acceptFuzzy
                let r = rng.nextDouble()
                let outcome: BehaviorFeedbackOutcome
                if r < accP {
                    outcome = .accepted
                } else if r < accP + (1.0 - accP) * 0.35 {
                    outcome = .undone
                } else {
                    outcome = .explicitDismiss
                }
                m.recordFeedback(BehaviorFeedbackEvent(
                    eventID: eid, correctionKind: kind, lengthBucket: .long,
                    spellingForm: longForm, slot: .second, wasExposed: true,
                    publicCorrectProb: 0.72, outcome: outcome, timestampDays: day
                ))
                eid += 1
                m.recordSpellingCommit(eventID: eid, length: .long, form: longForm, day: day)
                eid += 1
            }
            return m
        }

        let ownModelA = simulateHistory(acceptSpell: 0.88, acceptFuzzy: 0.10, longForm: .mixedPinyin)
        let mismatchedModelB = simulateHistory(acceptSpell: 0.10, acceptFuzzy: 0.88, longForm: .fullPinyin)

        // Evaluate both models on User A's unseen test contexts:
        // Correct behavior for A: DO NOT suppress spellingEdit; DO suppress fuzzyPinyin; boost mixedPinyin budget.
        let testSpell = makeContext(kind: .spellingEdit, length: .long, form: .mixedPinyin, q: 0.65, day: 19.0)
        let testFuzzy = makeContext(kind: .fuzzyPinyin, length: .long, form: .mixedPinyin, q: 0.65, day: 19.0)

        let ownSpell = ownModelA.predict(for: testSpell)
        let ownFuzzy = ownModelA.predict(for: testFuzzy)
        let misSpell = mismatchedModelB.predict(for: testSpell)
        let misFuzzy = mismatchedModelB.predict(for: testFuzzy)

        XCTAssertFalse(ownSpell.shouldSuppressBackSlot)
        XCTAssertTrue(ownFuzzy.shouldSuppressBackSlot)
        // Mismatched history gets User A backwards!
        XCTAssertTrue(misSpell.shouldSuppressBackSlot)
        XCTAssertFalse(misFuzzy.shouldSuppressBackSlot)
        // Own history allocates higher search budget to A's preferred mixedPinyin than mismatched B.
        XCTAssertGreaterThan(ownSpell.searchBudgetPreference.multiplier, misSpell.searchBudgetPreference.multiplier + 0.4)
    }

    // MARK: - 7. Retreat-to-Full-Pinyin Protection

    func testRetreatToFullPinyinDoesNotPoisonAbbreviationBudget() {
        var model = PersonalBehaviorModel()
        var eid: UInt64 = 1

        // User initially uses abbreviated/mixed inputs on medium-length neutral phrases.
        for i in 0..<8 {
            model.recordSpellingCommit(eventID: eid, length: .medium, form: .mixedPinyin, day: Double(i) * 0.5)
            eid += 1
            model.recordFeedback(BehaviorFeedbackEvent(
                eventID: eid, correctionKind: .abbreviationExpansion, lengthBucket: .medium,
                spellingForm: .mixedPinyin, slot: .second, wasExposed: true,
                publicCorrectProb: 0.65, outcome: .accepted, timestampDays: Double(i) * 0.5
            ))
            eid += 1
        }
        // User hits 10 abbreviation recall failures and retreats to full pinyin, followed by 6 silent full-pinyin retries.
        for i in 0..<10 {
            model.recordFeedback(BehaviorFeedbackEvent(
                eventID: eid, correctionKind: .abbreviationExpansion, lengthBucket: .medium,
                spellingForm: .mixedPinyin, slot: nil, wasExposed: false,
                publicCorrectProb: 0.45, outcome: .retreatToFullPinyin, timestampDays: 4.5 + Double(i) * 0.3
            ))
            eid += 1
        }
        for i in 0..<6 {
            model.recordFeedback(BehaviorFeedbackEvent(
                eventID: eid, correctionKind: .abbreviationExpansion, lengthBucket: .medium,
                spellingForm: .fullPinyin, slot: nil, wasExposed: false,
                publicCorrectProb: 0.50, outcome: .accepted, timestampDays: 8.0 + Double(i) * 0.3
            ))
            eid += 1
        }

        let pred = model.predict(for: makeContext(kind: .abbreviationExpansion, length: .medium, form: .mixedPinyin, day: 10.0))
        // Mixed-pinyin search budget must stay healthy (> 1.0), NOT poisoned below public baseline!
        XCTAssertGreaterThan(pred.searchBudgetPreference.multiplier, 1.0)
        // And retreat events must NOT trigger back-slot suppression.
        XCTAssertEqual(pred.backSlotSuppressionIntent, 0.0)
    }

    // MARK: - 8. Exact Undo (Last & Mid-Stack by Event ID) and Idempotency

    func testExactUndoAndDuplicateIdempotency() {
        var model = PersonalBehaviorModel()
        let e1 = BehaviorFeedbackEvent(
            eventID: 101, correctionKind: .fuzzyPinyin, lengthBucket: .short,
            spellingForm: .fullPinyin, slot: .second, wasExposed: true,
            publicCorrectProb: 0.75, outcome: .undone, timestampDays: 1.0
        )
        let e2 = BehaviorFeedbackEvent(
            eventID: 102, correctionKind: .fuzzyPinyin, lengthBucket: .short,
            spellingForm: .fullPinyin, slot: .second, wasExposed: true,
            publicCorrectProb: 0.75, outcome: .undone, timestampDays: 2.0
        )
        let e3 = BehaviorFeedbackEvent(
            eventID: 103, correctionKind: .spellingEdit, lengthBucket: .long,
            spellingForm: .mixedPinyin, slot: .third, wasExposed: true,
            publicCorrectProb: 0.80, outcome: .accepted, timestampDays: 3.0
        )

        XCTAssertEqual(model.recordFeedback(e1), .applied)
        XCTAssertEqual(model.recordFeedback(e1), .duplicateIgnored)
        let snapAfter1 = model.snapshot

        XCTAssertEqual(model.recordFeedback(e2), .applied)
        XCTAssertEqual(model.recordFeedback(e3), .applied)

        // Undo middle event (e2): resulting state must match applying [e1, e3] cleanly!
        XCTAssertTrue(model.undo(eventID: 102))
        XCTAssertFalse(model.undo(eventID: 102)) // already undone

        var reference = PersonalBehaviorModel()
        reference.recordFeedback(e1)
        reference.recordFeedback(e3)
        XCTAssertEqual(model.snapshot, reference.snapshot)

        // Undo last (e3): must return exact snapshot after e1.
        XCTAssertEqual(model.undoLast(), 103)
        XCTAssertEqual(model.snapshot, snapAfter1)
    }

    // MARK: - 9. Long-Term Time Decay Back to Public Strategy

    func testTimeDecayReturnsToColdStartAfterProlongedInactivity() {
        var model = PersonalBehaviorModel()
        for i: UInt64 in 1...20 {
            model.recordFeedback(BehaviorFeedbackEvent(
                eventID: i, correctionKind: .fuzzyPinyin, lengthBucket: .medium,
                spellingForm: .abbreviated, slot: .second, wasExposed: true,
                publicCorrectProb: 0.75, outcome: .undone, timestampDays: Double(i) * 0.5
            ))
        }
        let ctxActive = makeContext(kind: .fuzzyPinyin, length: .medium, form: .abbreviated, q: 0.70, day: 11.0)
        XCTAssertTrue(model.predict(for: ctxActive).shouldSuppressBackSlot)

        // After 180 days of inactivity (~8.5 half-lives), effective counts decay below threshold
        // and predictions return cleanly to public baseline.
        let ctxStale = makeContext(kind: .fuzzyPinyin, length: .medium, form: .abbreviated, q: 0.70, day: 195.0)
        let stalePred = model.predict(for: ctxStale)
        let publicPred = PersonalBehaviorModel.publicBaselinePrediction(for: ctxStale, config: model.config)
        XCTAssertEqual(stalePred, publicPred)
    }

    // MARK: - 10. Snapshot Encode/Decode Determinism, Size Budget, and Validation

    func testSnapshotRoundTripSizeAndValidation() throws {
        var model = PersonalBehaviorModel()
        var eid: UInt64 = 1
        for kind in BehaviorCorrectionKind.allCases {
            for len in BehaviorInputLengthBucket.allCases {
                for form in BehaviorSpellingForm.allCases {
                    model.recordFeedback(BehaviorFeedbackEvent(
                        eventID: eid, correctionKind: kind, lengthBucket: len,
                        spellingForm: form, slot: .second, wasExposed: true,
                        publicCorrectProb: 0.70, outcome: eid % 3 == 0 ? .undone : .accepted,
                        timestampDays: Double(eid) * 0.25
                    ))
                    eid += 1
                }
            }
        }

        let data1 = try model.encodeSnapshot()
        let data2 = try model.encodeSnapshot()
        XCTAssertEqual(data1, data2, "Snapshot encoding must be byte-deterministic")
        // Verify string-keyed JSON objects (stable under sortedKeys across Swift/Foundation platforms).
        let jsonString = String(decoding: data1, as: UTF8.self)
        XCTAssertTrue(jsonString.contains("\"fuzzy_pinyin\":{"))
        XCTAssertTrue(jsonString.contains("\"long_6_plus\":{"))
        // Compact resource budget: full worst-case populated model should stay under 4 KB JSON.
        XCTAssertLessThan(data1.count, 4096)

        let restored = try PersonalBehaviorModel.decodeSnapshot(data1, config: model.config)
        let ctx = makeContext(kind: .fuzzyPinyin, length: .long, form: .mixedPinyin, day: 15.0)
        XCTAssertEqual(restored.predict(for: ctx), model.predict(for: ctx))

        // Reject unsupported schema version.
        var badVersion = model.snapshot
        badVersion.schemaVersion = 99
        let badVersionData = try JSONEncoder().encode(badVersion)
        XCTAssertThrowsError(try PersonalBehaviorModel.decodeSnapshot(badVersionData)) { err in
            XCTAssertEqual(err as? BehaviorSnapshotError, .unsupportedVersion(99))
        }

        // Reject negative counts.
        var negativeSnap = model.snapshot
        negativeSnap.retreatCountByLength[.short] = -1
        let negativeData = try JSONEncoder().encode(negativeSnap)
        XCTAssertThrowsError(try PersonalBehaviorModel.decodeSnapshot(negativeData)) { err in
            XCTAssertEqual(err as? BehaviorSnapshotError, .negativeCounts)
        }

        // Reject malformed payload.
        XCTAssertThrowsError(try PersonalBehaviorModel.decodeSnapshot(Data("not-json".utf8))) { err in
            XCTAssertEqual(err as? BehaviorSnapshotError, .invalidPayload)
        }
    }

    // MARK: - 11. Resource Budget Bounds & Throughput Envelope

    func testResourceBudgetBoundsAndLatencyEnvelope() {
        var model = PersonalBehaviorModel()
        var eid: UInt64 = 1

        // Stress 100% single-form updates across all length buckets to verify strict floor & multiplier caps.
        for i in 0..<100 {
            model.recordFeedback(BehaviorFeedbackEvent(
                eventID: eid, correctionKind: .abbreviationExpansion, lengthBucket: .short,
                spellingForm: .abbreviated, slot: .second, wasExposed: true,
                publicCorrectProb: 0.70, outcome: .accepted, timestampDays: Double(i) * 0.1
            ))
            eid += 1
        }
        for form in BehaviorSpellingForm.allCases {
            let pred = model.predict(for: makeContext(length: .short, form: form, day: 11.0))
            let pref = pred.searchBudgetPreference
            XCTAssertGreaterThanOrEqual(pref.multiplier, model.config.minBudgetMultiplier - 1e-9)
            XCTAssertLessThanOrEqual(pref.multiplier, model.config.maxBudgetMultiplier + 1e-9)
            let weightSum = pref.formWeights.values.reduce(0.0, +)
            XCTAssertEqual(weightSum, 1.0, accuracy: 1e-9)
            for (_, w) in pref.formWeights {
                XCTAssertGreaterThanOrEqual(w, model.config.minFormFloor - 1e-9)
            }
        }

        // Performance smoke: 2,000 predictions must complete well under 0.5 seconds even in debug mode.
        let start = Date()
        let ctx = makeContext(kind: .fuzzyPinyin, length: .medium, form: .mixedPinyin, day: 12.0)
        var acc = 0.0
        for _ in 0..<2000 {
            acc += model.predict(for: ctx).backSlotSuppressionIntent
        }
        let elapsed = Date().timeIntervalSince(start)
        XCTAssertGreaterThanOrEqual(acc, 0.0)
        XCTAssertLessThan(elapsed, 0.5)
    }
}
