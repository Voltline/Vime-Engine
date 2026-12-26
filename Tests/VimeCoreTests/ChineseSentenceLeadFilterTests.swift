import XCTest
@testable import VimeCore

/// The sentence-lead filter on made-up scores of a generated sentence
/// against the lead it would replace.
final class ChineseSentenceLeadFilterTests: XCTestCase {
    private func allows(margin: Double, model: Double, generation: Double, gap: Double, keys: String) -> Bool {
        let top = ChineseSentenceLeadFilter.Ranked(text: "你好世界", generationScore: generation,
                                                   modelScore: -20 + model, score: generation + 2)
        let rest = (1..<4).map { ChineseSentenceLeadFilter.Ranked(text: "句\($0)", generationScore: generation - gap,
                                                                    modelScore: -30, score: generation + 2 - gap) }
        return ChineseSentenceLeadFilter.allows(ranked: [top] + rest, lead: "你还是姐", leadInPool: true, leadScore: -20,
                                                margin: margin, tolerated: false, fullSyllables: false, keys: keys)
    }

    func testAClearlyBetterSentenceStillLeads() {
        XCTAssertTrue(allows(margin: 12, model: 10, generation: -4, gap: 4, keys: "nhsj"))
    }

    func testANarrowWinKeepsTheLead() {
        XCTAssertFalse(allows(margin: 0.3, model: 0.2, generation: -14, gap: 0.1, keys: "woxhd"))
    }

    func testTheWeightsMatchTheFeatures() {
        XCTAssertEqual(ChineseSentenceLeadFilter.weights.count, 13)
    }
}
