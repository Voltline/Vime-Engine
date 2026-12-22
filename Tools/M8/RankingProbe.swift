import Foundation
@testable import VimeCore

@main struct RankingProbe {
    typealias Cache = ChinesePersonalRankingCache
    typealias Rank = ChineseCandidateRanking

    struct Row {
        let keys, context, target: String
        let menu: [RimeCandidate]
        let slots: Rank.Slots
        let scores: [Double]
        func order(_ cache: Cache?) -> [String] {
            let personal = cache.map { Rank.personal(menu, slots: slots, before: context, input: keys, cache: $0) } ?? [:]
            return Rank.order(count: menu.count, sentences: Rank.sentenceRun(menu), slots: slots,
                              scores: scores, personal: personal).map { menu[$0].text }
        }
    }

    static func fill(_ cache: Cache, pairs: [(String, String)], seed: UInt64) {
        var state = seed
        func draw(_ limit: Int) -> Int {
            state = state &* 6364136223846793005 &+ 1
            return Int((state >> 32) % UInt64(limit))
        }
        let start = Date().addingTimeInterval(-30 * 86400)
        let digits = Array("零一二三四五六七八九十百千万两亿")
        for i in 0..<32000 {
            let at = start.addingTimeInterval(Double(i) * 81)
            let pair: (String, String)
            if !pairs.isEmpty && draw(100) < 4 {
                pair = pairs[draw(pairs.count)]
            } else {
                let n = draw(100) < 70 ? i + 5000 : draw(1500)
                pair = (String([digits[n >> 12], digits[(n >> 8) & 15]]),
                        String([digits[(n >> 4) & 15], digits[n & 15]]))
            }
            cache.record(prevText: pair.0, committed: pair.1, now: at, exclusionsActive: false)
            if (i + 1) % 8000 == 0 { cache.flushSynchronously() }
        }
    }

    static func main() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        if let mode = Cache.Capacity(rawValue: CommandLine.arguments[1]) {
            func open() -> Cache { Cache(directory: root, parameters: .init(capacity: mode)) }
            let cache = open()
            fill(cache, pairs: [], seed: 17)
            let reload = open()
            precondition(cache.entryCount == reload.entryCount)
            print(mode.rawValue, reload.entryCount, reload.trialCount)
            return
        }
        let resources = URL(fileURLWithPath: CommandLine.arguments[1])
        let engine = RimeEngine(data: resources.appendingPathComponent("RimeData.bundle"), userDirectory: root,
                                resetRequests: .init(defaults: UserDefaults(suiteName: UUID().uuidString)!),
                                permitsLearning: false)
        defer { RimeEngine.closeUserDictionaries() }
        let model = try ChineseLanguageModel(bundle: Bundle(url: resources)!)
        if CommandLine.arguments.count == 3, let mode = Cache.Capacity(rawValue: CommandLine.arguments[2]) {
            _ = try model.scores(context: "今天", candidates: ["早餐", "出门"])
            _ = engine.sendAndWait(.setInput("zaocan"))
            _ = engine.sendAndWait(.clear)
            let cache = Cache(directory: root, parameters: .init(capacity: mode))
            let lines = try String(contentsOfFile: "Tools/M8/holdout.tsv", encoding: .utf8).split(separator: "\n")
            let words = lines.map { $0.split(separator: " ").map(String.init) }
            fill(cache, pairs: words.map { ("今天", $0[0]) }, seed: 17)
            var count = 0
            for parts in words {
                let keys = parts.dropFirst().joined()
                let menu = engine.sendAndWait(.setInput(keys)).candidates
                let slots = Rank.slots(menu, allows: { _ in true })
                let scores = slots.canReorder ? try model.scores(context: "今天", candidates: slots.all.map { menu[$0].genuine }) : []
                let row = Row(keys: keys, context: "今天", target: parts[0], menu: menu, slots: slots, scores: scores)
                if row.order(cache).first == row.target { count += 1 }
                _ = engine.sendAndWait(.clear)
            }
            print("combined", mode.rawValue, count)
            return
        }
        var rows = [Row]()
        let contexts = ["今天", "明天", "刚才", "我想", "记得", "周末"]
        for line in try String(contentsOfFile: "Tools/M8/holdout.tsv", encoding: .utf8).split(separator: "\n") {
            let parts = line.split(separator: " ").map(String.init)
            let units = parts.dropFirst()
            let full = units.joined()
            var swap = Array(full)
            var j = swap.count / 2
            while swap[j] == swap[j + 1] { j += 1 }
            swap.swapAt(j, j + 1)
            let mixed = units.enumerated().map { $0.offset.isMultiple(of: 2) ? $0.element : String($0.element.prefix(1)) }.joined()
            for keys in [full, mixed, String(units.compactMap(\.first)), String(full.prefix(j) + full.dropFirst(j + 1)), String(swap)] {
                let menu = engine.sendAndWait(.setInput(keys)).candidates
                _ = engine.sendAndWait(.clear)
                let slots = Rank.slots(menu, allows: { _ in true })
                for ctx in contexts {
                    let scores = slots.canReorder ? try model.scores(context: ctx, candidates: slots.all.map { menu[$0].genuine }) : []
                    rows.append(Row(keys: keys, context: ctx, target: parts[0], menu: menu, slots: slots, scores: scores))
                }
            }
        }
        let base = rows.map { $0.order(nil) }
        let ids = rows.indices.filter { $0 % (contexts.count * 5) < contexts.count }
        print("rows", rows.count, "eligible", rows.filter { $0.slots.canReorder }.count,
              "top1", rows.indices.filter { base[$0].first == rows[$0].target }.count,
              "top5", rows.indices.filter { base[$0].prefix(5).contains(rows[$0].target) }.count)
        for kind in ["repeat", "stale", "challenger", "unrelated"] {
            let pairs = ids.compactMap { i -> (String, String)? in
                let row = rows[i]
                if kind == "challenger" {
                    guard let second = base[i].dropFirst().first, row.slots.all.contains(where: { row.menu[$0].text == second }) else { return nil }
                    return (row.context, second)
                }
                if kind == "stale" {
                    guard let other = base[i].first(where: { text in
                        text != row.target && row.slots.all.contains { row.menu[$0].text == text }
                    }) else { return nil }
                    return (row.context, other)
                }
                return (kind == "repeat" ? row.context : "早上", row.target)
            }
            for mode in [Cache.Capacity.standard, .double, .probation] {
                for seed in [17, 59, 113] {
                    let cache = Cache(directory: nil, parameters: .init(capacity: mode))
                    fill(cache, pairs: pairs, seed: UInt64(seed))
                    var changed = 0, won = 0, lost = 0, top5 = 0, displaced = 0, atRisk = 0
                    for i in rows.indices {
                        let row = rows[i], order = row.order(cache)
                        if kind == "challenger" && ids.contains(i) && base[i].first == row.target {
                            atRisk += 1
                            if order.first != row.target { displaced += 1 }
                        }
                        if order.first != base[i].first {
                            changed += 1
                            if order.first == row.target { won += 1 }
                            if base[i].first == row.target { lost += 1 }
                        }
                        if order.prefix(5).contains(row.target) { top5 += 1 }
                    }
                    print(kind, pairs.count, mode.rawValue, seed, changed, won, lost, top5, displaced, atRisk)
                }
            }
        }
    }
}
