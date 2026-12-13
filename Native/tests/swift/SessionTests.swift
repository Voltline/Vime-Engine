import Foundation
import XCTest
import VimeNative

final class SessionTests: XCTestCase {
    func testMissingPack() {
        XCTAssertThrowsError(try NativeSession(dictionary: URL(fileURLWithPath: "/missing-pack.vdict")))
    }

    func testFieldAndSelection() throws {
        guard let path = ProcessInfo.processInfo.environment["VIME_TEST_PACK"] else {
            throw XCTSkip("Set VIME_TEST_PACK to a compiled demo or full dictionary")
        }
        let s = try NativeSession(dictionary: URL(fileURLWithPath: path))
        let original = try s.send("type", text: "nihaoshijie")
        XCTAssertEqual(original.selectedRange.location, original.preedit.utf16.count)
        XCTAssertEqual(try s.moveCaret(toPreeditOffset: 5).preedit, original.preedit)
        XCTAssertEqual(try s.send("backspace").preedit, "nihashijie")
        let corrected = try s.send("type", text: "i")
        XCTAssertThrowsError(try s.select(0, in: original))
        let prefix = try s.select(XCTUnwrap(corrected.candidates.firstIndex { $0.text == "你还" }), in: corrected)
        XCTAssertEqual(prefix.preedit, "你还shijie")
        XCTAssertEqual(prefix.caret, 8)
        XCTAssertTrue(prefix.edits.isEmpty)
        XCTAssertEqual(try s.moveCaret(toPreeditOffset: 0).caret, 2)
        let end = try s.moveCaret(toPreeditOffset: Int.max)
        let result = try s.select(XCTUnwrap(end.candidates.firstIndex { $0.text == "世界" }), in: end)
        XCTAssertEqual(result.edits.compactMap(\.insert), ["你还世界"])
        XCTAssertFalse(result.composing)
        let old = try s.send("type", text: "ni")
        XCTAssertTrue(try s.send("startInput").preedit.isEmpty)
        _ = try s.send("type", text: "ni")
        XCTAssertThrowsError(try s.select(0, in: old))
        XCTAssertThrowsError(try s.send("type", text: "a\0b"))
    }
}
