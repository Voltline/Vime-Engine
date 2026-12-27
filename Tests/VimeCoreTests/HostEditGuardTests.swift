import XCTest
@testable import VimeCore

final class HostEditGuardTests: XCTestCase {
    func testUndoNeedsAnIdentifiedFieldAndNoSelection() {
        for anchor: KeyboardUndoAnchor? in [
            nil, .init(document: "", before: "", after: "", selection: nil),
            .init(document: "note", before: "", after: "", selection: "茶")
        ] {
            var writes: [String] = []
            var offered = false
            let host = KeyboardHostConnection(setMarkedText: { _, _ in }, unmarkText: {},
                insertText: { writes.append($0) }, deleteBackward: {}, deleteToLineStart: { "面包" },
                undoAnchor: { anchor })
            host.onUndoAvailabilityChange = { offered = $0 }
            host.apply([.deleteToLineStart])
            XCTAssertFalse(offered)
            XCTAssertFalse(host.canUndoLineDeletion)
            host.apply([.undoLineDeletion])
            XCTAssertTrue(writes.isEmpty)
        }
    }

    func testUndoOnceAndOnlyInOriginalField() {
        var field = "note"
        var writes: [String] = []
        let host = KeyboardHostConnection(setMarkedText: { _, _ in }, unmarkText: {},
            insertText: { writes.append($0) }, deleteBackward: {}, deleteToLineStart: { "面包" },
            undoAnchor: { .init(document: field, before: "", after: "", selection: nil) })
        host.apply([.deleteToLineStart])
        XCTAssertTrue(host.canUndoLineDeletion)
        host.apply([.undoLineDeletion, .undoLineDeletion])
        XCTAssertEqual(writes, ["面包"])
        host.apply([.deleteToLineStart])
        field = "other"
        host.apply([.undoLineDeletion])
        XCTAssertEqual(writes, ["面包"])
    }

    func testReplacementRequiresCaretAtEndOfOwnedMark() throws {
        for range in [NSRange(location: 1, length: 0), NSRange(location: 0, length: 2)] {
            var mutations = 0
            let host = KeyboardHostConnection(setMarkedText: { _, _ in }, unmarkText: { mutations += 1 },
                insertText: { _ in mutations += 1 }, deleteBackward: { mutations += 1 },
                undoAnchor: { .init(document: "note", before: "5+12", after: "", selection: nil) })
            host.updatePreedit(try XCTUnwrap(KeyboardPreedit(text: "12", selectedRange: range)))
            let request = KeyboardTextReplacement(anchor: .init(document: "note", before: "5+", after: ""),
                markedText: "12", committedSuffix: "5+", text: "17")
            XCTAssertFalse(host.replaceText(request))
            XCTAssertEqual(mutations, 0)
            XCTAssertEqual(host.markedText, "12")
        }
    }

    func testReplacementCannotInventAnInsertionOrUseAnUnknownField() {
        for (doc, suffix) in [("note", ""), ("", "5+2")] {
            var mutations = 0
            let host = KeyboardHostConnection(setMarkedText: { _, _ in }, unmarkText: {},
                insertText: { _ in mutations += 1 }, deleteBackward: { mutations += 1 },
                undoAnchor: { .init(document: doc, before: "5+2", after: "", selection: nil) })
            let request = KeyboardTextReplacement(anchor: .init(document: doc, before: "5+2", after: ""),
                markedText: nil, committedSuffix: suffix, text: "7")
            XCTAssertFalse(host.replaceText(request))
            XCTAssertNil(KeyboardPartialCommitReceipt(replacement: request))
            XCTAssertEqual(mutations, 0)
        }
    }

    func testReplacementStillWorksForAllMarkedExpression() {
        var writes: [String] = []
        let host = KeyboardHostConnection(setMarkedText: { _, _ in }, unmarkText: {},
            insertText: { writes.append($0) }, deleteBackward: { writes.append("-") },
            undoAnchor: { .init(document: "note", before: "2+3", after: "", selection: nil) })
        host.updatePreedit(KeyboardPreedit(text: "2+3"))
        let request = KeyboardTextReplacement(anchor: .init(document: "note", before: "", after: ""),
            markedText: "2+3", committedSuffix: "", text: "5")
        XCTAssertTrue(host.replaceText(request))
        XCTAssertNotNil(KeyboardPartialCommitReceipt(replacement: request))
        XCTAssertEqual(writes, ["-", "-", "-", "5"])
    }
}

extension HostEditGuardTests {
    func testReceiptNeedsAFieldIdentity() {
        XCTAssertNil(KeyboardPartialCommitReceipt(document: "", before: "面", after: "", selection: nil,
                                                  ownedMark: nil, edits: [.insert("包")], preedit: nil))
    }

    func testChangedFieldRejectsReplacementWithoutMovingCaret() {
        var mutations = 0
        let host = KeyboardHostConnection(setMarkedText: { _, _ in }, unmarkText: { mutations += 1 },
            insertText: { _ in mutations += 1 }, deleteBackward: { mutations += 1 },
            undoAnchor: { .init(document: "a", before: "3+4", after: "", selection: nil) })
        host.updatePreedit(KeyboardPreedit(text: "4"))
        let request = KeyboardTextReplacement(anchor: .init(document: "b", before: "3+", after: ""),
            markedText: "4", committedSuffix: "3+", text: "7")
        XCTAssertFalse(host.replaceText(request))
        XCTAssertEqual(host.markedText, "4")
        XCTAssertEqual(mutations, 0)
    }
}
