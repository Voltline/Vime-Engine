import XCTest
@testable import VimeCore

/// A lead that mends a slip against a sentence generated from the slipped keys.
final class ChineseMendedLeadTests: XCTestCase {
    private let lexicon = ChinesePinyinLexicon(readings: [
        "什": ["shen"], "么": ["me"], "时": ["shi"], "候": ["hou"], "会": ["hui"], "死": ["si"], "后": ["hou"], "中": ["zhong"], "国": ["guo"],
    ])

    func testSlipsCountsOnlyCharactersTheKeysMisspell() {
        func slips(_ text: String, _ keys: String) -> Int? { PinyinSpellingCorrection.slips(of: text, in: keys, lexicon: lexicon) }
        XCTAssertEqual(slips("时候", "shihou"), 0)
        XCTAssertEqual(slips("时候", "hsihou"), 1)
        XCTAssertEqual(slips("什么时候", "shemmehsihou"), 2)
        XCTAssertEqual(slips("会死后", "hsihou"), 0, "an initial is no slip")
        XCTAssertEqual(slips("中国", "zhg"), 0)
        XCTAssertEqual(slips("什么时候什么时候什么时候", "smshsmshsmsh"), 0, "many initials are still no slip")
        XCTAssertNil(slips("中国", "shihou"))
    }

    func testTheLeadPaysForEachSlip() {
        let cost = ChineseSentenceGeneration.tuning.slipCost
        func overtakes(_ slips: Int, _ generated: Double?, _ lead: Double?) -> Bool {
            ChineseSentenceGeneration.overtakesMended(slips: slips, generated: generated, lead: lead)
        }
        XCTAssertFalse(overtakes(1, -40, -20), "nonsense spelled from the slip")
        XCTAssertFalse(overtakes(1, -20 - cost, -20))
        XCTAssertTrue(overtakes(1, -20 - cost + 0.5, -20))
        XCTAssertTrue(overtakes(2, -20 - cost - 0.5, -20))
        XCTAssertFalse(overtakes(1, nil, -20))
        XCTAssertFalse(overtakes(1, -20, nil), "an unscored lead stays")
    }

    /// End to end on the shipped data and model: after the pause the mended
    /// sentence still leads.
    @MainActor func testAMendedSentenceKeepsTheLeadAfterThePause() async throws {
        guard let path = ProcessInfo.processInfo.environment["VIME_RESOURCES"] else { throw XCTSkip("Requires the app's resources") }
        typealias Worker = JapaneseCandidateWorker
        let storage = Worker.LanguageModelStorage.shared
        let model = try ChineseLanguageModel(bundle: XCTUnwrap(Bundle(path: path)))
        _ = try model.scores(context: "", candidates: ["我的", "我得"])
        Worker.modelQueue.sync { storage.useChinese(model) }
        defer { Worker.modelQueue.sync { storage.release() } }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        // A pending reset restarts a Rime an earlier test left running, in this folder.
        let resets = KeyboardLearningResetRequests(defaults: UserDefaults(suiteName: UUID().uuidString)!)
        resets.request()
        let data = URL(fileURLWithPath: path).appendingPathComponent("RimeData.bundle")
        let engine = RimeEngine(data: data, userDirectory: root, resetRequests: resets)
        defer { RimeEngine.closeUserDictionaries() }
        let session = ChineseInputSession(engine: engine)
        session.rankingWindow = 2
        session.generationWindow = 2
        session.setChineseLanguageModel(true)
        for (typed, wanted) in [("nishenmehsihouhuijia", "你什么时候回家"), ("nishemmeshihouhuijia", "你什么时候回家"),
                                ("nishenmeshihouhuijai", "你什么时候回家"), ("jintainxaiwuyiqiquchifan", "今天下午一起去吃饭")] {
            for letter in typed { _ = session.type(String(letter)) }
            for _ in 0..<1000 where !session.candidatesAreCurrent { try await Task.sleep(for: .milliseconds(2)) }
            try await Task.sleep(for: .milliseconds(700))
            XCTAssertEqual(session.candidatePresentations.first?.text, wanted, typed)
            session.reset()
        }
    }
}
