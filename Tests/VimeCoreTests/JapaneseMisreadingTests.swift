import Foundation
import KanaKanjiConverterModule
import XCTest
@testable import VimeCore

/// A misread word (ふいんき → 雰囲気) joins the list after the first five
/// candidates, never leads it, and teaches neither learning layer.
final class JapaneseMisreadingTests: XCTestCase {
    let table = JapaneseMisreadings(text: """
        # word\tmisreading\treading
        雰囲気\tふいんき\tふんいき
        作務衣\tさむい\tさむえ
        作務衣\tさむい\tさむえ
        踏襲\tふしゅう\tとうしゅう
        bad line
        同じ\tおなじ\tおなじ
        """)

    func kana(_ text: String) -> ComposingText {
        var c = ComposingText(); c.insertAtCursorPosition(text, inputStyle: .direct); return c
    }

    func engineList(_ count: Int, reading: String) -> [CandidateSnapshot] {
        (0..<count).map { JapaneseMisreadingCandidates.snapshot(.init(surface: "語\($0)", reading: "ゴ"),
                                                                composing: kana(reading), revision: 1) }
    }

    func testTableReadsWholeReadingsOnly() {
        XCTAssertEqual(table.entries(forReading: "フインキ"), [.init(surface: "雰囲気", reading: "フンイキ")])
        XCTAssertEqual(table.entries(forReading: "サムイ").count, 1, "Duplicates collapse")
        XCTAssertTrue(table.entries(forReading: "フイン").isEmpty, "No prefix match")
        XCTAssertTrue(table.entries(forReading: "オナジ").isEmpty, "A right reading is no misreading")
    }

    func testMergePlacesAfterTheFirstFive() {
        let merged = JapaneseMisreadingCandidates.merge(engineList(8, reading: "ふいんき"), composing: kana("ふいんき"),
                                                        revision: 1, table: table)
        XCTAssertEqual(merged.count, 9)
        XCTAssertEqual(merged.firstIndex { $0.text == "雰囲気" }, JapaneseMisreadingCandidates.insertionIndex)
        XCTAssertEqual(merged[5].source, .misreading)
        XCTAssertEqual(merged[5].reading, "フンイキ")
        XCTAssertFalse(merged[5].learningEligible)
        XCTAssertNil(merged[5].preferenceScope)
        XCTAssertEqual(merged[5].presentation.detailAnnotation, String(localized: "正确读音 ふんいき"))

        // Short lists get it last; an engine word with that surface is not repeated.
        let short = JapaneseMisreadingCandidates.merge(engineList(2, reading: "ふいんき"), composing: kana("ふいんき"),
                                                       revision: 1, table: table)
        XCTAssertEqual(short.last?.text, "雰囲気")
        let shown = engineList(3, reading: "ふいんき") + [JapaneseMisreadingCandidates.snapshot(
            .init(surface: "雰囲気", reading: "フンイキ"), composing: kana("ふいんき"), revision: 1)]
        XCTAssertEqual(JapaneseMisreadingCandidates.merge(shown, composing: kana("ふいんき"), revision: 1, table: table)
            .filter { $0.text == "雰囲気" }.count, 1)
    }

    func testRomajiWaitsForTheWholeReading() {
        var pending = ComposingText()
        pending.insertAtCursorPosition("fuink", inputStyle: .roman2kana)
        let list = engineList(6, reading: "ふいん")
        XCTAssertEqual(JapaneseMisreadingCandidates.merge(list, composing: pending, revision: 1, table: table).count, 6)
        var done = ComposingText()
        done.insertAtCursorPosition("fuinki", inputStyle: .roman2kana)
        XCTAssertTrue(JapaneseMisreadingCandidates.merge(list, composing: done, revision: 1, table: table)
            .contains { $0.text == "雰囲気" })
    }

    /// Through the session: listed after five, committed without learning.
    @MainActor func testSessionCommitsWithoutLearning() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let session = KeyboardSession(memoryDirectoryURL: root, permitsLearning: true)
        session.misreadings = table
        _ = session.type("ふいんき")
        let index = try XCTUnwrap(session.candidateSnapshots.firstIndex { $0.source == .misreading })
        XCTAssertGreaterThanOrEqual(index, min(JapaneseMisreadingCandidates.insertionIndex, session.candidateSnapshots.count - 1))
        XCTAssertEqual(session.choose(index), [.insert("雰囲気")])
        XCTAssertFalse(session.isComposing)
        // Choosing it taught nothing: next time it is still below the first five.
        _ = session.type("ふいんき")
        let again = try XCTUnwrap(session.candidateSnapshots.firstIndex { $0.text == "雰囲気" })
        XCTAssertEqual(session.candidateSnapshots[again].source, .misreading)
        XCTAssertGreaterThanOrEqual(again, min(JapaneseMisreadingCandidates.insertionIndex, session.candidateSnapshots.count - 1))
        _ = session.choose(0)

        // Without a table nothing is added.
        session.misreadings = nil
        _ = session.type("ふいんき")
        XCTAssertFalse(session.candidateSnapshots.contains { $0.source == .misreading })
    }
}
