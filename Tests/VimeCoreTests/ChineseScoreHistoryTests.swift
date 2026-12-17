import Foundation
import XCTest
@testable import VimeCore

final class ChineseScoreHistoryTests: XCTestCase {
    private let batch = ChineseScoreHistory.Batch(generation: 1, scores: [-1, -2])
    private let texts = ["你好", "拟好"]

    func testOnlyExactBatchesMatchOnce() {
        var history = ChineseScoreHistory()
        func lookup(_ context: String = "é", _ candidates: [String]? = nil, generation: UInt64? = 1) -> [Double]? {
            history.save(input: "ni", context: "é", texts: texts, batch: batch)
            return history.take(input: "ni", context: context, texts: candidates ?? texts, generation: generation)?.scores
        }
        XCTAssertNil(lookup("e\u{301}"))
        XCTAssertNil(lookup("é", texts.reversed()))
        XCTAssertNil(lookup("é", ["你好"]))
        XCTAssertNil(lookup("é", ["你好", "你号"]))
        XCTAssertNil(lookup(generation: nil))
        XCTAssertNil(lookup(generation: 2))
        XCTAssertEqual(lookup(), batch.scores)
        XCTAssertNil(history.take(input: "ni", context: "é", texts: texts, generation: 1))
    }

    func testCoalescedEditsAndLimits() {
        var history = ChineseScoreHistory()
        func save(_ key: String, context: String = "") {
            history.save(input: key, context: context, texts: texts, batch: batch)
        }
        func take(_ key: String, context: String = "") -> [Double]? {
            history.take(input: key, context: context, texts: texts, generation: 1)?.scores
        }
        save("n")
        save("ni")
        history.advance(to: "n")
        history.advance(to: "ni")
        XCTAssertNil(take("ni"))
        XCTAssertEqual(take("n"), batch.scores)
        save("ni")
        XCTAssertNil(take("na"))
        save("n")
        history.advance(to: "")
        XCTAssertNil(take("n"))
        for i in 1...65 { save(String(repeating: "a", count: i)) }
        XCTAssertEqual(take("aa"), batch.scores)
        XCTAssertNil(take("a"))
        let large = String(repeating: "a", count: 65536)
        save("n", context: large)
        XCTAssertNil(take("n", context: large))
    }

    @MainActor func testBackspaceReusesOnlyWithinComposition() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let data = env["VIME_RIME_DATA"], let path = env["M4_MODEL_BUNDLE"] else {
            throw XCTSkip("Requires Rime and model bundles")
        }
        typealias Worker = JapaneseCandidateWorker
        let storage = Worker.LanguageModelStorage.shared
        let model = try ChineseLanguageModel(bundle: XCTUnwrap(Bundle(path: path)))
        // Cold model initialization can exceed the ranking window. This test
        // exercises reuse of an on-time score, never a late refinement.
        _ = try model.scores(context: "", candidates: texts)
        Worker.modelQueue.sync { storage.useChinese(model) }
        defer { Worker.modelQueue.sync { storage.release() } }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let session = ChineseInputSession(engine: RimeEngine(data: URL(fileURLWithPath: data),
                                                              userDirectory: root, permitsLearning: false))
        session.setChineseLanguageModel(true)
        func settle() async throws {
            for _ in 0..<500 {
                if session.candidatesAreCurrent { return }
                try await Task.sleep(for: .milliseconds(5))
            }
            XCTFail("Timed out waiting for candidates")
        }
        func predictions() -> Int { Worker.modelQueue.sync { model.batch.predictions } }
        let start = predictions()
        _ = session.type("n")
        try await settle()
        let first = session.stripPresentations.map(\.text)
        XCTAssertGreaterThan(predictions(), start)
        _ = session.type("i")
        try await settle()
        let before = predictions()
        _ = session.backspace()
        try await settle()
        XCTAssertEqual(predictions(), before)
        XCTAssertEqual(session.stripPresentations.map(\.text), first)
        _ = session.type("i")
        try await settle()
        session.reset(preservingContext: false)
        try await settle()
        _ = session.type("nih")
        try await settle()
        let cold = predictions()
        _ = session.backspace()
        try await settle()
        XCTAssertGreaterThan(predictions(), cold)

        // Switching away and back to the same weights invalidates the batch.
        _ = session.type("h")
        try await settle()
        _ = session.type("a")
        try await settle()
        Worker.modelQueue.sync { storage.useChinese(model) }
        let reloaded = predictions()
        _ = session.backspace()
        try await settle()
        XCTAssertGreaterThan(predictions(), reloaded)
    }
}
