import Foundation
@testable import VimeCore

/// Paired probes, deliberately enriched for festival homophones. No text is emitted.
@main struct Temporal {
    @MainActor static func main() throws {
        precondition(CommandLine.arguments[1] == "V7")
        let res = URL(fileURLWithPath: ProcessInfo.processInfo.environment["VIME_RESOURCES"]!)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let defaults = UserDefaults(suiteName: UUID().uuidString)!
        let bundle = Bundle(url: res)!
        typealias Worker = JapaneseCandidateWorker
        let storage = Worker.LanguageModelStorage.shared
        let model = try ChineseLanguageModel(bundle: bundle, preload: true)
        Worker.modelQueue.sync { storage.useChinese(model) }
        let mode = CommandLine.arguments.last!
        let engine = RimeEngine(data: res.appendingPathComponent("RimeData.bundle"), userDirectory: root,
                                resetRequests: .init(defaults: defaults), permitsLearning: mode != "V7")
        let session = ChineseInputSession(engine: engine, exclusions: LearningExclusionList(bundle: bundle),
            exclusionsApply: { true }, blocklist: LearningExclusionList(bundle: bundle, resource: "PredictionBlocklist"),
            userDictionary: ChineseUserDictionaryStore(directory: root, defaults: defaults))
        // Zero-delay follow-ups race the next key and share the model counter.
        // Hold these constant when comparing calls made by ranking itself.
        session.schedulesPauseWork = false
        session.rankingWindow = 2
        session.sentMessageProvider = { nil }
        session.updateIntelligence(ranking: .engine, suggestionsEnabled: false)
        let cases = [
            ("chu", "xi", "盼着", "明天我将准时", "出席"),
            ("fan", "xiang", "在外工作多年终于", "演出获得热烈", "反响"),
            ("qi", "xi", "牛郎织女相会在", "春天的", "气息"),
            ("yuan", "xiao", "今晚煮一碗", "报考高等", "院校"),
            ("dong", "zhi", "今天是二十四节气中的", "按尺寸", "定制"),
            ("bai", "nian", "给爷爷奶奶", "这座老宅已有", "百年"),
            ("li", "qiu", "天气转凉已经", "设计方案", "力求"),
            ("la", "ba", "今天是农历", "汽车鸣响了", "喇叭"),
            ("shang", "yue", "带上茶具到屋顶露台", "本月销量高于", "上月")
        ]
        func wait() {
            let limit = Date().addingTimeInterval(5)
            while !session.candidatesAreCurrent && Date() < limit {
                RunLoop.main.run(until: Date().addingTimeInterval(0.002))
            }
            precondition(session.candidatesAreCurrent)
        }
        func run(_ keys: String, _ prefix: String, _ day: Date, _ enabled: Bool) -> ([String], Int) {
            session.reset(preservingContext: false)
            wait()
            ChineseCandidateRanking.forgetPrefix()
            session.leftContextProvider = { prefix }
            session.temporalPrior = enabled ? .bundled : nil
            session.temporalPriorDateProvider = { day }
            let start = Worker.modelQueue.sync { model.batch.predictions }
            for key in keys {
                _ = session.type(String(key))
                wait()
            }
            let words = session.candidatePresentations.map(\.text)
            precondition(!words.isEmpty)
            return (words, Worker.modelQueue.sync { model.batch.predictions } - start)
        }
        let table = ChineseTemporalPrior.Table.bundledDefault
        if mode != "V7" {
            // Each mode runs in a fresh process with an in-memory cache. The second
            // confirmation activates the bonus, so seed one selection before typing.
            let cache = ChinesePersonalRankingCache.shared
            let expected = mode == "ordinary" ? "出席" : "除夕"
            let context = "盼着"
            cache.record(prevText: context, committed: expected, exclusionsActive: false)
            precondition(cache.bonus(prevText: context, candidate: expected) == 0)
            let peak = Date(timeIntervalSince1970: 1771200000)
            let result = run("chuxi", context, peak, mode != "ordinary")
            precondition(result.0.first == expected)
            if mode == "tap" {
                _ = session.chooseCandidate(session.candidatePresentations[0].selectionToken!)
            } else {
                _ = session.space()
            }
            wait()
            precondition(!session.isComposing)
            let learned = cache.bonus(prevText: context, candidate: expected) > 0
            precondition(learned == (mode == "ordinary"))
            print(mode, learned)
            return
        }
        print("keys,scenario,base_rank,active_rank,list_changed,lead_changed,base_calls,active_calls")
        let digits = Dictionary(uniqueKeysWithValues: zip("abcdefghijklmnopqrstuvwxyz", "22233344455566677778889999"))
        for (first, second, positive, negative, other) in cases {
            let keys = first + second
            let target = ChineseTemporalPrior.targets[keys]!
            let day = table.anchors[table.wordEvents[target]!]!.first { (2192...2556).contains(Int($0)) }!
            let peak = Date(timeIntervalSince1970: Double(18262 + Int(day)) * 86400 + 14400)
            for (scenario, context, date, expected, input) in [
                ("peak", positive, peak, target, keys), ("conflict", negative, peak, other, keys),
                ("empty", "", peak, target, keys), ("outside", positive, peak.addingTimeInterval(30 * 86400), target, keys),
                ("initials", positive, peak, target, String(first.prefix(1) + second.prefix(1))),
                ("mixed", positive, peak, target, first + String(second.prefix(1))),
                ("ninekey", positive, peak, target, String(keys.map { digits[$0]! }))
            ] {
                session.reset(preservingContext: false)
                wait()
                session.setChineseLayout(scenario == "ninekey" ? .nineKey : .fullPinyin)
                wait()
                let (a, calls) = run(input, context, date, false)
                let (b, active) = run(input, context, date, true)
                let row = [(a.firstIndex(of: expected) ?? -1) + 1, (b.firstIndex(of: expected) ?? -1) + 1,
                           a == b ? 0 : 1, a.first == b.first ? 0 : 1, calls, active]
                print(([keys, scenario] + row.map(String.init)).joined(separator: ","))
                fflush(stdout)
                precondition(calls == active && calls > 0)
                if scenario != "peak" && scenario != "conflict" { precondition(a == b) }
            }
        }
    }
}
