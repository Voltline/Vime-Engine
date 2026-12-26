import XCTest
@testable import VimeCore

/// The first-place filter on made-up scores: model log probabilities for
/// Rime's first three candidates.
final class ChineseFirstPlaceFilterTests: XCTestCase {
    private func order(_ scores: [Double], style: ChineseFirstPlaceFilter.Style, correction: Int? = nil,
                       temporal: [Int: Double] = [:], filtered: Bool = true) -> Int? {
        var candidates = ["时候", "事后", "诗后"].map { RimeCandidate(text: $0, comment: nil) }
        if let correction { candidates[correction].correction = true }
        var slots = ChineseCandidateRanking.Slots()
        slots.others = [0, 1, 2]
        let filter = filtered ? ChineseFirstPlaceFilter(candidates: candidates, style: style, keys: 5, context: 6) : nil
        return ChineseCandidateRanking.order(count: 3, sentences: 0..<0, slots: slots, scores: scores,
                                             temporal: temporal, filter: filter).first
    }

    func testAClearlyBetterWordStillMovesUp() {
        XCTAssertEqual(order([-14, -5, -16], style: .full), 1)
    }

    func testARuleSpellingNeedsMoreThanTheModelsPreference() {
        // Without the filter the second word wins by 1.5 after its place.
        XCTAssertEqual(order([-9, -6.5, -16], style: .full, correction: 1, filtered: false), 1)
        XCTAssertEqual(order([-9, -6.5, -16], style: .full, correction: 1), 0)
    }

    func testTheSeasonsLeadStands() {
        // The rule-spelling case above, but the season's bonus picks the second word.
        XCTAssertEqual(order([-9, -8.5, -16], style: .full, correction: 1, temporal: [1: 1.5], filtered: false), 1)
        XCTAssertEqual(order([-9, -8.5, -16], style: .full, correction: 1, filtered: false), 0)
        XCTAssertEqual(order([-9, -8.5, -16], style: .full, correction: 1, temporal: [1: 1.5]), 1)
    }

    func testTheWeightsMatchTheFeatures() {
        XCTAssertEqual(ChineseFirstPlaceFilter.weights.count, 22)
    }
}
