import XCTest
@testable import VimeCore

final class ChineseMixedEnglishCaseTests: XCTestCase {
    private typealias Mixed = ChineseMixedInput

    private func options(_ splits: [[Mixed.Segment]], _ written: [String: String]) -> [Mixed.Option] {
        Mixed.options(splits, converted: [("wode", [RimeCandidate(text: "我的", comment: nil)])], written: written)
    }

    func testAWordBesidePinyinIsShownAsTheDictionaryWritesIt() {
        let found = options([[.pinyin("wode"), .raw("iphone")]], ["iphone": "iPhone"])
        XCTAssertEqual(found.map(\.text), ["我的iPhone"])
        XCTAssertEqual(found.map(\.genuine), ["我的iphone"], "the model weighs the letters typed")
    }

    func testOtherWordsStayAsTyped() {
        XCTAssertEqual(options([[.pinyin("wode"), .raw("vime")]], ["vime": "vime"]).map(\.text), ["我的vime"])
        XCTAssertEqual(options([[.pinyin("wode"), .raw("iphones")]], ["iphones": "iPhone's"]).map(\.text), ["我的iphones"],
                       "only the case changes")
        XCTAssertEqual(options([[.pinyin("wode"), .raw("IPhone")]], ["iphone": "iPhone"]).map(\.text), ["我的IPhone"],
                       "a typed capital is meant")
        XCTAssertEqual(options([[.raw("iphone")]], ["iphone": "iPhone"]).map(\.text), ["iphone"])
    }

    func testOnlyLowercaseWordsBesidePinyinAreLookedUp() {
        XCTAssertEqual(Mixed.words(for: [[.pinyin("wode"), .raw("iphone")], [.pinyin("wo"), .raw("iphone"), .pinyin("de"), .raw("Mac")],
                                         [.raw("github")], [.pinyin("wode"), .raw("g")]]), ["iphone"])
    }

    /// End to end on the shipped data and model.
    @MainActor func testTypingAWordInASentence() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let data = env["VIME_RIME_DATA"], let path = env["M4_MODEL_BUNDLE"] else {
            throw XCTSkip("Requires Rime and model bundles")
        }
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
        let engine = RimeEngine(data: URL(fileURLWithPath: data), userDirectory: root, resetRequests: resets)
        defer { RimeEngine.closeUserDictionaries() }
        let session = ChineseInputSession(engine: engine)
        session.rankingWindow = 2
        session.setChineseLanguageModel(true)
        for (typed, wanted) in [("wodeiphone", "我的iPhone"), ("wodeiphonehenhaoyong", "我的iPhone很好用"),
                                ("womenzaigithubshangtijiao", "我们在GitHub上提交"), ("woyongpythonkaifa", "我用Python开发"),
                                ("jinxingvimedexiugai", "进行vime的修改"), ("woxiangmaiPhone", "我想买Phone")] {
            for letter in typed { _ = session.type(String(letter)) }
            for _ in 0..<600 {
                if session.candidatesAreCurrent, session.candidatePresentations.contains(where: { $0.text == wanted }) { break }
                try await Task.sleep(for: .milliseconds(5))
            }
            let shown = session.candidatePresentations.prefix(6).map(\.text)
            let chosen = session.candidatePresentations.first { $0.text == wanted }
            XCTAssertNotNil(chosen, "\(typed): \(shown)")
            if let token = chosen?.selectionToken { XCTAssertEqual(session.chooseCandidate(token).last, .insert(wanted)) }
            session.reset()
        }
    }
}
