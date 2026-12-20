import XCTest
@testable import VimeCore

final class ChineseFlowTests: XCTestCase {
    typealias Ranking = ChineseCandidateRanking

    func testSparseSlotsAndInitials() {
        var rows = (0..<60).map { RimeCandidate(text: "茶\($0)", comment: nil, sentence: $0 < 5) }
        rows[1].coversInput = false
        rows[5].userPhrase = true
        rows[6].initials = true
        rows[8].genuine = rows[7].genuine
        let slots = Ranking.slots(rows) { _ in true }
        XCTAssertEqual(slots.sentences, [0, 2, 3, 4])
        XCTAssertEqual(slots.others, [6, 7, 9, 10, 11, 12])
        XCTAssertEqual(slots.initials, [6])
        XCTAssertEqual(slots.all.map { slots.scoreIndex(of: $0)! }, Array(0..<slots.count))
        XCTAssertNil(slots.scoreIndex(of: 5))
        let order = Ranking.order(count: rows.count, sentences: 0..<5, slots: slots,
                                  scores: [0, 4, 2, 1, 12, 8, 0, 0, 0, 0])
        XCTAssertEqual(Array(order.prefix(8)), [6, 3, 4, 5, 7, 2, 8, 9])
        XCTAssertEqual(Array(order.suffix(47)), Array(13..<60))
    }

    func testTiesAndIneligibleSentence() {
        let rows = (0..<12).map { RimeCandidate(text: "花\($0)", comment: nil, sentence: $0 < 3) }
        let slots = Ranking.slots(rows) { $0 != "花0" }
        XCTAssertTrue(slots.sentences.isEmpty)
        let baseline = Ranking.order(count: rows.count, sentences: 0..<3)
        let scores = slots.others.indices.map { Double($0) * Ranking.placePenalty }
        XCTAssertEqual(Ranking.order(count: rows.count, sentences: 0..<3, slots: slots, scores: scores), baseline)
        XCTAssertEqual(Ranking.order(count: rows.count, sentences: 0..<3, slots: slots, scores: [.nan]), baseline)
    }

    func testPersonalBatchMatchesSingleScoresAndHonoursReset() {
        let now = Date()
        for context in ["", "好", "上午一起去", "好，今天"] {
            for input in ["shi", "Tu'ShuGuan", String(repeating: "a", count: 49)] {
                let cache = ChinesePersonalRankingCache(directory: nil)
                for _ in 0..<6 {
                    cache.record(prevText: context, committed: "图书", now: now, exclusionsActive: false)
                    cache.recordNegative(prevText: context, input: input, rejected: "图书馆", now: now, exclusionsActive: false)
                }
                let score = cache.scorer(prevText: context, input: input, now: now)
                for word in ["图书", " 图书馆 ", "图书馆里", "book", ""] {
                    XCTAssertEqual(score(word), cache.adjustment(prevText: context, input: input, candidate: word, now: now))
                }
                if context.isEmpty && input == "Tu'ShuGuan" { XCTAssertLessThan(score("图书馆"), 0) }
                cache.clear(resetID: nil)
                XCTAssertEqual(score("图书馆"), 0)
            }
        }
    }
}
