import Foundation
import CRime
@testable import VimeCore

@_silgen_name("study_force") func forceSentences(_ enabled: Int32)
typealias Rank = ChineseCandidateRanking

func lookup(_ session: VimeRimeSession, _ input: String, force: Bool, limit: Int32 = 60) -> [RimeCandidate] {
    vime_rime_clear(session)
    forceSentences(force ? 1 : 0)
    precondition(vime_rime_set_input(session, input))
    var raw = vime_rime_snapshot(session, limit)
    defer { vime_rime_snapshot_free(&raw) }
    let count = RimeEngine.syllableCount(raw.preedit.map { String(cString: $0) } ?? "")
    return (0..<Int(raw.candidateCount)).compactMap {
        let c = raw.candidates[$0]
        let text = String(cString: c.text)
        if c.completion && !RimeEngine.completionFits(text, syllables: count) { return nil }
        return RimeCandidate(text: text, comment: nil, genuine: String(cString: c.genuine ?? c.text),
                             coversInput: c.coversInput, userPhrase: c.userPhrase, sentence: c.sentence,
                             quality: c.quality, correction: c.correction)
    }
}

@main struct Replay {
    static func main() throws {
        let root = URL(fileURLWithPath: CommandLine.arguments[1])
        let user = URL(fileURLWithPath: CommandLine.arguments[2]).appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: user, withIntermediateDirectories: false)
        let model = try ChineseLanguageModel(bundle: Bundle(url: root)!)
        precondition(vime_rime_start(root.appendingPathComponent("RimeData.bundle").path, user.path))
        let session = vime_rime_create_session()
        defer { vime_rime_destroy_session(session); vime_rime_stop() }
        let corrections = ["correction","trust","duplicate","budget","batch","prefix","joint"].contains(CommandLine.arguments.last!)
        let lexicon = ChinesePinyinLexicon(table: root.appendingPathComponent("RimeData.bundle/vime_pinyin.table.bin"))!
        let secondary = vime_rime_create_session()
        precondition(vime_rime_select_schema(secondary, "vime_pinyin"))
        defer { vime_rime_destroy_session(secondary) }
        var generator: Gen.Storage.Generator?
        if ["generation","secondary","reserve","segments","joint"].contains(CommandLine.arguments.last!) {
            let vocabulary = Search.Vocabulary(tokenizer: model.tokenizer, size: model.batch.vocabularySize, lexicon: lexicon)
            generator = Gen.Storage.Generator(mode: model.decodingMode, model: ChineseKVGenerator(batch: model.batch),
                tokenizer: model.tokenizer, vocabulary: vocabulary, lexicon: lexicon)
        }
        var schema = ""
        while let row = readLine() {
            let f = row.split(separator: " ").map(String.init)
            let (kind, input, goal, context) = (f[0], f[1], f[2], f[3] == "-" ? "" : f[3])
            if kind == "blindClean" || kind == "probeClean" { precondition(literalPath(goal, input, lexicon)) }
            let next = kind == "nine" ? "vime_t9" : "vime_pinyin"
            if schema != next {
                precondition(vime_rime_select_schema(session, next))
                schema = next
            }
            let base = lookup(session, input, force: false)
            let run = Rank.sentenceRun(base)
            let slots = Rank.slots(base, allows: { _ in true })
            let ids = slots.all
            let raw = Rank.order(count: base.count, sentences: run)
            let full = PinyinSpellingCorrection.isFullSyllables(input)
            let canTry = run.isEmpty && slots.others.first == 0 && slots.canReorder &&
                !base[0].correction && !base[0].userPhrase
            var seen = Set(base.map(\.genuine))
            let extra = canTry && !corrections ? lookup(session, input, force: true).filter {
                $0.sentence && $0.coversInput && !$0.correction && !$0.userPhrase &&
                $0.genuine.unicodeScalars.contains { $0.properties.isIdeographic } &&
                seen.insert($0.genuine).inserted
            } : []
            func score(_ candidates: [RimeCandidate], _ chosen: Rank.Slots) throws -> [Double] {
                guard chosen.canReorder else { return [] }
                return try model.scores(context: context, candidates: chosen.all.map { candidates[$0].genuine })
            }
            let scores = try score(base, slots)
            func order(_ list: [RimeCandidate], _ chosen: Rank.Slots, _ values: [Double]) -> [String] {
                Rank.order(count: list.count, sentences: run, slots: chosen, scores: values).map { list[$0].genuine }
            }
            let original = order(base, slots, scores)
            if CommandLine.arguments.last == "joint", let generator {
                let ranked = Rank.order(count: base.count, sentences: run, slots: slots, scores: scores)
                try assess(kind, input, goal, context, ranked.first.map { base[$0] }, secondary, lexicon, model,
                           joint: generator)
                continue
            }
            if let generator {
                let ranked = Rank.order(count: base.count, sentences: run, slots: slots, scores: scores)
                try generate(kind, input, context, goal, ranked.map { base[$0] }, extra, model, generator)
                continue
            }
            if corrections {
                let lead = Rank.order(count: base.count, sentences: run, slots: slots, scores: scores).first
                try assess(kind, input, goal, context, lead.map { base[$0] }, secondary, lexicon, model)
                continue
            }
            func fields(_ list: [String]) -> [Int] {
                [list.first == goal, list.prefix(5).contains(goal), list.first != original.first,
                 original.first == goal && list.first != goal,
                 original.prefix(5).contains(goal) && !list.prefix(5).contains(goal)].map { $0 ? 1 : 0 }
            }
            let flags = [base.contains { $0.coversInput && $0.genuine == goal },
                         ids.contains { base[$0].genuine == goal }, slots.canReorder,
                         slots.canReorder && ids.contains { base[$0].genuine == goal },
                         raw.first.map { base[$0].genuine == goal } ?? false,
                         original.first == goal, original.prefix(5).contains(goal),
                         canTry, !extra.isEmpty, extra.prefix(2).contains { $0.genuine == goal }, full]
            var result = flags.map { $0 ? 1 : 0 } + [ids.count]
            for cap in [4,8] {
                let narrow = Rank.slots(base, sentenceLimit: cap, allows: { _ in true })
                let values = narrow.canReorder ? narrow.all.map { scores[ids.firstIndex(of: $0)!] } : []
                result += fields(order(base, narrow, values))
            }
            for budget in [1,2] {
                let n = min(budget, extra.count, max(0, slots.others.count-1))
                var changed = original
                if n > 0 {
                    // Keep the same scored positions and retain displaced words at the end.
                    var list = base
                    for (index, candidate) in zip(slots.others.suffix(n), extra) {
                        list.append(list[index])
                        list[index] = candidate
                    }
                    changed = order(list, slots, try score(list, slots))
                }
                result += fields(changed)
                let protected = Array(original.prefix(1)) + changed.filter { $0 != original.first }
                result += fields(protected)
            }
            print(kind, result.map(String.init).joined(separator: " "))
        }
    }
}
