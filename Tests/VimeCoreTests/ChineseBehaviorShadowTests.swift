import XCTest
@testable import VimeCore

@MainActor final class ChineseBehaviorShadowTests: XCTestCase {
    private var context: BehaviorPredictionContext {
        .init(correctionKind: .spellingEdit, lengthBucket: .short, spellingForm: .fullPinyin,
              slot: .second, publicCorrectProb: 0.6, displacedStandardMass: 0.2,
              publicWouldShow: true, timestampDays: 1)
    }

    private func run(_ shadow: ChineseBehaviorShadow, id: UInt64 = 1, estimate: Bool = true,
                     painted: Bool = true, generation: Int = 2, covers: Bool = true,
                     itemCovers: Bool = true, text: String = "早饭", multiple: Bool = false) {
        func send(_ ms: Int64, _ kind: FeedbackEvent.Kind, _ q: BehaviorPredictionContext? = nil) {
            shadow.record(.init(time: Int64(id)*1000+ms, episode: id, field: "a", kind: kind), estimate: q)
        }
        let items = [FeedbackListItem(text: "早点", source: .generated),
                     FeedbackListItem(text: "早饭", source: .wordCorrection, rule: .edit, coversInput: itemCovers),
                     FeedbackListItem(text: "早餐", source: multiple ? .rimeRule : .rime)]
        send(0, .edit(.insert, position: 0, keys: "zaocan"))
        send(10, .list(generation: 1, items: items), context)
        send(20, .list(generation: 2, items: items), estimate ? context : nil)
        if painted { send(30, .painted(generation: 2, first: 0, last: 2)) }
        send(500, .choose(generation: generation, index: 1, via: .tap))
        send(510, .commit(text: text, coversInput: covers))
    }

    func testMissingOrAmbiguousEstimateOnlyCountsAggregate() throws {
        for missing in [true, false] {
            let shadow = try ChineseBehaviorShadow()
            let before = try shadow.model.encodeSnapshot()
            run(shadow, estimate: !missing, multiple: !missing)
            XCTAssertEqual(shadow.aggregates.rules[.edit]?.acceptedExplicit, 1)
            XCTAssertEqual(try shadow.model.encodeSnapshot(), before)
        }
    }

    func testRejectUnknownExposureStalePartialAndMismatchedChoices() throws {
        let shadow = try ChineseBehaviorShadow()
        let before = try shadow.model.encodeSnapshot()
        run(shadow, painted: false)
        run(shadow, id: 2, generation: 1)
        run(shadow, id: 3, covers: false)
        run(shadow, id: 4, itemCovers: false)
        run(shadow, id: 5, text: "午饭")
        XCTAssertNil(shadow.aggregates.rules[.edit])
        XCTAssertEqual(try shadow.model.encodeSnapshot(), before)
    }

    func testUndoOfDuplicateLeavesFirstEpisodeIntact() throws {
        let shadow = try ChineseBehaviorShadow()
        let before = try shadow.model.encodeSnapshot()
        run(shadow)
        let after = try shadow.model.encodeSnapshot()
        XCTAssertNotEqual(before, after)
        run(shadow, id: 2)
        shadow.record(.init(time: 2600, episode: 2, field: "a", kind: .deletedAfterCommit(count: 2)))
        XCTAssertEqual(shadow.aggregates.rules[.edit]?.acceptedExplicit, 1)
        XCTAssertEqual(try shadow.model.encodeSnapshot(), after)
    }

    func testSnapshotRoundTripPreservesOtherSlotsAndRejectsVersionMismatch() throws {
        let shadow = try ChineseBehaviorShadow()
        run(shadow)
        var snapshot = try shadow.snapshot()
        snapshot.models["other"] = .init(version: 7, state: Data([1, 2]))
        XCTAssertEqual(try ChineseBehaviorShadow(snapshot: snapshot).snapshot(), snapshot)
        snapshot.models["behavior"]?.version = -1
        XCTAssertThrowsError(try ChineseBehaviorShadow(snapshot: snapshot))
    }
}
