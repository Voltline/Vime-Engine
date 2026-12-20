import Foundation
import CryptoKit
@testable import VimeCore

// Different from Flow's fixed 60-row menu. Score real, unmodified Rime snapshots.
@main struct MenuFlow {
    static func main() throws {
        typealias Ranking = ChineseCandidateRanking
        let bundle = URL(fileURLWithPath: CommandLine.arguments[1])
        let user = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: user, withIntermediateDirectories: false)
        let engine = RimeEngine(data: bundle, userDirectory: user, permitsLearning: false)
        let source = try String(contentsOfFile: CommandLine.arguments[2], encoding: .utf8)
        let rows = source.split(separator: "\n").map { $0.split(separator: " ").map(String.init) }
        var menus: [(String, String, [RimeCandidate], Ranking.Slots, [Double])] = []
        for row in rows {
            let words = engine.sendAndWait(.setInput(row[0])).candidates
            let slots = Ranking.slots(words) { _ in true }
            let scores = slots.all.map { -Double(($0 * 7) % 9) }
            menus.append((row[0], row[1], words, slots, scores))
        }
        precondition(menus.count == 64)
        print("menus", menus.count, menus.reduce(0) { $0 + $1.3.all.count })
        for mode in ["empty", "positive", "mixed"] {
            let cache = ChinesePersonalRankingCache(directory: nil)
            if mode != "empty" {
                for (keys, context, words, slots, _) in menus {
                    for _ in 0..<5 {
                        if let index = slots.all.last {
                            cache.record(prevText: context, committed: words[index].text, input: keys, exclusionsActive: false)
                        }
                        if mode == "mixed", let index = slots.all.first {
                            cache.recordNegative(prevText: context, input: keys, rejected: words[index].text, exclusionsActive: false)
                        }
                    }
                }
            }
            var trace = [[Int]]()
            var checksum = 0
            for pass in 0...3 {
                let start = ProcessInfo.processInfo.systemUptime
                for _ in 0..<5 {
                    for (keys, context, words, slots, scores) in menus {
                        let personal = Ranking.personal(words, slots: slots, before: context, input: keys, cache: cache)
                        let order = Ranking.order(count: words.count, sentences: Ranking.sentenceRun(words),
                                                  slots: slots, scores: scores, personal: personal)
                        checksum += order.first ?? 0
                        if pass == 0 { trace.append(order) }
                    }
                }
                if pass > 0 { print(mode,(ProcessInfo.processInfo.systemUptime - start) * 1000) }
            }
            print("digest", mode, checksum, SHA256.hash(data: try JSONEncoder().encode(trace)))
        }
    }
}
