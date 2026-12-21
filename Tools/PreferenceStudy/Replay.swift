import Foundation
@testable import VimeCore

@main struct Replay {
    typealias Rank = ChineseCandidateRanking

    static func main() throws {
        let resources = URL(fileURLWithPath: CommandLine.arguments[1])
        let side = Int(CommandLine.arguments[2])!
        let bundle = Bundle(url: resources)!
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        let engine = RimeEngine(data: resources.appendingPathComponent("RimeData.bundle"), userDirectory: root,
            resetRequests: .init(defaults: UserDefaults(suiteName: UUID().uuidString)!), permitsLearning: true)
        defer { RimeEngine.closeUserDictionaries() }
        let model = try ChineseLanguageModel(bundle: bundle)
        let list = LearningExclusionList(bundle: bundle)
        func allows(_ text: String) -> Bool {
            LearningExclusionPolicy.allowsLearning(text, active: true, list: list)
        }
        _ = engine.sendAndWait(.setCandidateLimit(64))
        let study = CommandLine.arguments.count > 3
        let fresh = study && CommandLine.arguments[3] == "fresh"
        let path = fresh ? "fresh.txt" : "pairs.txt"
        let data = try String(contentsOfFile: "Tools/PreferenceStudy/" + path, encoding: .utf8)
        for (readingIndex, line) in data.split(separator: "\n").enumerated() {
            let p = line.split(separator: " ").map(String.init)
            let keys = p[0], word = p[1+2*side], other = p[3-2*side]
            let same = p[2+2*side], different = p[4-2*side]
            let first = engine.sendAndWait(.setInput(keys)).candidates
            guard let index = first.firstIndex(where: { $0.text == word && $0.coversInput }),
                  allows(word), allows(other) else {
                print("skip", keys, side)
                _ = engine.sendAndWait(.clear)
                continue
            }
            var snapshots = [[RimeCandidate]]()
            for i in 0..<4 {
                let candidates = i == 0 ? first : engine.sendAndWait(.setInput(keys)).candidates
                snapshots.append(candidates)
                let j = i == 0 ? index : candidates.firstIndex {
                    $0.text == word && $0.coversInput
                }!
                precondition(engine.sendAndWait(.select(j)).commit == word)
                _ = engine.sendAndWait(.finishLearning)
            }
            snapshots.append(engine.sendAndWait(.setInput(keys)).candidates)
            _ = engine.sendAndWait(.clear)
            let local = ["我给这个相册取名为", "上次给相册取名为", "记得把相册取名为", "想给相册取名为"]
            let global = ["我的昵称是", "快递备注写", "文件夹命名为", "下次搜索关键词"]
            let validation = readingIndex >= 31
            var tests = validation
                ? [same, different, "这个新相册取名为", "我想把群名改成", "照片合集的标题是"]
                : [same, different, "给旅行相册取名为", "这本书的标签叫", "新建相册时我会填"]
            if fresh {
                tests = [same, different, "昨天给相册取名为", "我用的游戏名叫", "这组照片的名字叫"]
            }
            var blanks = [Double]()
            for (profile, history) in [local, global].enumerated() {
                var previous = [[String: Double]]()
                let folder = root.appendingPathComponent(UUID().uuidString)
                let cache = ChinesePersonalRankingCache(directory: folder)
                for (step, before) in (history + tests + [""]).enumerated() {
                    let menu = snapshots[min(step, history.count)]
                    let locked = Rank.slots(menu, allows: allows)
                    let open = Rank.slots(menu, penalized: { _ in true }, allows: allows)
                    let run = Rank.sentenceRun(menu)
                    let area = open.all.map { menu[$0].genuine }
                    let learned = menu.first?.userPhrase == true && menu.first?.text == word
                    let regular = area.contains(other)
                    if step == history.count {
                        // Extra inference for the paired reference only.
                        blanks = try model.scores(context: "", candidates: area)
                    }
                    let scores = try model.scores(context: before, candidates: area)
                    precondition(scores.count == area.count && scores.allSatisfy { $0.isFinite })
                    func top(_ slots: Rank.Slots, _ values: [Double]) -> String {
                        guard slots.canReorder else { return menu[0].text }
                        let personal = Rank.personal(menu, slots: slots, before: before, input: keys, cache: cache)
                        let order = Rank.order(count: menu.count, sentences: run, slots: slots, scores: values, personal: personal)
                        return menu[order[0]].text
                    }
                    func code(_ text: String) -> Int { text == word ? 0 : text == other ? 1 : 2 }
                    let base = locked.canReorder ? try model.scores(context: before,
                        candidates: locked.all.map { menu[$0].genuine }) : []
                    let winner = top(open, scores)
                    let gap: Double
                    if let i = area.firstIndex(of: word), let j = area.firstIndex(of: winner) {
                        gap = step < history.count ? 0 : (scores[j] - scores[i]) - (blanks[j] - blanks[i])
                    } else { gap = 0 }
                    if study {
                        // Both probes consume only the existing contextual scores.
                        var fixed = 0, adaptive = 0, observations = 0
                        if let i = area.firstIndex(of: word) {
                            let differences = Dictionary(uniqueKeysWithValues:
                                area.indices.map { (area[$0], scores[$0] - scores[i]) })
                            if step < history.count {
                                previous.append(differences)
                            } else if learned, !before.isEmpty, winner != word, let delta = differences[winner] {
                                let prior = previous.compactMap { $0[winner] }
                                observations = prior.count
                                if delta > 4 { fixed = code(winner) }
                                if prior.count >= 2, let high = prior.max(), delta > high + 2 {
                                    adaptive = code(winner)
                                }
                            }
                        }
                        if step >= history.count {
                            let status = code(top(locked, base))
                            let calibrated = learned && !before.isEmpty && gap > 2 ? code(winner) : status
                            print("trial", keys, side, profile, step, status, code(winner), calibrated,
                                  learned ? fixed : status, learned ? adaptive : status, observations,
                                  learned ? 1 : 0, regular ? 1 : 0)
                        }
                    } else {
                        print("row", keys, side, learned ? 1 : 0, regular ? 1 : 0, profile, step,
                          code(top(locked, base)), code(winner), gap, validation ? 1 : 0, before.isEmpty ? "-" : before)
                    }
                    if step < history.count {
                        cache.record(prevText: before, committed: word, exclusionsActive: false)
                    }
                }
            }
        }
    }
}
