import XCTest
@testable import VimeCore

@MainActor
final class SentContextTests: XCTestCase {
    private func sent() -> KeyboardSentMessage {
        let memory = KeyboardSentMessage()
        memory.observe(document: "chat", before: "喝茶", after: "", ownDeletion: false, now: 9)
        memory.observe(document: "chat", before: "", after: "", ownDeletion: false, now: 10)
        return memory
    }

    func testRedactedSnapshotRevokesEarlierContext() {
        let memory = sent()
        XCTAssertEqual(memory.text(now: 11), "喝茶")
        memory.observe(document: "chat", before: nil, after: nil, ownDeletion: false, now: 12)
        XCTAssertNil(memory.text(now: 13))
        memory.observe(document: "chat", before: "", after: "", ownDeletion: false, now: 14)
        XCTAssertNil(memory.text(now: 15))
    }

    func testMissingIdentityCannotLinkTwoFields() {
        let memory = KeyboardSentMessage()
        memory.observe(document: "", before: "午饭", after: "", ownDeletion: false, now: 0)
        memory.observe(document: "", before: "", after: "", ownDeletion: false, now: 1)
        XCTAssertNil(memory.text(now: 2))
    }

    func testExpirationCannotBeUndoneByClockReversal() {
        let memory = sent()
        XCTAssertNil(memory.text(now: 10 + KeyboardSentMessage.lifetime))
        XCTAssertNil(memory.text(now: 12))
        XCTAssertNil(sent().text(now: 9))
    }

    func testOldDraftIsNotInferredAsANewSend() {
        let memory = KeyboardSentMessage()
        memory.observe(document: "a", before: "晚餐", after: "", ownDeletion: false, now: 0)
        memory.observe(document: "a", before: "", after: "", ownDeletion: false, now: KeyboardSentMessage.lifetime)
        XCTAssertNil(memory.text(now: KeyboardSentMessage.lifetime + 1))
    }

    func testIncompleteTailCannotConfirmEndOfMessage() {
        let memory = KeyboardSentMessage()
        memory.observe(document: "a", before: "晚餐", after: nil, ownDeletion: false, now: 0)
        memory.observe(document: "a", before: "", after: "", ownDeletion: false, now: 1)
        XCTAssertNil(memory.text(now: 2))
    }

    func testTrimsBeforeTakingSuffix() {
        for prefix in ["茶", String(repeating: " ", count: 80)] {
            let memory = KeyboardSentMessage()
            let value = prefix + " " + String(repeating: "面", count: KeyboardSentMessage.limit - 1)
            memory.observe(document: "a", before: value, after: "", ownDeletion: false, now: 0)
            memory.observe(document: "a", before: "", after: "", ownDeletion: false, now: 1)
            let expected = String(value.trimmingCharacters(in: .whitespacesAndNewlines).suffix(KeyboardSentMessage.limit))
            XCTAssertEqual(memory.text(now: 2), expected)
        }
    }

    func testShortPauseAndBoundedUnicodeTail() {
        let memory = KeyboardSentMessage()
        let word = String(repeating: "面", count: 120) + "🍵"
        memory.observe(document: "a", before: "  " + word + "  ", after: " ", ownDeletion: false, now: 1)
        memory.observe(document: "a", before: "", after: "", ownDeletion: false, now: 1)
        XCTAssertEqual(memory.text(now: 2), String(word.suffix(KeyboardSentMessage.limit)))
        memory.observe(document: "a", before: "好", after: "", ownDeletion: false, now: 3)
        memory.observe(document: "a", before: "", after: "", ownDeletion: true, now: 4)
        XCTAssertEqual(memory.text(now: 5), String(word.suffix(KeyboardSentMessage.limit)))
        memory.observe(document: "b", before: "", after: "", ownDeletion: false, now: 6)
        XCTAssertNil(memory.text(now: 7))
    }
}
