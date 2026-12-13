import Foundation
import XCTest
import VimeNative

final class SessionTests: XCTestCase {
    func testMissingPack() {
        XCTAssertThrowsError(try NativeSession(dictionary: URL(fileURLWithPath: "/missing-pack.vdict")))
    }

    func testLearningRequiresFieldOptInAndAppliedSelection() throws {
        guard let path = ProcessInfo.processInfo.environment["VIME_TEST_PACK"] else {
            throw XCTSkip("Set VIME_TEST_PACK to a compiled demo or full dictionary")
        }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = folder.appendingPathComponent("native.vusr")
        let broken = Data("truncated".utf8)
        try broken.write(to: store)
        let s = try NativeSession(dictionary: URL(fileURLWithPath: path), personalStore: store)
        _ = try s.startInput()
        func choose() throws -> NativeFrame {
            let frame = try s.send("type", text: "nihao")
            return try s.select(XCTUnwrap(frame.candidates.firstIndex { $0.text == "你好" }), in: frame)
        }
        XCTAssertNil(try choose().learningRevision)
        XCTAssertThrowsError(try s.startInput(allowLearning: true)) { error in
            guard case NativeSession.Failure.engine(9) = error else { return XCTFail("Expected corrupt store") }
        }
        XCTAssertNil(try choose().learningRevision)
        XCTAssertEqual(try Data(contentsOf: store), broken)
        try FileManager.default.removeItem(at: store)
        _ = try s.startInput(allowLearning: true)
        let stale = try choose()
        XCTAssertNotNil(stale.learningRevision)
        _ = try s.startInput(allowLearning: true)
        XCTAssertThrowsError(try s.acknowledge(stale, eventID: 1))
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.path))
        let applied = try choose()
        _ = try s.acknowledge(applied, eventID: .max)
        XCTAssertTrue(FileManager.default.fileExists(atPath: store.path))
        XCTAssertThrowsError(try s.acknowledge(applied, eventID: 2))
        _ = try s.startInput()
        XCTAssertNil(try choose().learningRevision)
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
