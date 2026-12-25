import XCTest
@testable import VimeCore

/// Words Rime's correction rules spell, against the words mixed keys spell.
final class ChineseRuleSpellingTests: XCTestCase {
    private func word(_ text: String, correction: Bool = false) -> RimeCandidate {
        RimeCandidate(text: text, comment: nil, correction: correction)
    }

    func testOnlyRuleSpellingsOfMixedKeysPay() {
        let words = [word("那么"), word("呢", correction: true), word("你们"), word("内", correction: true)]
        let cost = ChineseCandidateRanking.ruleSpellingCost
        XCTAssertEqual(ChineseCandidateRanking.ruleSpellingCosts(words, typed: "nme"), [1: cost, 3: cost])
        XCTAssertEqual(ChineseCandidateRanking.ruleSpellingCosts(words, typed: "neme"), [:], "full syllables")
        XCTAssertEqual(ChineseCandidateRanking.ruleSpellingCosts([word("那么")], typed: "nme"), [:])
    }

    func testARuleSpellingNeedsClearEvidence() {
        let words = [word("那么"), word("呢", correction: true)]
        let slots = ChineseCandidateRanking.slots(words) { _ in true }
        func lead(_ typed: String, _ scores: [Double]) -> Int? {
            let costs = ChineseCandidateRanking.ruleSpellingCosts(words, typed: typed).mapValues { -$0 }
            return ChineseCandidateRanking.order(count: 2, sentences: 0..<0, slots: slots, scores: scores, personal: costs).first
        }
        XCTAssertEqual(lead("nme", [-9, -4]), 0)
        XCTAssertEqual(lead("neme", [-9, -4]), 1)
        XCTAssertEqual(lead("nme", [-20, -4]), 1, "a clear slip is still mended")
    }

    /// End to end on the shipped data and model.
    @MainActor func testMixedKeysKeepTheWordTheySpell() async throws {
        guard let path = ProcessInfo.processInfo.environment["VIME_RESOURCES"] else { throw XCTSkip("Requires the app's resources") }
        typealias Worker = JapaneseCandidateWorker
        let storage = Worker.LanguageModelStorage.shared
        let model = try ChineseLanguageModel(bundle: XCTUnwrap(Bundle(path: path)))
        _ = try model.scores(context: "", candidates: ["那么", "呢"])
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
        session.setChineseLanguageModel(true)
        var left = ""
        session.leftContextProvider = { left }
        for (context, typed, wanted) in Self.mixed {
            left = context
            for letter in typed { _ = session.type(String(letter)) }
            for _ in 0..<1000 where !session.candidatesAreCurrent { try await Task.sleep(for: .milliseconds(2)) }
            try await Task.sleep(for: .milliseconds(400))
            XCTAssertEqual(session.candidatePresentations.first?.text, wanted, typed)
            session.reset()
        }
    }

    /// Each led with one character (呢, 是, 当, 在) before rule spellings paid.
    private static let mixed = [("今天", "nme", "那么"), ("今天", "sji", "手机"),
                                ("今天", "dfang", "地方"), ("今天", "xzai", "现在")]
}
