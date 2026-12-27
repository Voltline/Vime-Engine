import Foundation
import XCTest
@testable import VimeCore

final class ChineseBufferTransitionTests: XCTestCase {
    @MainActor private func makeSession() throws -> ChineseInputSession {
        guard let data = ProcessInfo.processInfo.environment["VIME_RIME_DATA"] else { throw XCTSkip("Requires Rime") }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let suite = root.lastPathComponent
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock {
            RimeEngine.closeUserDictionaries()
            UserDefaults.standard.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
        }
        RimeEngine.reopenUserDictionaries()
        let engine = RimeEngine(data: URL(fileURLWithPath: data), userDirectory: root,
                                resetRequests: .init(defaults: defaults),
                                permitsLearning: false)
        return ChineseInputSession(engine: engine, exclusionsApply: { false })
    }

    @MainActor private func waitUntil(_ condition: () -> Bool) async throws {
        for _ in 0..<500 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(4))
        }
        XCTFail("Timed out waiting for current candidates")
    }
}

extension ChineseBufferTransitionTests {
    @MainActor func testBufferTransitions() async throws {
        let input = try makeSession()
        defer { input.reset() }
        func number() {
            _ = input.type("v")
            _ = input.type("1")
            _ = input.type("2")
            XCTAssertEqual(input.raw, "v12")
        }
        number()
        _ = input.toggleEnglish()
        XCTAssertEqual(input.type("a"), [.insert("12"), .insert("a")])
        XCTAssertEqual(input.raw, "")
        XCTAssertFalse(input.isComposing)
        XCTAssertEqual(input.toggleEnglish(), [])
        input.reset()
        number()
        input.setTraditionalChinese(true)
        try await waitUntil { input.candidatesAreCurrent }
        XCTAssertEqual(input.candidatePresentations.map(\.text), ChineseSpecialConversions.vModeCandidates(for: "v12", traditional: true).map(\.text))
        input.setChineseLayout(.nineKey)
        try await waitUntil { input.candidatesAreCurrent }
        XCTAssertEqual(input.raw, "")
        XCTAssertFalse(input.isComposing)
        input.reset()
        input.setChineseLayout(.fullPinyin)
        _ = input.type("wo")
        _ = input.type("1")
        XCTAssertEqual(input.raw, "wo1")
        input.setChineseLayout(.nineKey)
        try await waitUntil { input.candidatesAreCurrent }
        XCTAssertEqual(input.raw, "")
        XCTAssertFalse(input.isComposing)
    }
}

extension ChineseBufferTransitionTests {
    @MainActor func testLiveSettingsInvalidateOldCandidates() async throws {
        let input = try makeSession()
        defer { input.reset() }
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        input.specialConversionsNow = { now }
        input.setSpecialConversionFormats(date: .chinese, time: .colon)
        _ = input.type("rq")
        try await waitUntil { input.candidatesAreCurrent }
        let a = try XCTUnwrap(ChineseSpecialConversions.candidates(for: "rq", now: now).first?.text)
        let b = try XCTUnwrap(ChineseSpecialConversions.candidates(for: "rq", now: now, options: .init(dateFormat: .slash)).first?.text)
        let token = try XCTUnwrap(input.candidatePresentations.first { $0.text == a }?.selectionToken)
        input.setSpecialConversionFormats(date: .slash, time: .colon)
        XCTAssertTrue(input.candidatePresentations.contains { $0.text == b })
        XCTAssertEqual(input.chooseCandidate(token), [])
        input.reset()
        _ = input.type("umumu")
        try await waitUntil { input.candidatesAreCurrent }
        XCTAssertTrue(input.candidatePresentations.contains { $0.text == "林" })
        input.setRadicalLookup(false)
        XCTAssertFalse(input.candidatePresentations.contains { $0.text == "林" })
        input.setRadicalLookup(true)
        XCTAssertTrue(input.candidatePresentations.contains { $0.text == "林" })
    }

    @MainActor func testCaretClampsBeforeMeasuringDistance() async throws {
        let input = try makeSession()
        defer { input.reset() }
        _ = input.type("nihao")
        try await waitUntil { input.candidatesAreCurrent }
        XCTAssertNotNil(input.moveCaret(toPreeditOffset: Int.min))
        XCTAssertEqual(input.markedText?.selectedRange.location, 0)
        XCTAssertNotNil(input.moveCaret(toPreeditOffset: Int.max))
        XCTAssertEqual(input.markedText?.selectedRange.location, input.markedText?.text.utf16.count)
    }
}
