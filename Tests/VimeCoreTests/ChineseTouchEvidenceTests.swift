import XCTest
@testable import VimeCore

final class ChineseTouchEvidenceTests: XCTestCase {
    private func log(_ input: String, _ odds: [ChineseTouchEvidence.Odds?]) -> ChineseTouchEvidence {
        var evidence = ChineseTouchEvidence()
        var typed = ""
        for (letter, touch) in zip(input, odds) {
            evidence.append(letter, odds: touch, after: typed)
            typed.append(letter)
        }
        return evidence
    }

    func testOddsFollowTheInputAndItsOpenPart() {
        let evidence = log("huo", [nil, nil, ["i": -1, "p": -9]])
        XCTAssertEqual(evidence.odds(for: "huo", at: 2, replacement: "i"), -1)
        // Words chosen from the front leave the rest open.
        XCTAssertEqual(evidence.odds(for: "uo", at: 1, replacement: "p"), -9)
        XCTAssertNil(evidence.odds(for: "hua", at: 2, replacement: "i"))
        XCTAssertNil(evidence.odds(for: "huo", at: 0, replacement: "g"))
    }

    func testADeleteDropsTheTouchOfWhatItRemoved() {
        var evidence = log("hu", [["g": -2], ["y": -3]])
        evidence.append("o", odds: ["i": -1], after: "h")
        XCTAssertEqual(evidence.odds(for: "ho", at: 0, replacement: "g"), -2)
        XCTAssertEqual(evidence.odds(for: "ho", at: 1, replacement: "i"), -1)
        XCTAssertNil(evidence.odds(for: "ho", at: 1, replacement: "y"))
    }

    func testThePenaltyIsZeroWithoutATouch() {
        let evidence = log("huo", [nil, nil, nil])
        XCTAssertEqual(evidence.neighbourPenalty(input: "huo", spelling: "hui"), 0)
        XCTAssertEqual(evidence.borderIndices(input: "huo"), [])
    }

    func testATouchedInitialMayTakeItsNeighbour() {
        // zj typed as xj: the initial x is no full syllable, so only a touch
        // near z lets the search replace it.
        XCTAssertFalse(PinyinSpellingCorrection.sentenceSpellings(for: "xjmian").contains { $0.spelling == "zjmian" })
        XCTAssertTrue(PinyinSpellingCorrection.sentenceSpellings(for: "xjmian", touched: [0]).contains { $0.spelling == "zjmian" })
    }

    #if VIME_EVAL
    func testACentredTouchGuardsAndABorderTouchInvites() {
        EvalKnobs.values = ["zh.touchK": 2]
        defer { EvalKnobs.values = [:] }
        let evidence = log("huo", [nil, nil, ["i": -0.5, "p": -11.4]])
        XCTAssertLessThan(evidence.neighbourPenalty(input: "huo", spelling: "hui"), 0)
        XCTAssertGreaterThan(evidence.neighbourPenalty(input: "huo", spelling: "hup"), 0)
        // Not a one-letter replacement, or no touch there: no say.
        XCTAssertEqual(evidence.neighbourPenalty(input: "huo", spelling: "hoi"), 0)
        XCTAssertEqual(evidence.neighbourPenalty(input: "huo", spelling: "guo"), 0)
    }

    func testBorderTouchesAreThePlacesToSearch() {
        EvalKnobs.values = ["zh.touchK": 2]
        defer { EvalKnobs.values = [:] }
        let evidence = log("huo", [["g": -11], ["y": -10], ["i": -1, "p": -11]])
        XCTAssertEqual(evidence.borderIndices(input: "huo"), [2])
        XCTAssertEqual(evidence.borderIndices(input: "hua"), [])
    }
    #endif
}
