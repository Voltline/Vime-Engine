import CRime
import Foundation
import XCTest

/// The nine-key schema (vime_t9): digits 2–9 spell pinyin, letters spell the
/// syllables picked from the syllable bar.
final class T9Tests: XCTestCase {
    override class func setUp() { RimeSmokeTests.setUp() }

    private func session() -> VimeRimeSession {
        let session = vime_rime_create_session()
        XCTAssertTrue(vime_rime_select_schema(session, "vime_t9"))
        return session
    }

    private func type(_ text: String, into session: VimeRimeSession) {
        for scalar in text.unicodeScalars { _ = vime_rime_process_key(session, Int32(scalar.value), 0) }
    }

    private func snapshot(_ session: VimeRimeSession, limit: Int32 = 20)
        -> (input: String?, preedit: String?, candidates: [(text: String, comment: String)]) {
        var raw = vime_rime_snapshot(session, limit)
        defer { vime_rime_snapshot_free(&raw) }
        let candidates = (0..<Int(raw.candidateCount)).map {
            (String(cString: raw.candidates[$0].text), raw.candidates[$0].comment.map { String(cString: $0) } ?? "")
        }
        return (raw.input.map { String(cString: $0) }, raw.preedit.map { String(cString: $0) }, candidates)
    }

    func testDigitsSpellWords() {
        let session = session()
        defer { vime_rime_destroy_session(session) }
        type("64426", into: session)  // nihao
        let state = snapshot(session)
        XCTAssertEqual(state.input, "64426")
        XCTAssertEqual(state.candidates.first?.text, "你好")
        XCTAssertEqual(state.candidates.first?.comment, "ni hao", "the spelling hint gives the reading")
    }

    func testHomophoneReadingsAndSnapshotOwnership() throws {
        let id = session()
        defer { vime_rime_destroy_session(id) }
        type("64", into: id)
        var first = vime_rime_snapshot(id, 60)
        defer { vime_rime_snapshot_free(&first) }
        let count = Int(first.candidateCount)
        XCTAssertGreaterThan(count, 9)
        let expanded = snapshot(id, limit: 300)
        let prefix = expanded.candidates.prefix(count)
        XCTAssertEqual(prefix.count, count)
        for (word, reading) in [("你", "ni"), ("米", "mi")] {
            let item = try XCTUnwrap(prefix.first { $0.text == word })
            XCTAssertEqual(item.comment, reading)
        }

        // A new translation and dictionary reads must not overwrite strings
        // owned by a snapshot retained across menu replacement.
        vime_rime_clear(id)
        type("9458746426", into: id)
        XCTAssertTrue(snapshot(id, limit: 300).candidates.contains {
            $0.text == "一路平安" && $0.comment == "yi lu ping an"
        })
        for (index, item) in prefix.enumerated() {
            let saved = first.candidates[index]
            XCTAssertEqual(String(cString: saved.text), item.text)
            XCTAssertEqual(saved.comment.map { String(cString: $0) } ?? "", item.comment)
        }
    }

    func testDeepMenuPreservesOrderAndSelectionAcrossDeduplication() throws {
        let id = session()
        defer { vime_rime_destroy_session(id) }
        type("7", into: id)
        var prefix: [String] = []
        for limit: Int32 in [7, 8, 60, 300, 384, 385, 600] {
            let words = snapshot(id, limit: limit).candidates.map { $0.text }
            XCTAssertEqual(Array(words.prefix(prefix.count)), prefix)
            XCTAssertEqual(Set(words.map { Data($0.utf8) }).count, words.count)
            prefix = words
        }
        let expected = try XCTUnwrap(prefix.dropFirst(400).first)
        XCTAssertTrue(vime_rime_select_candidate(id, 400))
        var selected = vime_rime_snapshot(id, 1)
        defer { vime_rime_snapshot_free(&selected) }
        XCTAssertEqual(selected.commit.map { String(cString: $0) }, expected)
    }

    func testLongWordReadingAfterExpandingMenu() throws {
        let session = session()
        defer { vime_rime_destroy_session(session) }
        type("9458746426", into: session)  // yi lu ping an
        let first = try XCTUnwrap(snapshot(session, limit: 1).candidates.first)
        let expanded = snapshot(session, limit: 64)
        XCTAssertEqual(expanded.candidates.first?.text, first.text)
        XCTAssertEqual(expanded.candidates.first?.comment, first.comment)
        let index = try XCTUnwrap(expanded.candidates.firstIndex { $0.text == "一路平安" })
        XCTAssertEqual(expanded.candidates[index].comment, "yi lu ping an")
        XCTAssertTrue(vime_rime_select_candidate(session, index))
        var raw = vime_rime_snapshot(session, 1)
        defer { vime_rime_snapshot_free(&raw) }
        XCTAssertEqual(raw.commit.map { String(cString: $0) }, "一路平安")
        XCTAssertNil(raw.input)
    }

