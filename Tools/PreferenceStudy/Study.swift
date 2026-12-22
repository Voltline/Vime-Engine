import Foundation
@testable import VimeCore

/// Context study on Codex's frozen menus (Replay.swift): the same learning
/// loop and scenarios, with raw scores printed as JSON lines so that every
/// policy is decided offline in study.py from one replay.
///
/// Arguments: resources side split(old|fresh) [natural.tsv]
/// With natural.tsv (natural.py output) only kind=natural rows are printed:
/// each natural context of either word, on the frozen menu of both
/// history profiles, with the current sentence as context.
/// Rows:
///   kind=menu   one frozen-menu scenario step (history steps 0..3 included)
///   kind=cross  a cross-sentence test on the frozen menu (local history)
///   kind=plain  the same cross-sentence test before any learning
@main struct Study {
    typealias Rank = ChineseCandidateRanking

    static func main() throws {
        let resources = URL(fileURLWithPath: CommandLine.arguments[1])
        let side = Int(CommandLine.arguments[2])!
        let fresh = CommandLine.arguments[3] == "fresh"
        let bundle = Bundle(url: resources)!
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let engine = RimeEngine(data: resources.appendingPathComponent("RimeData.bundle"), userDirectory: root,
            resetRequests: .init(defaults: UserDefaults(suiteName: UUID().uuidString)!), permitsLearning: true)
        defer { RimeEngine.closeUserDictionaries() }
        let model = try ChineseLanguageModel(bundle: bundle)
        let list = LearningExclusionList(bundle: bundle)
        func allows(_ text: String) -> Bool {
            LearningExclusionPolicy.allowsLearning(text, active: true, list: list)
        }
        _ = engine.sendAndWait(.setCandidateLimit(64))
        let dir = "Tools/PreferenceStudy/"
        let data = try String(contentsOfFile: dir + (fresh ? "fresh.txt" : "pairs.txt"), encoding: .utf8)
        var natural: [String: [(word: String, left: String, id: String)]]? = nil
        if CommandLine.arguments.count > 4 {
            natural = [:]
            for line in try String(contentsOfFile: CommandLine.arguments[4], encoding: .utf8).split(separator: "\n") {
                let f = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
                natural![f[0], default: []].append((f[1], f[2], f[3]))
            }
        }
        var topics: [String: [String: String]] = [:]
        for line in try String(contentsOfFile: dir + "cross.txt", encoding: .utf8).split(separator: "\n") {
            let f = line.split(separator: "\t").map(String.init)
            topics[f[0]] = [f[1]: f[2], f[3]: f[4]]
        }

        var scoringCalls = 0
        func scores(_ context: String, _ texts: [String]) throws -> [Double] {
            scoringCalls += 1
            let values = try model.scores(context: context, candidates: texts)
            precondition(values.count == texts.count && values.allSatisfy(\.isFinite))
            return values
        }
        func tokens(_ text: String) throws -> Int {
            text.isEmpty ? 0 : try model.tokenizer.encode(text).count
        }
        let probe = (7..<Int32(7 + VimeKVBatchLanguageModel.maximumAllowed)).filter {
            !ChineseLanguageModel.reservedTokens.contains($0)
        }
        /// Mean next-token distribution over the context's positions.
        var embeddings: [String: [Float]] = [:]
        func embedding(_ text: String) throws -> [Float]? {
            guard !text.isEmpty else { return nil }
            if let known = embeddings[text] { return known }
            // The shipped package has no full-logits function: use the
            // log probabilities of a fixed set of frequent tokens instead.
            let ids = [ChinesePrefixScoring.bos] + (try model.tokenizer.encode(text))
            var sum = [Float](repeating: 0, count: probe.count)
            for end in 1...ids.count {
                let values = try model.batch.prompt(Array(ids[..<end]), allowed: probe).logProbabilities
                for i in sum.indices { sum[i] += exp(values[i]) }
            }
            model.batch.forgetPrefix()
            embeddings[text] = sum
            return sum
        }
        func cosine(_ a: [Float]?, _ b: [Float]?) -> Double {
            guard let a, let b else { return 0 }
            var dot: Float = 0, na: Float = 0, nb: Float = 0
            for i in a.indices { dot += a[i] * b[i]; na += a[i] * a[i]; nb += b[i] * b[i] }
            return Double(dot / (na.squareRoot() * nb.squareRoot()))
        }
        /// Previous sentences kept: only newlines end the context.
        func crossContext(_ text: String, limit: Int = 64) -> String {
            var tail = Substring(text.suffix(limit))
            if let end = tail.lastIndex(where: \.isNewline) { tail = tail[tail.index(after: end)...] }
            return String(tail.drop(while: \.isWhitespace))
        }
        func emit(_ row: [String: Any]) {
            let json = try! JSONSerialization.data(withJSONObject: row, options: [.sortedKeys])
            print(String(decoding: json, as: UTF8.self))
        }

        /// Everything study.py needs for one menu and one context.
        func evaluate(_ menu: [RimeCandidate], before: String, keys: String, word: String, other: String,
                      cache: ChinesePersonalRankingCache, history: [String]) throws -> [String: Any] {
            let locked = Rank.slots(menu, allows: allows)
            let open = Rank.slots(menu, penalized: { _ in true }, allows: allows)
            let run = Rank.sentenceRun(menu)
            let area = open.all.map { menu[$0].genuine }
            func shown(_ slots: Rank.Slots, _ values: [Double]) -> [String] {
                guard slots.canReorder else { return menu.map(\.text) }
                let personal = Rank.personal(menu, slots: slots, before: before, input: keys, cache: cache)
                let order = Rank.order(count: menu.count, sentences: run, slots: slots, scores: values, personal: personal)
                return order.map { menu[$0].text }
            }
            func top(_ slots: Rank.Slots, _ values: [Double]) -> String { shown(slots, values)[0] }
            func place(_ list: [String], _ text: String) -> Int { list.firstIndex(of: text) ?? -1 }
            let calls = scoringCalls
            // The first key after a commit starts cold: no prefix kept from earlier scoring.
            model.batch.forgetPrefix()
            let predictions = model.batch.predictions, tokensRun = model.batch.prefixTokensRun + model.batch.scoreTokensRun
            let started = ProcessInfo.processInfo.systemUptime
            let contextual = try scores(before, area)
            let elapsed = ProcessInfo.processInfo.systemUptime - started
            let contextualPredictions = model.batch.predictions - predictions
            let contextualTokens = model.batch.prefixTokensRun + model.batch.scoreTokensRun - tokensRun
            let base = locked.canReorder ? try scores(before, locked.all.map { menu[$0].genuine }) : []
            let blank = try scores("", area)
            let openTop = top(open, contextual)
            let baseList = shown(locked, base), openList = shown(open, contextual)
            var row: [String: Any] = [
                "basePlace": [place(baseList, word), place(baseList, other)],
                "openPlace": [place(openList, word), place(openList, other)],
                "lead": menu.first?.userPhrase == true && menu.first?.text == word,
                "available": area.contains(other),
                "baseTop": top(locked, base), "openTop": openTop, "menuTop": menu[0].text,
                "tokens": try tokens(before), "ms": elapsed * 1000, "calls": scoringCalls - calls,
                "predictions": contextualPredictions, "tokensRun": contextualTokens,
            ]
            if let i = area.firstIndex(of: word) {
                row["sWord"] = contextual[i]
                row["bWord"] = blank[i]
                if let j = area.firstIndex(of: openTop) {
                    row["sWin"] = contextual[j]
                    row["bWin"] = blank[j]
                }
            }
            let here = try embedding(before)
            row["embed"] = try history.map { cosine(here, try embedding($0)) }
            return row
        }

        for (index, line) in data.split(separator: "\n").enumerated() {
            let p = line.split(separator: " ").map(String.init)
            let keys = p[0], word = p[1 + 2 * side], other = p[3 - 2 * side]
            let same = p[2 + 2 * side], different = p[4 - 2 * side]
            if let natural, natural[keys] == nil { continue }
            let first = engine.sendAndWait(.setInput(keys)).candidates
            // Public frequency: for a whole-input phrase Rime's quality is
            // exp(weight) - 1 + 1, the dictionary weight itself.
            func quality(_ text: String) -> Double {
                first.first { $0.text == text && $0.coversInput && !$0.userPhrase }?.quality ?? 0
            }
            let base: [String: Any] = ["split": fresh ? "fresh" : index >= 31 ? "test" : "dev", "keys": keys,
                                       "side": side, "word": word, "other": other,
                                       "qWord": quality(word), "qOther": quality(other)]
            guard let at = first.firstIndex(where: { $0.text == word && $0.coversInput }),
                  allows(word), allows(other) else {
                emit(base.merging(["kind": "skip"]) { $1 })
                _ = engine.sendAndWait(.clear)
                continue
            }
            var snapshots = [[RimeCandidate]]()
            for i in 0..<4 {
                let candidates = i == 0 ? first : engine.sendAndWait(.setInput(keys)).candidates
                snapshots.append(candidates)
                let j = i == 0 ? at : candidates.firstIndex { $0.text == word && $0.coversInput }!
                precondition(engine.sendAndWait(.select(j)).commit == word)
                _ = engine.sendAndWait(.finishLearning)
            }
            snapshots.append(engine.sendAndWait(.setInput(keys)).candidates)
            _ = engine.sendAndWait(.clear)

            let local = ["我给这个相册取名为", "上次给相册取名为", "记得把相册取名为", "想给相册取名为"]
            let global = ["我的昵称是", "快递备注写", "文件夹命名为", "下次搜索关键词"]
            var tests = index >= 31
                ? [same, different, "这个新相册取名为", "我想把群名改成", "照片合集的标题是"]
                : [same, different, "给旅行相册取名为", "这本书的标签叫", "新建相册时我会填"]
            if fresh { tests = [same, different, "昨天给相册取名为", "我用的游戏名叫", "这组照片的名字叫"] }

            for (profile, history) in [local, global].enumerated() {
                let cache = ChinesePersonalRankingCache(directory: root.appendingPathComponent(UUID().uuidString))
                if let contexts = natural?[keys] {
                    for (index, before) in history.enumerated() {
                        if index > 0 { cache.record(prevText: history[index - 1], committed: word, exclusionsActive: false) }
                        var row = try evaluate(snapshots[index], before: before, keys: keys, word: word, other: other,
                                               cache: cache, history: history)
                        row.merge(base) { $1 }
                        row.merge(["kind": "history", "profile": profile, "step": index, "before": before]) { $1 }
                        emit(row)
                    }
                    cache.record(prevText: history[3], committed: word, exclusionsActive: false)
                    for item in contexts {
                        let before = VimeLanguageModel.sentenceContext(item.left)
                        var row = try evaluate(snapshots[4], before: before, keys: keys, word: word, other: other,
                                               cache: cache, history: history)
                        row.merge(base) { $1 }
                        row.merge(["kind": "natural", "profile": profile, "before": before,
                                   "wanted": item.word, "sentence": item.id]) { $1 }
                        emit(row)
                    }
                    continue
                }
                for (step, before) in (history + tests + [""]).enumerated() {
                    let menu = snapshots[min(step, history.count)]
                    var row = try evaluate(menu, before: before, keys: keys, word: word, other: other,
                                           cache: cache, history: history)
                    row.merge(base) { $1 }
                    row.merge(["kind": "menu", "profile": profile, "step": step, "before": before]) { $1 }
                    emit(row)
                    if step < history.count {
                        cache.record(prevText: before, committed: word, exclusionsActive: false)
                    }
                }
                guard profile == 0, let topic = topics[keys] else { continue }
                // Cross-sentence: the previous sentence carries the meaning.
                let cases: [(String, String, String)] = [
                    ("help", topic[word]! + "。", word), ("help", topic[other]! + "。", other),
                    ("harm", topic[other]! + "。" + same, word), ("harm", topic[word]! + "。" + different, other),
                ]
                for (kind, text, expect) in cases {
                    for (mode, context) in [("cur", VimeLanguageModel.sentenceContext(text)), ("cross", crossContext(text))] {
                        for (menuKind, menu) in [("cross", snapshots[4]), ("plain", first)] {
                            if menuKind == "plain" && side == 1 { continue }   // identical before learning
                            let empty = ChinesePersonalRankingCache(directory: root.appendingPathComponent(UUID().uuidString))
                            var row = try evaluate(menu, before: context, keys: keys, word: word, other: other,
                                                   cache: menuKind == "cross" ? cache : empty, history: history)
                            row.merge(base) { $1 }
                            row.merge(["kind": menuKind, "case": kind, "mode": mode, "before": context,
                                       "full": text, "expect": expect]) { $1 }
                            emit(row)
                        }
                    }
                }
            }
        }
    }
}
