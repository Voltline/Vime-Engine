import XCTest
@testable import VimeCore

final class ChineseInitialsTests: XCTestCase {
    typealias Correction = ChineseSentenceCorrection

    private let lexicon = ChinesePinyinLexicon(readings: [
        "你": ["ni"], "好": ["hao"], "世": ["shi"], "界": ["jie"],
        "年": ["nian"], "花": ["hua"], "手": ["shou"], "机": ["ji"],
        "行": ["xing", "hang"], "学": ["xue"], "习": ["xi"], "书": ["shu"]
    ])

    private func decision(_ keys: String?, literal: String, proposal: String,
                          score: Double = 20, protected: Bool = false) throws -> Correction.Decision {
        let option = Correction.Option(spelling: "shouji", edit: .swap, rank: 0,
                                       candidate: RimeCandidate(text: proposal, comment: nil))
        return try XCTUnwrap(Correction.decide(literal: 0, text: literal, options: [option], scores: [score],
                                               protected: protected, typed: keys, lexicon: lexicon))
    }

    func testCorrectionBudgetPreservesStrictMarginAndMissingLiteral() {
        let option = Correction.Option(spelling: "shouji", edit: .swap, rank: 0,
                                       candidate: RimeCandidate(text: "手机", comment: nil))
        let tie = -Correction.showMargin - option.penalty
        XCTAssertFalse(Correction.needsScoring([], literal: nil))
        XCTAssertTrue(Correction.needsScoring([option], literal: nil))
        XCTAssertFalse(Correction.needsScoring([option], literal: tie))
        XCTAssertTrue(Correction.needsScoring([option], literal: tie.nextDown))
        XCTAssertFalse(Correction.needsScoring([option], literal: tie.nextUp))
    }

    func testKeepsLiteralAndStillOffersAlternative() throws {
        let result = try decision("nhsj", literal: "你好世界", proposal: "手机")
        XCTAssertFalse(result.leads)
        XCTAssertEqual(result.option.candidate.genuine, "手机")
        XCTAssertEqual(result.total, 19.5)
        XCTAssertFalse(Correction.overtakesGenerated(result, typed: "nhsj", generatedScore: -30))
        XCTAssertFalse(try decision("xxsj", literal: "学习书籍", proposal: "手机",
                                    protected: true).leads)
    }

    func testDoubledKeyMustExplainTheWholeProposedReading() throws {
        for (keys, text) in [("nnhsj", "年你好世界"), ("nhhsj", "你花好世界"),
                             ("nhssj", "你花手世界"), ("nhsjj", "你花手机界")] {
            XCTAssertTrue(try decision(keys, literal: text, proposal: "你好世界").leads)
            XCTAssertFalse(try decision(keys, literal: text, proposal: "你年世界").leads)
            XCTAssertFalse(try decision(keys, literal: text, proposal: "你好世界", score: 7.5).leads)
            XCTAssertFalse(try decision(keys, literal: text, proposal: "你好世界", protected: true).leads)
        }
        XCTAssertFalse(try decision("xxsj", literal: "学习手机", proposal: "手机").leads)
    }

    func testPolyphonicAndUnknownReadings() throws {
        XCTAssertFalse(try decision("xhsj", literal: "行好世界", proposal: "手机").leads)
        XCTAssertFalse(try decision("hhsj", literal: "行好世界", proposal: "手机").leads)
        XCTAssertTrue(try decision("nhsj", literal: "你好书籍", proposal: "手机").leads)
        XCTAssertTrue(try decision("nhsj", literal: "你年世界", proposal: "手机").leads)
    }

    func testOtherInputPathsAndThresholds() throws {
        for keys: String? in [nil, "nihaosj", "nihaoshijie"] {
            XCTAssertTrue(try decision(keys, literal: "你好世界", proposal: "手机").leads)
        }
        XCTAssertFalse(try decision("nihaoshijie", literal: "你好世界", proposal: "手机", score: 9.5).leads)
        XCTAssertTrue(try decision("nihaosj", literal: "你好世界", proposal: "手机", score: 9.5).leads)
    }

    func testPauseOrderingRetainsAlternativeWithoutStealingLead() throws {
        let result = try decision("nhsj", literal: "你好世界", proposal: "手机")
        typealias List = ChineseCandidateList
        let words = ["你好世界", "你好", "你"]
        for generationFirst in [false, true] {
            var previous = words.indices.map(List.Slot.rime)
            for both in [false, true] {
                let generated = generationFirst || both
                let corrected = !generationFirst || both
                var next = List.slots(rime: words, order: Array(words.indices),
                                      corrections: corrected ? [result.option.candidate.text] : [],
                                      correctionLeads: corrected && result.leads,
                                      mixed: 0, placement: .none, phrases: [],
                                      generated: generated ? ["年花手机"] : [], generatedLeads: false)
                List.stabilizePauseUpdate(&next, previous: previous) { previous.contains($0) }
                XCTAssertEqual(next.first, .rime(0))
                if corrected { XCTAssertTrue(next.prefix(5).contains(.correction(0))) }
                if generated { XCTAssertTrue(next.prefix(5).contains(.generated(0))) }
                previous = next
            }
        }
    }

    func testDuplicateAlignmentHandlesPolyphonicAndTrailingKeys() {
        // 行 may match the key on either side of a repeated initial.
        XCTAssertFalse(Correction.preservesInitials("学习行手机", typed: "xxhsj", proposed: "学行手机",
                                                   lexicon: lexicon))
        XCTAssertFalse(Correction.preservesInitials("学习行手机机", typed: "xxhsjj", proposed: "学习行手机",
                                                   lexicon: lexicon))
        XCTAssertTrue(Correction.preservesInitials("学习行手机机", typed: "xxhsjj", proposed: "学习行好机",
                                                  lexicon: lexicon))
    }
}
