import CVimeABI
@testable import VimeCore
import CABIProbe
import XCTest

final class ABITests: XCTestCase {
    @MainActor func testCClient() async {
        XCTAssertEqual(vime_probe(), 0, "C probe failed at this source line")
    }
}

private final class Snapshot {
    var text = ""
    var caret: Int64 = -1
    var choices: [String] = []
    var insertions: [String] = []
    var frame = vime_v1_frame()
}

private func snapshot(_ handle: UInt64) -> Snapshot {
    let result = Snapshot()
    let context = Unmanaged.passUnretained(result).toOpaque()
    var frame = vime_v1_frame()
    let code = vime_v1_read(handle, &frame, { context, kind, bytes, length, a, _ in
        let result = Unmanaged<Snapshot>.fromOpaque(context!).takeUnretainedValue()
        let text = String(decoding: UnsafeRawBufferPointer(start: bytes, count: length), as: UTF8.self)
        switch Int(kind) {
        case VIME1_PREEDIT: result.text = text; result.caret = a
        case VIME1_CANDIDATE: result.choices.append(text)
        case VIME1_INSERT: result.insertions.append(text)
        default: break
        }
    }, context)
    XCTAssertEqual(code, 0)
    result.frame = frame
    return result
}

extension ABITests {
    @MainActor func testReceiptsKeepAsyncCommitsOrdered() async {
        let input = KeyboardSession(asynchronousCandidates: true, permitsLearning: false)
        _ = input.activateEnglish()
        let h = registerABISession(input)
        defer { _ = vime_v1_close(h) }
        XCTAssertEqual(vime_v1_send(h, Int32(VIME1_LITERAL), "a", 1, 0, 0), 0)
        let first = snapshot(h)
        XCTAssertEqual(first.insertions, ["a"])
        input.onCommittedEdits?(.init(hostEpoch: input.hostEpoch + 1, edits: [.insert("x")]))
        XCTAssertEqual(vime_v1_revision(h), first.frame.revision)
        input.onCommittedEdits?(.init(hostEpoch: input.hostEpoch, edits: [.insert("b")]))
        XCTAssertNotEqual(vime_v1_revision(h), first.frame.revision)
        XCTAssertEqual(snapshot(h).insertions, ["a"])
        XCTAssertEqual(vime_v1_ack(h, first.frame.receipt, 1), 0)
        let second = snapshot(h)
        XCTAssertEqual(second.insertions, ["b"])
        XCTAssertEqual(vime_v1_ack(h, second.frame.receipt, 0), 0)
        XCTAssertTrue(snapshot(h).insertions.isEmpty)
    }

    @MainActor func testRimeThroughABI() async throws {
        guard let data = ProcessInfo.processInfo.environment["VIME_RIME_DATA"] else {
            throw XCTSkip("Set VIME_RIME_DATA to RimeData.bundle")
        }
        let user = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: user) }
        let input = ChineseInputSession(engine: RimeEngine(data: URL(fileURLWithPath: data),
                                                          userDirectory: user, permitsLearning: false))
        input.setChineseLanguageModel(false)
        let h = registerABISession(input)
        defer { _ = vime_v1_close(h) }
        func current() async throws -> Snapshot {
            for _ in 0..<500 {
                let frame = snapshot(h)
                if frame.frame.candidates_current != 0 && !frame.choices.isEmpty { return frame }
                try await Task.sleep(for: .milliseconds(10))
            }
            throw FrameError.timeout
        }
        XCTAssertEqual(vime_v1_send(h, Int32(VIME1_TYPE), "nihaoshijie", 11, 0, 0), 0)
        let initial = try await current()
        XCTAssertEqual(initial.caret, Int64(initial.text.utf16.count))
        let end = try XCTUnwrap(initial.text.range(of: "hao")).upperBound
        let offset = Int64(initial.text[..<end].utf16.count)
        XCTAssertEqual(vime_v1_send(h, Int32(VIME1_CARET), nil, 0, offset, 0), 0)
        let moved = try await current()
        XCTAssertEqual(moved.caret, offset)
        // Rime resegments the prefix and leaves the suffix as raw keys.
        XCTAssertEqual(moved.text, input.markedText?.text)
        XCTAssertEqual(moved.text.filter { !$0.isWhitespace }, "nihaoshijie")
        let index = Int64(try XCTUnwrap(moved.choices.firstIndex(of: "你好")))
        XCTAssertEqual(vime_v1_send(h, Int32(VIME1_SELECT), nil, 0, index, initial.frame.revision), Int32(VIME1_STALE))
        XCTAssertEqual(vime_v1_send(h, Int32(VIME1_SELECT), nil, 0, index, moved.frame.revision), 0)
        let rest = try await current()
        XCTAssertTrue(rest.text.hasPrefix("你好"))
        XCTAssertTrue(rest.choices.contains("世界"))
        XCTAssertEqual(rest.caret, Int64(rest.text.utf16.count))
    }

    private enum FrameError: Error { case timeout }
}

extension ABITests {
    @MainActor func testKoreanAndJapaneseIsolation() async {
        let ko = vime_v1_open(Int32(VIME1_KO))
        let ja = vime_v1_open(Int32(VIME1_JA))
        defer {
            XCTAssertEqual(vime_v1_close(ko), 0)
            XCTAssertEqual(vime_v1_close(ja), 0)
        }
        let keys = "ㅎㅏㄴ"
        XCTAssertEqual(vime_v1_send(ko, Int32(VIME1_TYPE), keys, keys.utf8.count, 0, 0), 0)
        XCTAssertEqual(snapshot(ko).text, "한")
        XCTAssertEqual(snapshot(ko).caret, 1)
        XCTAssertTrue(snapshot(ja).text.isEmpty)
        XCTAssertEqual(vime_v1_send(ja, Int32(VIME1_CARET), nil, 0, 0, 0), Int32(VIME1_UNHANDLED))
        XCTAssertEqual(vime_v1_send(ko, Int32(VIME1_BACKSPACE), nil, 0, 0, 0), 0)
        XCTAssertEqual(snapshot(ko).text, "하")
        XCTAssertEqual(vime_v1_send(ko, Int32(VIME1_RESET), nil, 0, 0, 0), 0)
        XCTAssertTrue(snapshot(ko).text.isEmpty)
    }
}