    func testLongReadingSurvivesHintLimits() throws {
        let session = session()
        defer { vime_rime_destroy_session(session) }
        // Older bundles limit spelling hints to 8 or 64 syllables.
        for pairs in [4, 32] {
            let prefix = String(repeating: "64426", count: pairs)
            XCTAssertTrue(vime_rime_set_input(session, prefix))
            let before = snapshot(session)
            XCTAssertEqual(before.candidates.first?.comment.split(separator: " ").count, pairs * 2)
            let suffix = "64426"
            for digit in suffix {
                type(String(digit), into: session)
                let first = try XCTUnwrap(snapshot(session).candidates.first)
                XCTAssertGreaterThan(first.text.count, pairs * 2)
                XCTAssertEqual(first.comment.split(separator: " ").count, first.text.count)
            }
            XCTAssertEqual(snapshot(session).input, prefix + suffix)
            for _ in suffix {
                XCTAssertTrue(vime_rime_process_key(session, 0xff08, 0))
                XCTAssertFalse(try XCTUnwrap(snapshot(session).candidates.first).comment.isEmpty)
            }
            let restored = snapshot(session)
            XCTAssertEqual(restored.input, prefix)
            XCTAssertEqual(restored.candidates.first?.comment, before.candidates.first?.comment)
            XCTAssertEqual(restored.candidates.map { $0.text }, before.candidates.map { $0.text })
        }
        type("64426", into: session)
        let first = try XCTUnwrap(snapshot(session).candidates.first)
        XCTAssertTrue(vime_rime_select_candidate(session, 0))
        var raw = vime_rime_snapshot(session, 1)
        defer { vime_rime_snapshot_free(&raw) }
        XCTAssertEqual(raw.commit.map { String(cString: $0) }, first.text)
        XCTAssertNil(raw.input)
    }

    func testSentenceAndAbbreviation() {
        let session = session()
        defer { vime_rime_destroy_session(session) }
        type("94664486", into: session)  // zhongguo
        let state = snapshot(session)
        XCTAssertTrue(state.candidates.prefix(3).contains { $0.text == "中国" })
        vime_rime_clear(session)
        type("5464824", into: session)  // jingtai
        XCTAssertEqual(snapshot(session).candidates.first?.text, "静态")
    }

    func testDisconnectedLeanGraphStillBuildsSentences() {
        let session = session()
        defer { vime_rime_destroy_session(session) }
        // 5 has only j/k/l. This prefix requires abbreviations before
        // the last four digits, so the full graph must remain available.
        type("55564426744543", into: session)
        var raw = vime_rime_snapshot(session, 60)
        defer { vime_rime_snapshot_free(&raw) }
        XCTAssertTrue((0..<Int(raw.candidateCount)).contains {
            raw.candidates[$0].coversInput && raw.candidates[$0].sentence
        })
    }

    func testPickedSyllableNarrowsTheReading() {
        let session = session()
        defer { vime_rime_destroy_session(session) }
        type("xiong'486", into: session)
        let state = snapshot(session)
        XCTAssertFalse(state.candidates.prefix(5).contains { $0.text == "中国" })
    }

    func testAmbiguousPrefixSurvivesCompletionAndBackspace() {
        let session = session()
        defer { vime_rime_destroy_session(session) }
        // Several spellings lead to the same position at the ninth digit.
        type("644267445", into: session)
        let before = snapshot(session, limit: 60)
        XCTAssertGreaterThan(before.candidates.count, 1)
        type("43", into: session)
        XCTAssertEqual(snapshot(session).candidates.first?.text, "你好世界")
        for _ in 0..<2 { XCTAssertTrue(vime_rime_process_key(session, 0xff08, 0)) }
        let restored = snapshot(session, limit: 60)
        XCTAssertEqual(restored.input, before.input)
        XCTAssertEqual(restored.preedit, before.preedit)
        XCTAssertEqual(restored.candidates.map { $0.text }, before.candidates.map { $0.text })
        XCTAssertEqual(restored.candidates.map { $0.comment }, before.candidates.map { $0.comment })
        type("43", into: session)
        XCTAssertEqual(snapshot(session).candidates.first?.text, "你好世界")
    }

