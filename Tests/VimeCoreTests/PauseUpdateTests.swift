import XCTest
@testable import VimeCore

final class PauseUpdateTests: XCTestCase {
    typealias Slot = ChineseCandidateList.Slot

    func testNewResultKeepsExistingSecondWord() {
        let old = (0..<6).map(Slot.rime)
        for slot in [Slot.correction(0), .generated(0)] {
            var next = old
            next.insert(slot, at: 1)
            ChineseCandidateList.stabilizePauseUpdate(&next, previous: old) { _ in false }
            XCTAssertEqual(next, [.rime(0), .rime(1), slot, .rime(2), .rime(3), .rime(4), .rime(5)])
        }
    }

    func testVisibleWordPromotedToSecondIsNotDemoted() {
        let old = (0..<5).map(Slot.rime)
        let promoted: [Slot] = [.rime(0), .correction(0), .rime(1), .rime(2), .rime(4)]
        var next = promoted
        ChineseCandidateList.stabilizePauseUpdate(&next, previous: old) {
            XCTAssertEqual($0, .correction(0))
            return true
        }
        XCTAssertEqual(next, promoted)
    }

    func testShortListsWinnersAndReservedSlots() {
        let old = (0..<5).map(Slot.rime)
        for input: [Slot] in [[], [.rime(0)], [.rime(0), .generated(0)],
                             [.correction(0), .rime(0), .rime(1)],
                             [.rime(0), .correction(0), .correction(1), .rime(1)],
                             [.rime(0), .phrase(0), .rime(1), .emoji(0), .rime(3)],
                             [.rime(0), .mixed(0), .rime(1), .contact(0), .rime(3)]] {
            var next = input
            ChineseCandidateList.stabilizePauseUpdate(&next, previous: old) { _ in false }
            XCTAssertEqual(next, input)
        }
    }

    func testTwoNewCorrectionsShareTheFirstFive() {
        let old = (0..<6).map(Slot.rime)
        var next = old
        next.insert(contentsOf: [.correction(0), .correction(1)], at: 1)
        let ranked = next
        ChineseCandidateList.stabilizePauseUpdate(&next, previous: old) { _ in false }
        XCTAssertEqual(next, [.rime(0), .correction(0), .rime(1), .rime(2),
                              .correction(1), .rime(3), .rime(4), .rime(5)])
        var refreshed = ranked
        ChineseCandidateList.stabilizePauseUpdate(&refreshed, previous: next) { _ in true }
        XCTAssertEqual(refreshed, next)
        for existing in [Slot.correction(0), .correction(1)] {
            var promotion = ranked
            ChineseCandidateList.stabilizePauseUpdate(&promotion, previous: old) { $0 == existing }
            XCTAssertEqual(promotion, ranked)
        }
    }

    func testPairLeavesOtherSourcesAndLeadChangesAlone() {
        let old = (0..<5).map(Slot.rime)
        for ranked: [Slot] in [
            [.rime(0), .correction(0), .correction(1), .emoji(0), .rime(1)],
            [.rime(0), .correction(0), .correction(1), .rime(1), .mixed(0)],
            [.correction(0), .rime(0), .correction(1), .rime(1), .rime(2)],
            [.rime(0), .correction(0), .correction(1), .rime(1)]
        ] {
            var next = ranked
            ChineseCandidateList.stabilizePauseUpdate(&next, previous: old) { _ in false }
            XCTAssertEqual(next, ranked)
        }
    }

    func testRepeatedUpdatesPreserveRankBoundaries() {
        for count in 0...10 {
            let old = (0..<count).map(Slot.rime)
            for index in 0...count {
                var next = old
                next.insert(.generated(0), at: index)
                let raw = next
                ChineseCandidateList.stabilizePauseUpdate(&next, previous: old) { _ in false }
                XCTAssertEqual(next.first, raw.first)
                XCTAssertEqual(next.dropFirst(3), raw.dropFirst(3))
                XCTAssertEqual(next.filter { $0 != .generated(0) }, old)
                let once = next
                ChineseCandidateList.stabilizePauseUpdate(&next, previous: old) { _ in false }
                XCTAssertEqual(next, once)
            }
        }
    }
}
