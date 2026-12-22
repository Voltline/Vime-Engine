import XCTest
@testable import VimeCore

final class ChineseBehaviorPolicyTests: XCTestCase {
    typealias G = ChineseSentenceGeneration
    typealias Slot = ChineseCandidateList.Slot

    func testFeaturesUseOpenLettersAndSyllableCount() throws {
        let mixed = try XCTUnwrap(ChineseBehaviorFeatures(letters: "mingtj", preedit: "ming t j"))
        XCTAssertEqual(mixed.keyCount, 6)
        XCTAssertEqual(mixed.syllableCount, 3)
        XCTAssertFalse(mixed.fullSyllables)
        XCTAssertFalse(mixed.initialsOnly)
        XCTAssertTrue(try XCTUnwrap(ChineseBehaviorFeatures(letters: "mtj", preedit: "m t j")).initialsOnly)
        XCTAssertNil(ChineseBehaviorFeatures(letters: "\u{0}mtj", preedit: "m t j"))
    }

    func testRestraintNeverRemovesOrPromotesTheLead() {
        for lead in [Slot.rime(0), .correction(0), .generated(0), .phrase(0)] {
            var menu = [lead, .correction(1), .correction(2), .rime(1), .emoji(0)]
            let original = menu
            ChineseCandidateList.deferBackSuggestion(&menu) { _, _ in false }
            XCTAssertEqual(menu, original)
            ChineseCandidateList.deferBackSuggestion(&menu) { $0 == 2 && $1 == 2 }
            XCTAssertEqual(menu, [lead, .correction(1), .rime(1), .correction(2), .emoji(0)])
            menu = original
            ChineseCandidateList.deferBackSuggestion(&menu) { _, _ in true }
            XCTAssertEqual(menu, [lead, .correction(2), .rime(1), .correction(1), .emoji(0)])
        }
        var small = [Slot.rime(0), .correction(0), .rime(1)]
        ChineseCandidateList.deferBackSuggestion(&small) { _, _ in true }
        XCTAssertEqual(small, [.rime(0), .correction(0), .rime(1)])
    }

    private func item(_ text: String, _ task: Double, _ lm: Double = 0) -> G.Pooled {
        .init(text: text, task: task, model: lm, tokens: 1)
    }

    func testReserveCannotChangeWinnerOrFillMoreThanOneSlot() throws {
        let pool = [item("早餐", 0), item("早点", 4)]
        for protected in [true,false] {
            let old = try XCTUnwrap(G.decide(pool: pool, currentLead: "早餐", leadProtected: protected))
            let next = try XCTUnwrap(G.supplement(old, pool: pool, reserve: [item("早饭", 9), item("早上", 8)], lead: "早餐"))
            XCTAssertEqual(next.leads, old.leads)
            XCTAssertEqual(next.candidate, old.candidate)
            XCTAssertEqual(next.candidates.map(\.text), ["早点","早饭"])
            XCTAssertEqual(G.supplement(next, pool: pool, reserve: [item("早上", 10)], lead: "早餐"), next)
        }
    }

    func testNoPromotionFromAbstentionAndNoDuplicate() {
        let pool = [item("喝水", 0)]
        let added = G.supplement(nil, pool: pool, reserve: [item("喝茶", 1)], lead: "喝水")
        XCTAssertEqual(added?.leads, false)
        XCTAssertNil(G.supplement(nil, pool: pool, reserve: [item("喝水", 9)], lead: "喝水"))
        XCTAssertNil(G.supplement(nil, pool: pool, reserve: [item("喝茶", -3)], lead: "喝水"))
        XCTAssertNil(G.supplement(nil, pool: pool, reserve: [item("喝茶", .nan)], lead: "喝水"))
        XCTAssertNil(G.supplement(nil, pool: pool, reserve: [item("喝茶", 12,-4)], lead: "喝水"))
    }
}