    func testAbbreviationLookupPreservesEveryReadingAfterRestore() {
        let session = session()
        defer { vime_rime_destroy_session(session) }
        for digits in ["64", "644", "6442"] {
            XCTAssertTrue(vime_rime_set_input(session, digits))
            let before = snapshot(session, limit: 60)
            XCTAssertFalse(before.candidates.isEmpty)
            let split = digits.map(String.init).joined(separator: "'")
            XCTAssertTrue(vime_rime_set_input(session, split))
            XCTAssertFalse(snapshot(session, limit: 12).candidates.isEmpty)
            XCTAssertTrue(vime_rime_set_input(session, digits))
            let after = snapshot(session, limit: 60)
            XCTAssertEqual(before.candidates.map { $0.text }, after.candidates.map { $0.text })
            XCTAssertEqual(before.candidates.map { $0.comment }, after.candidates.map { $0.comment })
        }
    }

    func testPreviewKeepsOriginalMenuAndSelection() throws {
        let live = session()
        let reference = session()
        defer {
            vime_rime_destroy_session(live)
            vime_rime_destroy_session(reference)
        }
        for digits in ["64", "644", "6442"] {
            XCTAssertTrue(vime_rime_set_input(live, digits))
            let before = snapshot(live, limit: 60)
            let split = digits.map(String.init).joined(separator: "'")
            XCTAssertTrue(vime_rime_set_input(reference, split))
            let expected = snapshot(reference, limit: 12)
            var preview = vime_rime_preview_initials(live, split, 12)
            defer { vime_rime_snapshot_free(&preview) }
            XCTAssertEqual(preview.input.map { String(cString: $0) }, split)
            XCTAssertEqual((0..<Int(preview.candidateCount)).map {
                String(cString: preview.candidates[$0].text)
            }, expected.candidates.map { $0.text })
            let after = snapshot(live, limit: 60)
            XCTAssertEqual(after.input, digits)
            XCTAssertEqual(after.preedit, before.preedit)
            XCTAssertEqual(after.candidates.map { $0.text }, before.candidates.map { $0.text })
            XCTAssertEqual(after.candidates.map { $0.comment }, before.candidates.map { $0.comment })
        }
        let first = try XCTUnwrap(snapshot(live).candidates.first)
        XCTAssertTrue(vime_rime_select_candidate(live, 0))
        var commit = vime_rime_snapshot(live, 1)
        defer { vime_rime_snapshot_free(&commit) }
        XCTAssertEqual(commit.commit.map { String(cString: $0) }, first.text)
    }

    func testPreviewRejectsMiddleCaretAndMismatchedDigits() {
        let live = session()
        defer { vime_rime_destroy_session(live) }
        type("64", into: live)
        var wrong = vime_rime_preview_initials(live, "6'5", 12)
        defer { vime_rime_snapshot_free(&wrong) }
        XCTAssertNil(wrong.input)
        vime_rime_set_caret(live, 1)
        var middle = vime_rime_preview_initials(live, "6'4", 12)
        defer { vime_rime_snapshot_free(&middle) }
        XCTAssertNil(middle.input)
        var state = vime_rime_snapshot(live, 1)
        defer { vime_rime_snapshot_free(&state) }
        XCTAssertEqual(state.inputCaret, 1)
        XCTAssertEqual(state.input.map { String(cString: $0) }, "64")
    }

    func testLongAmbiguousTailMatchesFreshLookup() {
        let session = session()
        defer { vime_rime_destroy_session(session) }
        let digits = "94686649663694675429426"
        type(digits, into: session)
        let typed = snapshot(session, limit: 60)
        XCTAssertFalse(typed.candidates.isEmpty)
        for _ in 0..<4 { XCTAssertTrue(vime_rime_process_key(session, 0xff08, 0)) }
        type(String(digits.suffix(4)), into: session)
        let restored = snapshot(session, limit: 60)
        vime_rime_clear(session)
        XCTAssertTrue(vime_rime_set_input(session, digits))
        let fresh = snapshot(session, limit: 60)
        for state in [typed, restored] {
            XCTAssertEqual(state.preedit, fresh.preedit)
            XCTAssertEqual(state.candidates.map { $0.text }, fresh.candidates.map { $0.text })
            XCTAssertEqual(state.candidates.map { $0.comment }, fresh.candidates.map { $0.comment })
        }
    }

    func testSpeed() {
        let session = session()
        defer { vime_rime_destroy_session(session) }
        let clock = ContinuousClock()
        let input = "936643664742684264"
        var worst = Duration.zero
        for scalar in input.unicodeScalars {
            let start = clock.now
            _ = vime_rime_process_key(session, Int32(scalar.value), 0)
            _ = snapshot(session, limit: 60)
            worst = max(worst, clock.now - start)
        }
        XCTAssertLessThan(worst, .milliseconds(100), "one key and its candidates")
    }
}
