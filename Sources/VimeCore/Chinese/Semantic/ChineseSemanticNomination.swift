import Foundation

/// The semantic nomination validated offline in P2.3b, unchanged: from Rime's
/// own order, ninth place on, the eligible word closest to the profile is
/// nominated; it may take fifth place only if VimeML, comparing it with the
/// candidate there after the same context, prefers it by more than
/// `ChineseCandidateRanking.placePenalty`. The first four never change.
nonisolated enum ChineseSemanticNomination {
    /// Candidates before this position in Rime's order are never nominated.
    static let firstPosition = 8
    /// The position a nominee takes.
    static let place = 4

    struct Nominee: Equatable {
        /// Index of the nominee in Rime's candidates.
        let candidate: Int
        /// Index of the candidate in fifth place it must beat.
        let fifth: Int
    }

    /// A word that may be nominated: a whole-input dictionary word of two to
    /// four Han characters, not learned, a correction or a sentence.
    static func isEligible(_ c: RimeCandidate, allows: (String) -> Bool) -> Bool {
        c.coversInput && !c.correction && !c.userPhrase && !c.sentence
            && (2...4).contains(c.text.count)
            && c.text.unicodeScalars.allSatisfy { $0.properties.isIdeographic } && allows(c.text)
    }

    /// The nominee for a list shown in `order`, or nil: fewer than five
    /// shown, nothing eligible in the table, or the closest word already
    /// among the first five.
    static func nominee(candidates: [RimeCandidate], rimeOrder: [Int], order: [Int], profile: [Float],
                        vector: (String) -> [Float]?, allows: (String) -> Bool) -> Nominee? {
        guard order.count > place, profile.count == ChineseSemanticTable.dimensions else { return nil }
        var seen = Set(rimeOrder.prefix(firstPosition).map { candidates[$0].text })
        var best: (index: Int, score: Float)?
        for index in rimeOrder.dropFirst(firstPosition) where candidates.indices.contains(index) {
            let c = candidates[index]
            guard isEligible(c, allows: allows), seen.insert(c.text).inserted, let v = vector(c.text) else { continue }
            var score: Float = 0
            for j in 0..<profile.count { score += profile[j] * v[j] }
            if best == nil || score > best!.score { best = (index, score) }
        }
        guard let best, !order.prefix(place + 1).contains(best.index) else { return nil }
        return Nominee(candidate: best.index, fifth: order[place])
    }

    /// Whether the model's pair scores (fifth, nominee) let the nominee in.
    static func accepts(_ scores: [Double]) -> Bool {
        scores.count == 2 && scores.allSatisfy(\.isFinite)
            && scores[1] - scores[0] > ChineseCandidateRanking.placePenalty
    }

    /// `order` with the nominee moved to fifth place; the rest keep their order.
    static func placing(_ nominee: Nominee, in order: [Int]) -> [Int] {
        var out = order.filter { $0 != nominee.candidate }
        out.insert(nominee.candidate, at: min(place, out.count))
        return out
    }
}
