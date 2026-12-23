import XCTest
@testable import VimeCore

final class ChineseLearnedLeadTests: XCTestCase {
    typealias Ranking = ChineseCandidateRanking

    func testLearnedLeadIsOnlyAWholeInputLearnedFirst() {
        var rows = (0..<4).map { RimeCandidate(text: "词\($0)", comment: nil) }
        XCTAssertNil(Ranking.learnedLead(rows))
        rows[1].userPhrase = true
        XCTAssertNil(Ranking.learnedLead(rows))
        rows[0].userPhrase = true
        XCTAssertEqual(Ranking.learnedLead(rows), 0)
        rows[0].coversInput = false
        XCTAssertNil(Ranking.learnedLead(rows))
    }

    func testGuardWeighsWhatTheContextAddsOverNoContext() {
        var rows = (0..<4).map { RimeCandidate(text: "词\($0)", comment: nil) }
        rows[0].userPhrase = true
        let slots = Ranking.slots(rows, penalized: { $0 == "词0" }) { _ in true }
        XCTAssertEqual(slots.others, [0, 1, 2, 3])
        // The rival leads by 3 after the context but by 2 with none: the
        // context adds only 1, so the learned word stays.
        XCTAssertTrue(Ranking.keepsLearned(0, against: 1, slots: slots, scores: [-10, -7, -20, -20],
                                           blank: [-12, -10, -20, -20]))
        // The context adds 4 for the rival: it gives way.
        XCTAssertFalse(Ranking.keepsLearned(0, against: 1, slots: slots, scores: [-10, -6, -20, -20],
                                            blank: [-10, -10, -20, -20]))
        // Exactly the guard still keeps it.
        XCTAssertTrue(Ranking.keepsLearned(0, against: 1, slots: slots, scores: [-10, -8, -20, -20],
                                           blank: [-10, -10, -20, -20]))
        // A rival outside the slots, or scores that do not fit, keep it.
        XCTAssertTrue(Ranking.keepsLearned(0, against: 9, slots: slots, scores: [0, 9, 0, 0], blank: [0, 0, 0, 0]))
        XCTAssertTrue(Ranking.keepsLearned(0, against: 1, slots: slots, scores: [0, 9], blank: [0, 0]))
    }

    /// A table that fills up starts over without losing the scores the same
    /// key already had, so every key still gets a full list.
    func testBlankScoresSurviveAFullTable() throws {
        var cache = Ranking.BlankScores()
        var asked = 0
        for round in 0..<200 {
            let texts = ["kept"] + (0..<23).map { "\(round)-\($0)" } + ["kept"]
            let scores = try cache.scores(for: texts, generation: 1) { missing in
                asked += missing.count
                return missing.map { Double($0.count) }
            }
            XCTAssertEqual(scores, texts.map { Double($0.count) }, "round \(round)")
            XCTAssertLessThanOrEqual(cache.scores.count, Ranking.BlankScores.limit)
        }
        XCTAssertEqual(asked, 1 + 200 * 23, "a kept score is not computed again")
        // Another model's scores never mix with these.
        XCTAssertEqual(try cache.scores(for: ["kept"], generation: 2) { $0.map { _ in 9 } }, [9])
    }

    /// End to end on the shipped data: 剪纸 learned four times stays first
    /// with no context, gives way to 兼职 after 我得找一份, and stays there
    /// too when the guard is out of reach.
    @MainActor func testLearnedWordGivesWayOnlyToClearContext() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let data = env["VIME_RIME_DATA"], let path = env["M4_MODEL_BUNDLE"] else {
            throw XCTSkip("Requires Rime and model bundles")
        }
        typealias Worker = JapaneseCandidateWorker
        let storage = Worker.LanguageModelStorage.shared
        let model = try ChineseLanguageModel(bundle: XCTUnwrap(Bundle(path: path)))
        _ = try model.scores(context: "", candidates: ["兼职", "剪纸"])
        Worker.modelQueue.sync { storage.useChinese(model) }
        defer { Worker.modelQueue.sync { storage.release() } }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        // Rime keeps the first user directory of the process; a pending
        // reset restarts it in this one, so earlier tests leave nothing here.
        let resets = KeyboardLearningResetRequests(defaults: UserDefaults(suiteName: UUID().uuidString)!)
        resets.request()
        let engine = RimeEngine(data: URL(fileURLWithPath: data), userDirectory: root,
                                resetRequests: resets, permitsLearning: true)
        defer { RimeEngine.closeUserDictionaries() }
        _ = engine.sendAndWait(.setCandidateLimit(64))
        for _ in 0..<4 {
            let candidates = engine.sendAndWait(.setInput("jianzhi")).candidates
            let index = try XCTUnwrap(candidates.firstIndex { $0.text == "剪纸" && $0.coversInput })
            XCTAssertEqual(engine.sendAndWait(.select(index)).commit, "剪纸")
            _ = engine.sendAndWait(.finishLearning)
        }
        _ = engine.sendAndWait(.clear)
        XCTAssertEqual(engine.sendAndWait(.setInput("jianzhi")).candidates.first?.text, "剪纸")
        _ = engine.sendAndWait(.clear)

        let session = ChineseInputSession(engine: engine)
        // Test the guard independently of the interactive 60 ms ranking deadline.
        session.rankingWindow = 2
        session.setChineseLanguageModel(true)
        var left = ""
        session.leftContextProvider = { left }
        func first(after context: String) async throws -> String? {
            left = context
            session.reset(preservingContext: false)
            _ = session.type("jianzhi")
            for _ in 0..<500 {
                if session.candidatesAreCurrent { break }
                try await Task.sleep(for: .milliseconds(5))
            }
            XCTAssertTrue(session.candidatesAreCurrent)
            return session.stripPresentations.first?.text
        }
        let saved = Ranking.learnedGuard
        defer { Ranking.learnedGuard = saved }
        // A cold first round may miss the ranking window and show Rime's order.
        _ = try await first(after: "我得找一份")
        Ranking.learnedGuard = 2
        let empty = try await first(after: "")
        let clear = try await first(after: "我得找一份")
        Ranking.learnedGuard = .infinity
        let guarded = try await first(after: "我得找一份")
        session.reset(preservingContext: false)
        XCTAssertEqual(empty, "剪纸")
        XCTAssertEqual(clear, "兼职")
        XCTAssertEqual(guarded, "剪纸")
    }
}
