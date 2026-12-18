import XCTest
@testable import VimeCore

final class NineKeyPinyinTests: XCTestCase {
    func testSingleLettersOnFirstKey() {
        XCTAssertEqual(Array(NineKeyPinyin.options(for: "8").suffix(3)), ["t", "u", "v"])
        XCTAssertTrue(NineKeyPinyin.options(for: "4").contains("i"))
        XCTAssertEqual(NineKeyPinyin.input("8", picking: "u"), "u'")
    }

    func testUndoOnlyTrailingPick() {
        XCTAssertEqual(NineKeyPinyin.undoPick(in: RimeState(input: "ni'hao'", preedit: "ni hao")), "ni'426")
        XCTAssertNil(NineKeyPinyin.undoPick(in: RimeState(input: "ni'4", preedit: "ni 4")))
        XCTAssertNil(NineKeyPinyin.undoPick(in: RimeState(input: "ni'hao'", preedit: "你hao")))
        XCTAssertNil(NineKeyPinyin.undoPick(in: RimeState(input: "ni'hao'", preedit: "ni hao", caret: 3)))
        // The digit-to-letter transition starts a new segment even without a break.
        XCTAssertEqual(NineKeyPinyin.unpickingLast("6i'"), "64")
        XCTAssertNil(NineKeyPinyin.unpickingLast("ni!'"))
    }

    @MainActor func testQueuedBackspacesUndoPick() async throws {
        guard let data = ProcessInfo.processInfo.environment["VIME_RIME_DATA"] else {
            throw XCTSkip("Requires Rime data")
        }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let engine = RimeEngine(data: URL(fileURLWithPath: data), userDirectory: root, permitsLearning: false)
        let session = ChineseInputSession(engine: engine)
        func settle() async throws {
            for _ in 0..<500 {
                if session.candidatesAreCurrent { return }
                try await Task.sleep(for: .milliseconds(5))
            }
            XCTFail("Timed out waiting for candidates")
        }
        session.setChineseLayout(.nineKey, shuangpin: .flypy)
        try await settle()
        _ = session.type("64426")
        try await settle()
        _ = session.chooseLeadingSyllable("ni")
        try await settle()
        XCTAssertEqual(session.raw, "ni'426")
        for _ in 0..<4 { _ = session.backspace() }
        try await settle()
        XCTAssertEqual(session.raw, "64")
    }
}
