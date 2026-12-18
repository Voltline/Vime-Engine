import Foundation
@testable import VimeCore

@main @MainActor struct Start {
    static func main() throws {
        let env = ProcessInfo.processInfo.environment
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let data = URL(fileURLWithPath: env["VIME_RIME_DATA"]!)
        let session = ChineseInputSession(engine: RimeEngine(data: data, userDirectory: root, permitsLearning: false))
        typealias Worker = JapaneseCandidateWorker
        Worker.LanguageModelStorage.testBundle = Bundle(path: env["M4_MODEL_BUNDLE"]!)!
        session.updateIntelligence(ranking: .engine, suggestionsEnabled: false)
        session.setChineseLanguageModel(true)
        let storage = Worker.LanguageModelStorage.shared
        let strategy = env["START"]!
        let nine = env["LAYOUT"] == "nine"
        func now() -> Double { ProcessInfo.processInfo.systemUptime }
        func pump(_ end: Double) {
            while now() < end { CFRunLoopRunInMode(.defaultMode, max(0, end - now()), true) }
        }
        session.setChineseLayout(nine ? .nineKey : .fullPinyin, shuangpin: .flypy)
        session.reset(preservingContext: false)
        session.prepareForInput()
        let start = now()
        if strategy != "lazy" { ChineseCandidateRanking.warmUp() }
        if strategy == "batch" {
            Worker.modelQueue.async {
                guard let model = storage.chineseModel else { fatalError("missing model") }
                do { _ = try model.scores(context: "", candidates: ["你","好"]) }
                catch { fatalError("warm-up failed") }
            }
        }
        pump(start + 0.15)
        let idle = VimeLanguageModel.footprintMB()
        let readyAtStart = storage.isReady(for: .chinese)
        var rows = [[String:Any]]()
        for (index, key) in (nine ? "64426" : "nihao").enumerated() {
            var first: Double?
            let t = now()
            func sample() {
                if first == nil && session.candidatesAreCurrent && !session.stripPresentations.isEmpty {
                    first = (now() - t) * 1000
                }
            }
            session.onCandidatesChange = { sample() }
            let edits = session.type(String(key))
            precondition(edits.isEmpty)
            sample()
            pump(t + (index == 4 ? 0.4 : 0.04))
            sample()
            session.onCandidatesChange = nil
            let ready = session.candidatesAreCurrent
            rows.append(["step":index, "ready":ready, "first":first ?? -1, "used":ready && session.probeUsed,
                         "correct":ready && session.stripPresentations.first?.text == "你好"])
        }
        precondition(storage.isReady(for: .chinese))
        let result: [String:Any] = ["strategy":strategy,"nine":nine,"idle":idle,"warm":readyAtStart,"rows":rows]
        print(String(decoding: try JSONSerialization.data(withJSONObject: result), as: UTF8.self))
    }
}
