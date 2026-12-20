import Foundation
import CryptoKit
@testable import VimeCore

// The timed endpoint is the first current candidate strip, not the last late refinement.
@main @MainActor struct Latency {
    static func main() throws {
        let args = CommandLine.arguments
        let root = URL(fileURLWithPath: args[1])
        let mode = args[2]
        let paced = mode == "paced"
        let user = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: user, withIntermediateDirectories: false)
        let engine = RimeEngine(data: root.appendingPathComponent("RimeData.bundle"), userDirectory: user, permitsLearning: false)
        let session = ChineseInputSession(engine: engine)
        typealias Worker = JapaneseCandidateWorker
        if mode != "off" {
            Worker.LanguageModelStorage.testBundle = Bundle(url: root)!
            precondition(Worker.modelQueue.sync { Worker.LanguageModelStorage.shared.chineseModel != nil })
        }
        session.updateIntelligence(ranking: .engine, suggestionsEnabled: false)
        session.setChineseLanguageModel(mode != "off")
        let letters = Dictionary(uniqueKeysWithValues: zip("abcdefghijklmnopqrstuvwxyz", "22233344455566677778889999"))
        let traces = [
            ("nihao","你好"), ("jintian","今天"), ("xuexioa","学校"),
            ("jtxw","今天下午"), ("mingtianqu","明天去"), ("wanshangchifan","晚上吃饭"),
            ("jintianxiawuqugongyuan","今天下午去公园"), ("womenyiququtushuguan","我们一起去图书馆"),
            ("tianqu","天气"), ("woxiang","我想"), ("meitian","每天"), ("xiawuhesha","下午喝啥"),
            ("mingtianwanshangyiyiqichifan","明天晚上一起吃饭"),
            ("zhoumowomenyiququguangchaoshi","周末我们一起去逛超市"),
            ("chifanle","吃饭了"), ("jintianxiawuwomenyiququtushuguankanba","今天下午我们一起去图书馆看吧")
        ]
        func now() -> Double { ProcessInfo.processInfo.systemUptime }
        func waitCurrent() {
            let end = now() + 3
            while !session.candidatesAreCurrent && now() < end { CFRunLoopRunInMode(.defaultMode, 0.005, true) }
            precondition(session.candidatesAreCurrent)
        }
        func pump(_ until: Double) {
            while now() < until { CFRunLoopRunInMode(.defaultMode, max(0, until - now()), true) }
        }
        func digest(_ words: [String]) -> String {
            SHA256.hash(data: try! JSONEncoder().encode(words)).prefix(12).map { String(format:"%02x", $0) }.joined()
        }
        var indices = Array(traces.indices)
        if paced { indices = [0,2,3,5,6,8,9,11] }
        let shift = Int(args[3])! % indices.count
        let order = Array(indices[shift...]) + Array(indices[..<shift])
        let layouts = shift % 2 == 0 ? [false,true] : [true,false]
        for id in [-1] + order {
            for nine in layouts {
                let (input, goal) = traces[max(0,id)]
                session.reset(preservingContext: false)
                session.setChineseLayout(nine ? .nineKey : .fullPinyin)
                session.leftContextProvider = { "我们" }
                waitCurrent()
                let keys = input.map { String(nine ? letters[$0]! : $0) }
                let deletes = min(5, keys.count - 1)
                let events = paced ? keys : keys + Array(repeating: "", count: deletes) + Array(keys.suffix(deletes))
                var expected = ""
                for (i, key) in events.enumerated() {
                    if key.isEmpty { expected.removeLast() } else { expected += key }
                    var ready: Double?
                    var previous: String?
                    var changes = 0
                    let final = i == events.count - 1
                    func sample() {
                        guard session.candidatesAreCurrent else { return }
                        if ready == nil { ready = now() }
                        if paced && final, let lead = session.stripPresentations.first?.text {
                            if let previous, previous != lead { changes += 1 }
                            previous = lead
                        }
                    }
                    session.onCandidatesChange = { sample() }
                    let start = now()
                    let edits = key.isEmpty ? session.backspace() : session.type(key)
                    let sync = now() - start
                    precondition(edits.isEmpty)
                    sample()
                    waitCurrent()
                    sample()
                    let first = ready! - start
                    if paced { pump(start + (final ? 0.65 : 0.045)); sample() }
                    session.onCandidatesChange = nil
                    precondition(session.raw == expected)
                    if id < 0 { continue }
                    let texts = session.stripPresentations.map(\.text)
                    let rank = texts.firstIndex(of: goal).map { $0 + 1 } ?? 0
                    print(id, nine ? "nine" : "full", i, key.isEmpty ? "delete" : "type",
                          sync * 1000, first * 1000, digest(Array(texts.prefix(5))), digest(texts),
                          final ? 1 : 0, rank, changes, session.hasPendingGeneration ? 1 : 0,
                          session.hasGeneratedCandidate ? 1 : 0, session.stripPresentations.first?.source == .typoCorrection ? 1 : 0)
                }
            }
        }
    }
}
