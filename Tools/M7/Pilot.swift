import Foundation
import CryptoKit
@testable import VimeCore

@main @MainActor struct Pilot {
    static func main() throws {
        let env = ProcessInfo.processInfo.environment
        let mode = env["M7_MODE"]!
        precondition(["A", "B", "C", "D"].contains(mode))
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let data = URL(fileURLWithPath: env["VIME_RIME_DATA"]!)
        let session = ChineseInputSession(engine: RimeEngine(data: data, userDirectory: root, permitsLearning: false))
        typealias Worker = JapaneseCandidateWorker
        if mode != "A" {
            Worker.LanguageModelStorage.testBundle = Bundle(path: env["M4_MODEL_BUNDLE"]!)!
            if env["M7_COLD"] == nil {
                let version = Worker.modelQueue.sync { Worker.LanguageModelStorage.shared.chineseModel?.modelVersion }
                precondition(version != nil)
            }
        }
        session.updateIntelligence(ranking: .engine, suggestionsEnabled: false)
        session.setChineseLanguageModel(mode != "A")
        if mode == "C" || mode == "D" { session.rankingWindow = 5 }
        let traces = [("nihao","你好"), ("wanan","晚安"), ("ping","瓶"), ("mingtian","明天"),
                      ("xiawu","下午"), ("jintianxiawuchifan","今天下午吃饭")]
        let map = Dictionary(uniqueKeysWithValues: zip("abcdefghijklmnopqrstuvwxyz", "22233344455566677778889999"))
        func now() -> Double { ProcessInfo.processInfo.systemUptime }
        func pump(_ end: Double) {
            while now() < end { CFRunLoopRunInMode(.defaultMode, max(0, end - now()), true) }
        }
        func digest(_ values: [String]) -> String {
            SHA256.hash(data: try! JSONEncoder().encode(values)).prefix(12).map { String(format: "%02x", $0) }.joined()
        }
        let cold = env["M7_COLD"]
        for rep in 0...(cold == nil ? 5 : 2) {
            for (id, pair) in traces.enumerated() {
                if (rep == 0 || cold != nil) && id != 0 { continue }
                for nine in [false, true] {
                    if let cold, nine != (cold == "nine") { continue }
                    session.reset(preservingContext: false)
                    session.setChineseLayout(nine ? .nineKey : .fullPinyin, shuangpin: .flypy)
                    let keys = pair.0.map { String(nine ? map[$0]! : $0) }
                    let target = pair.1
                    for (index, key) in (keys + ["", keys.last!]).enumerated() {
                        let final = index == keys.count - 1 || index == keys.count + 1
                        var first: [String]?, last: [String]?
                        var changes = 0
                        var sources = [String]()
                        var stable = 0.0
                        let warm = cold != nil && Worker.LanguageModelStorage.shared.isReady(for: .chinese)
                        let start = now()
                        func sample() {
                            guard session.candidatesAreCurrent else { return }
                            let list = session.stripPresentations.prefix(5).map { $0.text }
                            if first == nil { first = list }
                            if last != list {
                                if last != nil {
                                    changes += 1
                                    if cold != nil {
                                        let state = Mirror(reflecting: session)
                                        for field in ["wordCorrections", "sentenceCorrection", "generatedCandidates"] {
                                            if let value = state.descendant(field), !Mirror(reflecting: value).children.isEmpty {
                                                sources.append(field)
                                            }
                                        }
                                    }
                                }
                                last = list
                                stable = now() - start
                            }
                        }
                        session.onCandidatesChange = { sample() }
                        let edits = key.isEmpty ? session.backspace() : session.type(key)
                        precondition(edits.isEmpty)
                        sample()
                        pump(start + (final ? 0.4 : (cold != nil && rep == 2 ? (env["M7_LONG"] == nil ? 0.12 : 0.2) : 0.04)))
                        sample()
                        session.onCandidatesChange = nil
                        let ready = session.candidatesAreCurrent
                        let strip = ready ? session.stripPresentations.map { $0.text } : []
                        let pool = ready ? session.probePool : []
                        let scored = ready ? session.probeScored : []
                        let ms = ready ? session.probeFinished.map { ($0 - start) * 1000 } ?? -1 : -1
                        let row: [String: Any] = [
                            "sources":sources, "warm":warm, "rep":rep, "id":id, "layout":nine ? "nine" : "full", "step":index,
                            "label":final, "ready":ready, "changes":changes, "lastMS":stable * 1000,
                            "first":digest(first ?? []), "end":digest(last ?? []), "top":digest(Array(strip.prefix(1))),
                            "raw":digest(pool), "scored":digest(scored), "n":scored.count,
                            "ms":ms, "miss":ready && session.probeMissed, "used":ready && session.probeUsed,
                            "recall":pool.contains(target), "sent":scored.contains(target),
                            "rank":strip.firstIndex(of: target).map { $0 + 1 } ?? 0
                        ]
                        print(String(decoding: try JSONSerialization.data(withJSONObject: row), as: UTF8.self))
                    }
                }
            }
        }
    }
}
