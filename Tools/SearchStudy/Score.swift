import Foundation
import CRime
@testable import VimeCore

typealias Correction = ChineseSentenceCorrection

@main struct Score {
    static func main() throws {
        let root = URL(fileURLWithPath: CommandLine.arguments[1])
        let user = URL(fileURLWithPath: CommandLine.arguments[2]).appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: user, withIntermediateDirectories: false)
        let model = try ChineseLanguageModel(bundle: Bundle(url: root)!)
        precondition(vime_rime_start(root.appendingPathComponent("RimeData.bundle").path, user.path))
        let session = vime_rime_create_session()
        precondition(vime_rime_select_schema(session, "vime_pinyin"))
        defer { vime_rime_destroy_session(session); vime_rime_stop() }
        func lookup(_ keys: String, _ limit: Int32) -> [RimeCandidate] {
            vime_rime_clear(session)
            precondition(vime_rime_set_input(session, keys))
            var snap = vime_rime_snapshot(session, limit)
            defer { vime_rime_snapshot_free(&snap) }
            return (0..<Int(snap.candidateCount)).compactMap {
                let c = snap.candidates[$0]
                guard c.coversInput, !c.completion else { return nil }
                return RimeCandidate(text: String(cString: c.genuine ?? c.text), comment: nil,
                                     userPhrase: c.userPhrase, sentence: c.sentence, correction: c.correction)
            }
        }
        while let row = readLine() {
            let fields = row.split(separator: " ").map(String.init)
            let (kind, keys, goal, context) = (fields[0], fields[1], fields[2], fields[3] == "-" ? "" : fields[3])
            let pool = Array(lookup(keys, 60).prefix(8))
            guard let first = pool.first else { print(kind, "skip"); continue }
            let scores = try model.scores(context: context, candidates: pool.map(\.genuine))
            let order = scores.indices.sorted { scores[$0] > scores[$1] }
            let best = order[0]
            let spellings = Correction.spellings(for: keys, windows: nil)
            let edits = Dictionary(spellings.map { ($0.spelling,$0.edit) }, uniquingKeysWith: { a,_ in a })
            let options = Correction.options(spellings.map { ($0.spelling,lookup($0.spelling,8)) },
                                             edits: edits, literal: first.genuine, allows: { _ in true })
            let tests = Array(options.prefix(24))
            let values = tests.isEmpty ? [] : try model.scores(context: context, candidates: tests.map { $0.candidate.genuine })
            // Keep the same proposals and penalties. Only change the literal competitor.
            func decision(_ i: Int) -> Correction.Decision? {
                Correction.decide(literal: scores[i], text: pool[i].genuine, options: tests, scores: values,
                                  protected: !first.sentence || first.userPhrase, typed: keys)
            }
            let old = decision(0)
            let rival = decision(best)
            let joint = old?.leads == true && rival?.leads == true ? old : nil
            func correct(_ d: Correction.Decision?) -> Bool {
                (d?.leads == true ? d!.option.candidate.genuine : first.genuine) == goal
            }
            let exact = Set(pool.map(\.genuine))
            let flags = [first.genuine == goal, exact.contains(goal), pool[best].genuine == goal,
                         options.contains { $0.candidate.genuine == goal }, tests.contains { $0.candidate.genuine == goal },
                         old?.leads == true, correct(old), joint != nil, correct(joint),
                         old?.leads == true && first.genuine == goal && !correct(old),
                         joint != nil && first.genuine == goal && !correct(joint),
                         old != nil, rival != nil]
            print(kind, flags.map { $0 ? "1" : "0" }.joined(separator: " "))
        }
    }
}
