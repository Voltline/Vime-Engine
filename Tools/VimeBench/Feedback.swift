import Foundation
@testable import VimeCore

/// Same real menus and scores for all policy arms. Selection behavior is synthetic.
@main struct Feedback {
    typealias Rank = ChineseCandidateRanking
    struct Case {
        let prefix, word: String
        let menu: [RimeCandidate]
        let slots: Rank.Slots
        let scores: [Double]
    }

    static func main() throws {
        let res = URL(fileURLWithPath: ProcessInfo.processInfo.environment["VIME_RESOURCES"]!)
        let bundle = Bundle(url: res)!
        let exclusions = LearningExclusionList(bundle: bundle)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        let engine = RimeEngine(data: res.appendingPathComponent("RimeData.bundle"), userDirectory: root,
                                resetRequests: .init(defaults: UserDefaults(suiteName: UUID().uuidString)!),
                                permitsLearning: false)
        defer { RimeEngine.closeUserDictionaries() }
        let model = try ChineseLanguageModel(bundle: bundle)
        let lines = try String(contentsOfFile: CommandLine.arguments[1], encoding: .utf8)
            .split(separator:"\n").filter { !$0.hasPrefix("#") }
        print("layout,look,policy,day,n,top1,personal_leads,wrong_personal_leads,writes,rescued,displaced")
        for mode in ["full","mixed","initials"] {
            var cases = [Case]()
            for line in lines {
                let f = line.split(separator:" ").map(String.init)
                let syllables = f.dropFirst().dropLast(2)
                let input = syllables.enumerated().map { i,s in
                    mode == "full" || (mode == "mixed" && i == 0) ? s : String(s.prefix(1))
                }.joined()
                let menu = engine.sendAndWait(.setInput(input)).candidates
                _ = engine.sendAndWait(.clear)
                let slots = Rank.slots(menu) {
                    LearningExclusionPolicy.allowsLearning($0, active:true, list:exclusions)
                }
                for prefix in f.suffix(2) {
                    let scores = slots.canReorder ? try model.scores(context:prefix,candidates:slots.all.map { menu[$0].genuine }) : []
                    cases.append(Case(prefix:prefix, word:f[0], menu:menu, slots:slots, scores:scores))
                }
            }
            for look in [25,90] {
                for policy in ["none","all","tap","verified"] {
                    let cache = ChinesePersonalRankingCache(directory:nil)
                    for day in 1...30 {
                        var hits = 0, leads = 0, errors = 0, writes = 0, rescued = 0, displaced = 0
                        for (i,c) in cases.enumerated() {
                            let time = Date(timeIntervalSince1970: Double(1700000000+day*86400))
                            let scores = c.slots.all.reduce(into: [Int:Double]()) { result, ix in
                                result[ix] = cache.bonus(prevText:c.prefix,candidate:c.menu[ix].text,now:time)
                            }
                            let order = Rank.order(count:c.menu.count,sentences:Rank.sentenceRun(c.menu),
                                                   slots:c.slots,scores:c.scores,
                                                   personal:scores)
                            guard let first = order.first else {continue}
                            let correct = c.menu[first].text == c.word
                            let base = Rank.order(count:c.menu.count,sentences:Rank.sentenceRun(c.menu),
                                                  slots:c.slots,scores:c.scores)
                            let original = base.first.map { c.menu[$0].text == c.word } ?? false
                            if correct { hits += 1 }
                            if correct && !original { rescued += 1 }
                            if !correct && original { displaced += 1 }
                            if (scores[first] ?? 0)>0 && c.slots.all.contains(first) && c.slots.canReorder {
                                leads+=1
                                if !correct {errors+=1}
                            }
                            let sees = (i*73+day*31)%100 < look && order.prefix(5).contains { c.menu[$0].text==c.word }
                            if policy=="none" || (policy=="tap" && !sees) || (policy=="verified" && !sees && !correct) {continue}
                            let choice = sees ? c.word : c.menu[first].text
                            cache.record(prevText:c.prefix,committed:choice,now:time,exclusionsActive:true,exclusionList:exclusions)
                            writes+=1
                        }
                        print("\(mode),\(look),\(policy),\(day),\(cases.count),\(hits),\(leads),\(errors),\(writes),\(rescued),\(displaced)")
                    }
                }
            }
        }
    }
}
