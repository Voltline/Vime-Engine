import Foundation
@testable import VimeCore

typealias Gen = ChineseSentenceGeneration
typealias Search = ChineseConstrainedGeneration

func generate(_ kind: String, _ input: String, _ context: String, _ goal: String,
              _ ordered: [RimeCandidate], _ extra: [RimeCandidate],
              _ model: ChineseLanguageModel, _ generator: Gen.Storage.Generator,
              competing: ChineseSentenceCorrection.Decision? = nil, support: Int = .max) throws {
    let full = Gen.isFullSyllables(input)
    guard Gen.wants(input), let first = ordered.first, first.coversInput,
          let keys = ChinesePinyinKeys(input, wholeSyllables: full, wholePieces: false) else {
        print(kind,"skip")
        return
    }
    let lead = first.genuine
    let left = VimeLanguageModel.sentenceContext(context)
    let parts = try Search.taskPromptParts(context: left, keys: input, tokenizer: generator.tokenizer)
    let output: [Search.Result]
    do {
        output = try Search.generateTask(model: generator.model, vocabulary: generator.vocabulary,
            lexicon: generator.lexicon, keys: keys, contextPrefix: parts.contextPrefix,
            keySuffix: parts.keySuffix, parameters: Gen.parameters, cancelled: { false }).results
    } catch Search.Failure.unreachable {
        print(kind,"unreachable")
        return
    }
    let protected = first.userPhrase || !first.sentence ||
        (Gen.tuning.toleranceGuard && PinyinSpellingCorrection.letterSpans(
            of: lead, in: input, lexicon: generator.lexicon) == nil)
    let ordinary = ordered.filter(\.coversInput).map(\.genuine)
    let additions = [Array(ordinary.prefix(Gen.tuning.rimePool)), Array(ordinary.prefix(4)),
                     Array(extra.prefix(4).map(\.genuine))]
    let generated = Set(output.map(\.text))
    var seen = generated
    let more = ([lead] + additions.flatMap { $0 }).filter { seen.insert($0).inserted }
    let rescored = Gen.taskScores(more, prompt: parts.contextPrefix + parts.keySuffix,
                                  generator: generator, cancelled: { false }).compactMap { $0 }
    let members = output + rescored
    let values = members.isEmpty ? [] : try model.scores(context: left, candidates: members.map(\.text))
    let pool = zip(members, values).map { item, value in
        Gen.Pooled(text: item.text, task: item.score, model: value, tokens: item.tokens.count,
                   rimeRank: ordinary.firstIndex(of: item.text), generated: generated.contains(item.text))
    }.filter { $0.task.isFinite && $0.model.isFinite }
    let initial = ordered.map(\.genuine)
    var flags = [lead == goal, initial.prefix(5).contains(goal), generated.contains(goal),
                 generated.contains(goal) && !initial.contains(goal), protected, output.isEmpty,
                 !pool.contains { $0.text == lead }]
    var control = [String]()
    for (i, words) in additions.enumerated() {
        let subset = pool.filter { $0.generated || $0.text == lead || words.contains($0.text) }
        let decision = output.isEmpty ? nil : Gen.decide(pool: subset, currentLead: lead,
            leadProtected: protected, fullSyllables: full)
        if let competing {
            typealias C = ChineseSentenceCorrection
            let correction = competing.option.candidate.genuine
            let generated = decision?.leads == true ? decision?.candidate : nil
            let rival = generated?.text ?? lead
            let current = generated == nil || C.overtakesGenerated(competing, typed: input,
                                                                   generatedScore: generated?.modelScore)
            let before = current ? correction : rival
            let margin = competing.total - (generated?.modelScore ?? 0)
            let repeated = input.utf8.count == lead.unicodeScalars.count &&
                correction.unicodeScalars.count + 1 == input.utf8.count &&
                literalPath(lead, input, generator.lexicon) &&
                !PinyinSpellingCorrection.isFullSyllables(input)
            var metrics = [generated != nil, current, before == goal, correction == goal]
            for threshold in [C.overGeneratedMargin, C.overGeneratedFullMargin] {
                let change = !current && repeated && margin >= threshold && correction != rival
                let after = change ? correction : before
                metrics += [change, after == goal, change && after != goal, before == goal && after != goal]
            }
            for count in [1,3,8] {
                let change = !current && repeated && margin >= C.overGeneratedFullMargin && correction != rival && support < count
                metrics += [change, change && correction == goal, change && correction != goal]
            }
            print(kind, metrics.map { $0 ? "1" : "0" }.joined(separator: " "))
            return
        }
        let selected = decision?.candidates.map(\.text) ?? []
        let head = decision?.leads == true ? selected : [lead] + selected
        let result = head + initial.filter { !head.contains($0) }
        if i == 0 { control = result }
        flags += [result.first == goal, result.prefix(5).contains(goal), result.first != lead,
                  lead == goal && result.first != goal, result.first != control.first,
                  control.prefix(5).contains(goal) && !result.prefix(5).contains(goal)]
    }
    if CommandLine.arguments.last == "segments" {
        let top = Array(control.prefix(5))
        let whole = Set(ordinary).union(generated)
        let partial = top.filter { !whole.contains($0) }
        let pick = pool.filter { $0.generated && !top.contains($0.text) }.max { $0.total < $1.total }
        let available = top.count < 5 || !whole.contains(top[4])
        let base = available && partial.count >= 2 && !full && pick != nil
        let firstPart = String(goal.prefix(2))
        let words = Set(ordered.filter { !$0.coversInput }.map(\.genuine))
        flags = [top.contains(goal), top.contains(firstPart) && words.contains(firstPart)]
        for add in [base, base && (top.count < 5 || top[4].count == 1),
                    base && control != initial, base && control != initial && (top.count < 5 || top[4].count == 1)] {
            var next = top
            if add, let pick { next = Array((top.prefix(4) + [pick.text]).prefix(5)) }
            flags += [add, !top.contains(goal) && next.contains(goal),
                      top.contains(firstPart) && words.contains(firstPart) && !next.contains(firstPart),
                      top.contains(goal) && !next.contains(goal), add && top.count == 5 && goal.hasPrefix(top[4])]
        }
    }
    if ["secondary","reserve"].contains(CommandLine.arguments.last!) {
        let top = Array(control.prefix(5))
        let candidates = pool.filter { $0.generated && !top.contains($0.text) }
        let best = pool.map(\.total).max() ?? -.infinity
        let combined = candidates.max { $0.total < $1.total }
        let task = candidates.max { $0.task < $1.task }
        let lm = candidates.max { $0.model < $1.model }
        let close = combined.flatMap { $0.total >= best + Gen.tuning.secondaryMargin ? $0 : nil }
        let missing = !top.contains(goal)
        flags = [!missing, missing, missing && generated.contains(goal), protected]
        let reserve = CommandLine.arguments.last == "reserve"
        let whole = Set(ordinary).union(generated)
        let movable = top.count < 5 || !whole.contains(top[4])
        let partialCount = top.filter { !whole.contains($0) }.count
        let proposals = reserve ? [combined, movable ? combined : nil,
            movable && partialCount >= 2 ? combined : nil,
            movable && partialCount >= 2 && !full ? combined : nil] : [combined,task,lm,close]
        for addition in proposals {
            var revised = top
            if let addition {
                revised.insert(addition.text, at: min(4,revised.count))
            }
            let hit = revised.prefix(5).contains(goal)
            flags += [addition != nil, hit, !missing && !hit, missing && hit]
        }
    }
    print(kind, flags.map { $0 ? "1" : "0" }.joined(separator: " "))
}
