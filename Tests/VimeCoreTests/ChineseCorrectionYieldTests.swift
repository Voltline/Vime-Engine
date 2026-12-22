import XCTest
@testable import VimeCore

/// Corrections stop for the next key, and come back when it changed nothing.
final class ChineseCorrectionYieldTests: XCTestCase {
    /// With the limits the keyboard runs with, at an ordinary typing pace.
    @MainActor func testCorrectionsShowWithinTheRealLimits() async throws {
        try await withSession { session, settle in
            var shown = 0, late = 0
            for keys in ["shjiian", "wenjianafyouxiang", "pengyuo", "gongsoi", "xianzia"] {
                session.reset(preservingContext: false)
                try await settle()
                for key in keys {
                    _ = session.type(String(key))
                    try await Task.sleep(for: .milliseconds(140))
                }
                try await settle()
                try await Task.sleep(for: .milliseconds(60))
                let early = session.candidatePresentations.prefix(2).map(\.text)
                let joined = session.lateUpdates.filter { $0.key.hasSuffix("Late") }.values.reduce(0, +)
                try await Task.sleep(for: .milliseconds(700))
                let words = session.candidatePresentations
                if words.contains(where: { $0.source == .typoCorrection }) { shown += 1 }
                if session.lateUpdates.filter({ $0.key.hasSuffix("Late") }).values.reduce(0, +) > joined {
                    late += 1
                    XCTAssertEqual(words.prefix(2).map(\.text), early, keys)
                }
            }
            print("corrections shown \(shown) of 5, late \(late), updates \(session.lateUpdates)")
            XCTAssertGreaterThanOrEqual(shown, 3)
        }
    }

    @MainActor func testAKeyTypedAndDeletedAtOnceKeepsTheCorrections() async throws {
        try await withSession { session, settle in
        // Test the restart, not the interactive deadlines.
        session.rankingWindow = 2
        session.stabilityWindowOverride = 5

        @MainActor func corrected(_ keys: String, interrupted: Bool) async throws -> [String] {
            session.reset(preservingContext: false)
            try await settle()
            for key in keys { _ = session.type(String(key)); try await settle() }
            if interrupted {
                _ = session.type("a")
                _ = session.backspace()
                try await settle()
            }
            try await Task.sleep(for: .milliseconds(600))
            let corrections = Mirror(reflecting: session).descendant("corrections")
                as? [(spelling: String, candidate: RimeCandidate)]
            return try XCTUnwrap(corrections).map(\.candidate.text)
        }
        for keys in ["shjiian", "wenjianafyouxiang"] {
            let expected = try await corrected(keys, interrupted: false)
            XCTAssertFalse(expected.isEmpty, keys)
            for _ in 0..<5 {
                let resumed = try await corrected(keys, interrupted: true)
                XCTAssertEqual(resumed, expected, keys)
            }
        }
        }
    }

    @MainActor private func withSession(_ body: @MainActor (ChineseInputSession, @MainActor () async throws -> Void) async throws -> Void) async throws {
        let env = ProcessInfo.processInfo.environment
        guard let data = env["VIME_RIME_DATA"], let path = env["M4_MODEL_BUNDLE"] else {
            throw XCTSkip("Requires Rime and model bundles")
        }
        typealias Worker = JapaneseCandidateWorker
        let storage = Worker.LanguageModelStorage.shared
        let model = try ChineseLanguageModel(bundle: XCTUnwrap(Bundle(path: path)))
        _ = try model.scores(context: "", candidates: ["早餐", "出门"])
        Worker.modelQueue.sync { storage.useChinese(model) }
        defer { Worker.modelQueue.sync { storage.release() } }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let resets = KeyboardLearningResetRequests(defaults: UserDefaults(suiteName: UUID().uuidString)!)
        resets.request()
        let engine = RimeEngine(data: URL(fileURLWithPath: data), userDirectory: root, resetRequests: resets,
                                permitsLearning: false)
        defer { RimeEngine.closeUserDictionaries() }
        let session = ChineseInputSession(engine: engine, exclusionsApply: { false })
        session.setChineseLanguageModel(true)
        session.leftContextProvider = { "" }
        session.sentMessageProvider = { nil }
        @MainActor func settle() async throws {
            for _ in 0..<2000 where !session.candidatesAreCurrent { try await Task.sleep(for: .milliseconds(1)) }
            XCTAssertTrue(session.candidatesAreCurrent)
        }
        try await body(session, settle)
    }

    /// Wherever the next key stops the sliding decoder, the keys after it
    /// build on what they would have built on had the stopped key not run.
    func testAStoppedDecoderStepLeavesNoTrace() throws {
        guard let path = ProcessInfo.processInfo.environment["M4_MODEL_BUNDLE"] else {
            throw XCTSkip("Requires a model bundle")
        }
        let model = try ChineseLanguageModel(bundle: XCTUnwrap(Bundle(path: path)))
        guard let generator = ChineseSentenceGeneration.Storage.generator(for: model) else {
            throw XCTSkip("Requires the pinyin table")
        }
        func decoder() -> ChineseConsensusSlidingDecoder {
            ChineseConsensusSlidingDecoder(generator: generator, scorer: model,
                                           policy: .productionDefault(tokenizer: generator.tokenizer), baseContext: "")
        }
        let first = "womenmingtianxiawuqu", second = first + "gongyuan", last = second + "ba"
        let clean = decoder()
        _ = try clean.step(rawKeys: first)
        let expected = try clean.step(rawKeys: last)

        var asked = 0
        let counted = decoder()
        _ = try counted.step(rawKeys: first)
        _ = try counted.step(rawKeys: second, cancelled: { asked += 1; return false })
        XCTAssertGreaterThan(asked, 2)
        for stop in 1...asked {
            let stopped = decoder()
            _ = try stopped.step(rawKeys: first)
            var count = 0
            XCTAssertThrowsError(try stopped.step(rawKeys: second, cancelled: { count += 1; return count >= stop }))
            let output = try stopped.step(rawKeys: last)
            XCTAssertEqual(output.top1, expected.top1, "stopped at \(stop)")
            XCTAssertEqual(output.committedText, expected.committedText, "stopped at \(stop)")
            // The prefix may be put together from other pieces, so allow rounding.
            XCTAssertEqual(output.candidates.count, expected.candidates.count, "stopped at \(stop)")
            for (candidate, wanted) in zip(output.candidates, expected.candidates) {
                XCTAssertEqual(candidate.effectiveScore, wanted.effectiveScore, accuracy: 1e-3, "stopped at \(stop)")
            }
        }
    }
}
