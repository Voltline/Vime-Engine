import CoreGraphics
import XCTest
@testable import VimeCore

final class PinyinTypingIntentTests: XCTestCase {
    // Vime's phone keys at 440 pt.
    private let rows = ["qwertyuiop", "asdfghjkl", "zxcvbnm"]
    private func key(_ letter: Character) -> KeyHitCorrection.Key {
        let r = rows.firstIndex { $0.contains(letter) }!, c = Array(rows[r]).firstIndex(of: letter)!
        let x = [5 + CGFloat(c) * 43.8, 27.5 + CGFloat(c) * 43.75, 70.7 + CGFloat(c) * 43.8][r]
        return .init(letter: letter, body: CGRect(x: x, y: CGFloat(r) * 56, width: 36.8, height: 46.5))
    }
    /// The letter typed for a tap on `touched` toward `other`, `depth` key heights or widths inside its edge.
    private func typed(_ touched: Character, toward other: Character, depth: CGFloat, after input: String, _ intent: PinyinTypingIntent,
                       english: @escaping (String) -> Bool = { _ in false }) -> Character {
        let a = key(touched), b = key(other), dx = b.body.midX - a.body.midX, dy = b.body.midY - a.body.midY
        let sideways = abs(dy) < 1
        let point = CGPoint(x: sideways ? (dx > 0 ? a.body.maxX - depth * 36.8 : a.body.minX + depth * 36.8) : a.body.midX + max(-14, min(14, dx)),
                            y: sideways ? a.body.midY : (dy > 0 ? a.body.maxY - depth * 46.5 : a.body.minY + depth * 46.5))
        XCTAssertTrue(a.body.contains(point))
        guard let choice = KeyHitCorrection.replacement(at: point, touched: a, neighbours: [b], prior: { KeyHitCorrection.pinyinPrior(after: input) }) else { return touched }
        return intent.keeps(a, over: b, at: point, after: input, english: english) ? touched : choice
    }

    func testInitialsInsideTheKeyStay() {
        let h = key("h"), u = key("u"), tap = CGPoint(x: 276, y: 60)
        XCTAssertEqual(KeyHitCorrection.replacement(at: tap, touched: h, neighbours: [u]) { KeyHitCorrection.pinyinPrior(after: "x") }, "u", "today's rule types xu for xh")
        XCTAssertTrue(PinyinTypingIntent().keeps(h, over: u, at: tap, after: "x"))
    }

    func testASlipInFullPinyinIsStillCorrected() {
        XCTAssertEqual(typed("y", toward: "u", depth: 0.02, after: "womenx", PinyinTypingIntent()), "u", "women xu…")
        XCTAssertEqual(typed("i", toward: "u", depth: 0.02, after: "zhongg", PinyinTypingIntent()), "u", "zhonggu…")
    }

    func testTheInputSoFarDecides() {
        let intent = PinyinTypingIntent(), full = intent.logRatio("u", "h", after: "womenx")!, short = intent.logRatio("u", "h", after: "wmzx")!
        XCTAssertGreaterThan(full, short + 1, "after whole syllables a vowel is likelier than after initials")
    }

    func testTheTouchDecides() {
        let intent = PinyinTypingIntent()
        let h = key("h"), u = key("u")
        XCTAssertTrue(intent.keeps(h, over: u, at: CGPoint(x: h.body.midX, y: h.body.midY), after: "wome"))
        XCTAssertFalse(intent.keeps(h, over: u, at: CGPoint(x: u.body.midX, y: u.body.midY), after: "x"))
    }

    func testEnglishEvidenceFavoursTheWord() {
        let words = ["hello"], begins: (String) -> Bool = { t in words.contains { $0.hasPrefix(t) } }
        let intent = PinyinTypingIntent()
        XCTAssertGreaterThan(intent.logRatio("l", "k", after: "hel", english: begins)!, intent.logRatio("l", "k", after: "hel")!)
    }

    func testInputItCannotReadKeepsTodaysRule() {
        let intent = PinyinTypingIntent(), tap = CGPoint(x: 276, y: 60)
        for input in ["Xi", "x1", "学", "x h"] { XCTAssertFalse(intent.keeps(key("h"), over: key("u"), at: tap, after: input), input) }
        XCTAssertNotNil(intent.logRatio("a", "h", after: "xi'"))
        XCTAssertNotNil(intent.logRatio("a", "h", after: ""))
    }

    func testLongInputStaysFinite() {
        let intent = PinyinTypingIntent()
        for input in [String(repeating: "zhuang", count: 20), String(repeating: "x", count: 120), String(repeating: "v", count: 120)] {
            let r = intent.logRatio("u", "h", after: input)!
            XCTAssertTrue(r.isFinite, input)
        }
    }

    func testNoStateOrUnboundedScores() {
        let intent = PinyinTypingIntent()
        XCTAssertEqual(MemoryLayout<PinyinTypingIntent>.size, 0)
        let long = String(repeating: "v", count: 1000)
        XCTAssertNil(intent.logRatio("u", "h", after: long))
        XCTAssertFalse(intent.keeps(key("h"), over: key("u"), at: .zero, after: long))
    }
}
