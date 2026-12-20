import Foundation
import CryptoKit
@testable import VimeCore

// Compare two binaries with identical resources. Emit counts and a fingerprint, never candidates.
@main struct Flow {
    static func main() async throws {
        let data = URL(fileURLWithPath: CommandLine.arguments[1])
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
        let engine = RimeEngine(data: data, userDirectory: dir, permitsLearning: false)
        _ = engine.sendAndWait(.setInput("cha"))
        var trace = ""
        let words = ["茶","今天","学习","时间","早餐","明天","晚上","出发","好","我","天","水","书","花","图书馆","去","新","天气"]
        let chars = ["a","e","i","o","u","n","g","h"]
        let spellings = ["wo","ni","hao","xue","jin","tian","chi","fan","cha","shui","shu","jian","shi","wan","shang","ming"].flatMap { key in chars.map { key + $0 } }
        for nine in [false,true] {
            let inputs = nine ? (2000..<2128).map(String.init) : spellings
            for pass in 0...4 {
                let start = ProcessInfo.processInfo.systemUptime
                let rows = await withCheckedContinuation { continuation in
                    engine.lookUp(inputs, limit: 8, nineKey: nine, isCancelled: { false }) { continuation.resume(returning: $0) }
                }
                let elapsed = ProcessInfo.processInfo.systemUptime - start
                precondition(rows.map(\.spelling) == inputs && rows.contains { !$0.candidates.isEmpty })
                if pass == 0 { trace += String(reflecting: rows) }
                else { print(nine ? "nine" : "pinyin", elapsed * 1000) }
            }
        }
        for pass in 0...4 {
            var count = 0
            let start = ProcessInfo.processInfo.systemUptime
            for word in words {
                let rows = await withCheckedContinuation { continuation in
                    engine.textContinuations(of: word, limit: 16) { continuation.resume(returning: $0) }
                }
                count += rows.count
                if pass == 0 { trace += String(reflecting: rows) }
            }
            precondition(count > 0)
            if pass > 0 { print("continuations", (ProcessInfo.processInfo.systemUptime - start) * 1000, count) }
        }
        typealias Ranking = ChineseCandidateRanking
        let cache = ChinesePersonalRankingCache(directory: nil)
        let context = "今天下午一起去"
        for _ in 0..<5 {
            cache.record(prevText: context, committed: "图书馆", exclusionsActive: false)
            cache.recordNegative(prevText: context, input: "tushuguan", rejected: "图书馆", exclusionsActive: false)
        }
        let candidates = (0..<60).map { RimeCandidate(text: $0 < words.count ? words[$0] : "茶叶\($0)", comment: nil, sentence: $0 < 12) }
        let run = Ranking.sentenceRun(candidates)
        let slots = Ranking.slots(candidates) { _ in true }
        let scores = slots.all.map { -Double($0 % 3) }
        for pass in 0...4 {
            var total = 0
            let start = ProcessInfo.processInfo.systemUptime
            for _ in 0..<1000 {
                let order = Ranking.order(count: 60, sentences: run, slots: slots, scores: scores)
                total += order[0]
            }
            let mid = ProcessInfo.processInfo.systemUptime
            var sum = 0.0
            for _ in 0..<200 {
                let values = Ranking.personal(candidates, slots: slots, before: context, input: "tushuguan", cache: cache)
                sum += values.values.reduce(0,+)
            }
            let end = ProcessInfo.processInfo.systemUptime
            if pass > 0 {
                print("rank", (mid - start) * 1000, total)
                print("personal", (end - mid) * 1000, sum)
            }
        }
        print("digest", SHA256.hash(data: Data(trace.utf8)))
    }
}
