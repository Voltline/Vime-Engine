import Foundation
import CryptoKit
@testable import VimeCore

@main @MainActor struct ContextReplay {
    static func main() throws {
        let env = ProcessInfo.processInfo.environment
        let mode = env["M7_MODE"]!
        precondition(["A", "B", "C", "D", "E"].contains(mode))
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let data = URL(fileURLWithPath: env["VIME_RIME_DATA"]!)
        let session = ChineseInputSession(engine: RimeEngine(data: data, userDirectory: root, permitsLearning: false))
        typealias Worker = JapaneseCandidateWorker
        if mode != "A" {
            Worker.LanguageModelStorage.testBundle = Bundle(path: env["M4_MODEL_BUNDLE"]!)!
            let version = Worker.modelQueue.sync { Worker.LanguageModelStorage.shared.chineseModel?.modelVersion }
            precondition(version != nil)
        }
        session.updateIntelligence(ranking: .engine, suggestionsEnabled: false)
        session.setChineseLanguageModel(mode != "A")
        if ["C", "D", "E"].contains(mode) { session.rankingWindow = 5 }
        let map = Dictionary(uniqueKeysWithValues: zip("abcdefghijklmnopqrstuvwxyz", "22233344455566677778889999"))
        let lines = try String(contentsOfFile: CommandLine.arguments[1], encoding: .utf8).split(separator: "\n")
        func now() -> Double { ProcessInfo.processInfo.systemUptime }
        for id in -1..<lines.count {
            let line = id < 0 ? "nihao 早上 你好" : lines[id]
            let fields = line.split(separator: " ").map(String.init)
            precondition(fields.count == 3)
            let target = fields[2]
            let digits = String(fields[0].map { map[$0]! })
            for nine in [false, true] {
                for left in ["", CommandLine.arguments.count > 2 ? CommandLine.arguments[2] : fields[1]] {
                    session.reset(preservingContext: false)
                    session.leftContextProvider = { left }
                    session.setChineseLayout(nine ? .nineKey : .fullPinyin, shuangpin: .flypy)
                    let deadline = now() + 2
                    let edits = session.type(nine ? digits : fields[0])
                    precondition(edits.isEmpty)
                    while !session.candidatesAreCurrent && now() < deadline {
                        CFRunLoopRunInMode(.defaultMode, 0.005, true)
                    }
                    precondition(session.candidatesAreCurrent && !session.probeMissed)
                    if id < 0 { continue }
                    if !session.probeScored.isEmpty && !session.probeUsed {
                        print("missing", id, nine, left.isEmpty)
                        exit(1)
                    }
                    let strip = session.stripPresentations.map { $0.text }
                    let pool = session.probePool
                    precondition(!pool.isEmpty && !strip.isEmpty)
                    let hash = SHA256.hash(data: try JSONEncoder().encode(pool)).prefix(12).map { String(format: "%02x", $0) }.joined()
                    let row: [String: Any] = [
                        "ms":(now() - (deadline - 2)) * 1000, "id":id, "layout":nine ? "nine" : "full", "context":!left.isEmpty,
                        "holdout":Int(digits)! % 3 == 0, "pool":hash,
                        "raw":pool.firstIndex(of: target).map { $0 + 1 } ?? 0,
                        "sent":session.probeScored.contains(target), "count":session.probeScored.count,
                        "rank":strip.firstIndex(of: target).map { $0 + 1 } ?? 0
                    ]
                    print(String(decoding: try JSONSerialization.data(withJSONObject: row), as: UTF8.self))
                }
            }
        }
    }
}
