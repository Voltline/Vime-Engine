import Foundation
import CRime
@testable import VimeCore

func assess(_ kind: String, _ input: String, _ goal: String, _ context: String,
            _ lead: RimeCandidate?, _ session: VimeRimeSession,
            _ lexicon: ChinesePinyinLexicon, _ model: ChineseLanguageModel, joint: Gen.Storage.Generator? = nil) throws {
    typealias C = ChineseSentenceCorrection
    guard C.wants(input), let lead, lead.coversInput,
          lead.genuine.unicodeScalars.contains(where: { $0.properties.isIdeographic }) else {
        print(kind, "skip")
        return
    }
    let text = lead.genuine
    let tokens = try model.tokenScores(context: context, text: text)
    let literal = tokens.reduce(0) { $0 + $1.logProbability }
    let prefix = CommandLine.arguments.last == "prefix"
    let batch = CommandLine.arguments.last == "batch"
    let budget = batch || prefix || CommandLine.arguments.last == "budget"
    let windows = C.windows(tokens: tokens, text: text, input: input, lexicon: lexicon)
    let variants = C.spellings(for: input, windows: windows)
    let edits = Dictionary(variants.map { ($0.spelling,$0.edit) }, uniquingKeysWith: { a,_ in a })
    let options = C.options(variants.map {
        ($0.spelling, lookup(session, $0.spelling, force: false, limit: Int32(C.lookupLimit)))
    }, edits: edits, literal: text, allows: { _ in true })
    let mark = ProcessInfo.processInfo.systemUptime
    let before = model.batch.scoreTokensRun + model.batch.prefixTokensRun
    let values = options.isEmpty ? [] : try ChinesePrefixScoring.scores(
        context: context, candidates: options.map(\.candidate.genuine), model: model.batch, tokenizer: model.tokenizer)
    if budget {
        let elapsed = ProcessInfo.processInfo.systemUptime - mark
        let cost = model.batch.scoreTokensRun + model.batch.prefixTokensRun - before
        let keep: [C.Option]
        if batch {
            keep = C.needsScoring(options, literal: literal) ? options : []
        } else {
            keep = prefix ? options : options.filter { -$0.penalty - literal > C.showMargin }
        }
        if prefix { model.batch.reusesPrefixes = false }
        defer { if prefix { model.batch.reusesPrefixes = true } }
        let again = ProcessInfo.processInfo.systemUptime
        let start = model.batch.scoreTokensRun + model.batch.prefixTokensRun
        let filtered = keep.isEmpty ? [] : try ChinesePrefixScoring.scores(
            context: context, candidates: keep.map(\.candidate.genuine), model: model.batch, tokenizer: model.tokenizer)
        let revised = ProcessInfo.processInfo.systemUptime - again
        let after = model.batch.scoreTokensRun + model.batch.prefixTokensRun - start
        let old = C.decide(literal: literal, text: text, options: options, scores: values, typed: input, lexicon: lexicon)
        let new = C.decide(literal: literal, text: text, options: keep, scores: filtered, typed: input, lexicon: lexicon)
        print(kind,options.count,keep.count,cost,after,Int(elapsed*1e6),Int(revised*1e6),
              old?.option == new?.option && old?.leads == new?.leads ? 0 : 1,old == new ? 0 : 1)
        return
    }
    if let joint {
        guard let decision = C.decide(literal: literal, text: text, options: options, scores: values,
                                      typed: input, lexicon: lexicon), decision.leads else {
            print(kind, "noLead")
            return
        }
        let keys = Array(input)
        var rank = Int.max
        for i in keys.indices.dropFirst() where keys[i] == keys[i-1] {
            var shortened = keys
            shortened.remove(at: i)
            let words = lookup(session, String(shortened), force: false, limit: 8)
            if let place = words.firstIndex(where: { $0.coversInput && $0.genuine == decision.option.candidate.genuine && !$0.correction }) {
                rank = min(rank, place)
            }
        }
        try generate(kind, input, context, goal, [lead], [], model, joint, competing: decision, support: rank)
        return
    }
    func check(_ ids: [Int]) -> [Int] {
        let subset = ids.map { options[$0] }
        let decision = C.decide(literal: literal, text: text, options: subset, scores: ids.map { values[$0] }, typed: input)
        let leads = decision?.leads == true
        let correct = leads ? decision?.option.candidate.genuine == goal : text == goal
        return [subset.contains { $0.candidate.genuine == goal }, decision != nil, leads,
                correct, text == goal && !correct, leads && !correct].map { $0 ? 1 : 0 }
    }
    let ids = Array(options.indices)
    // Interleave spellings by conversion rank, preserving ties in Rime order.
    let firsts = ids.sorted { options[$0].rank < options[$1].rank }
    let penalty = ids.sorted { options[$0].penalty < options[$1].penalty }
    var result = [text == goal ? 1 : 0, ids.count, ids.count > 24 ? 1 : 0]
    for subset in [ids, Array(ids.prefix(24)), Array(firsts.prefix(24)), Array(penalty.prefix(24))] {
        result += check(subset)
    }
    let choice = C.decide(literal: literal, text: text, options: options, scores: values, typed: input)
    let ambiguous = !PinyinSpellingCorrection.isFullSyllables(input) && literalPath(text, input, lexicon)
    let promotes = choice?.leads == true
    let aboveFull = (choice?.total ?? -.infinity) - literal > C.leadMargin(partial: false)
    let short = input.utf8.count == text.unicodeScalars.count
    var metrics = [text == goal, ambiguous, promotes && ambiguous]
    let duplicateMode = CommandLine.arguments.last == "duplicate"
    let letters = Array(input)
    let dropsDuplicate = choice?.option.edit == .drop && letters.indices.dropFirst().contains { i in
        letters[i] == letters[i-1] && String(letters[..<i] + letters[(i+1)...]) == choice?.option.spelling
    }
    let fitsShorter = choice.map { winner in
        letters.indices.dropFirst().contains { i in
            guard letters[i] == letters[i-1] else { return false }
            let shorter = String(letters[..<i] + letters[(i+1)...])
            return literalPath(winner.option.candidate.genuine, shorter, lexicon)
        }
    } ?? false
    let protect = ambiguous && short
    let fast = choice.map { InitialsPolicy.veto(keys: input, literal: text,
                            proposed: $0.option.candidate.genuine, lexicon: lexicon) } ?? false
    if duplicateMode && promotes {
        let shipping = C.decide(literal: literal, text: text, options: options, scores: values,
                                typed: input, lexicon: lexicon)
        precondition(shipping?.option == choice?.option && shipping?.total == choice?.total)
        precondition(shipping?.leads == !fast)
    }
    let rules = duplicateMode ? [false, protect, protect && !dropsDuplicate, fast, protect && !(fitsShorter && aboveFull)]
                              : [false, ambiguous && !aboveFull, protect, ambiguous]
    for veto in rules {
        let moves = promotes && !veto
        let correct = moves ? choice?.option.candidate.genuine == goal : text == goal
        metrics += [moves, correct, moves && !correct, text == goal && !correct]
    }
    if duplicateMode || CommandLine.arguments.last == "trust" {
        print(kind, metrics.map { $0 ? "1" : "0" }.joined(separator: " "))
        return
    }
    print(kind, result.map(String.init).joined(separator: " "))
}

// Match full readings and legal initials, without the tolerant edits in letterSpans.
func literalPath(_ text: String, _ input: String, _ lexicon: ChinesePinyinLexicon) -> Bool {
    guard let keys = ChinesePinyinKeys(input, wholeSyllables: false, wholePieces: false) else { return false }
    var positions: Set<Int> = [0]
    for char in text.unicodeScalars {
        var next = Set<Int>()
        for start in positions {
            for spelling in lexicon.spellings(of: char) where lexicon.types(spelling, in: keys, at: start) {
                next.insert(start + spelling.count)
            }
        }
        guard !next.isEmpty else { return false }
        positions = next
    }
    return positions.contains(keys.count)
}
