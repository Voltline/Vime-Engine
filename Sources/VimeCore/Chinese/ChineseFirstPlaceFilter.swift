import Foundation

/// Decides whether the model may move a word to the first place.
///
/// The model's scores minus `ChineseCandidateRanking.placePenalty` pick a first
/// candidate. Some of those picks replace a first candidate that was right,
/// which costs more trust than a word left in second place. This small
/// logistic model judges each replacement from the scores, places and the
/// input, and keeps the replaced candidate first unless the replacement is
/// right at least twice as often as it is wrong.
///
/// It also looks at the pick under a quarter of the place penalty, which lets
/// the model propose more replacements; the filter keeps only the ones it
/// trusts.
///
/// Full pinyin and abbreviations only. On mixed pinyin it lost more typos the
/// session would have fixed than it gained, so mixed pinyin keeps the
/// model's pick as before.
///
/// Trained on simulated typing of public short dialogues (LCCC, MIT licence)
/// with learning on.
nonisolated struct ChineseFirstPlaceFilter {
    enum Style { case full, abbreviated }

    let candidates: [RimeCandidate]
    let style: Style
    /// Letters typed.
    let keys: Int
    /// Characters of context before the input.
    let context: Int

    /// Replace only when right ≥ 2 × wrong: p − 2(1 − p) > 0.
    static let threshold = 2.0 / 3.0

    /// The place penalty's share in the loose pick.
    static let looseShare = 0.25

    /// One competitor, as `ChineseCandidateRanking.order` scores it.
    struct Entry {
        let index: Int
        let score: Double
        let personal: Double
        /// Place among the ordinary competitors (Rime's order).
        let place: Int
        let initial: Bool
        let temporal: Double
    }

    func value(_ e: Entry, placeCost: Double, share: Double, initialsCost: Double, temporalApplies: Bool) -> Double {
        let cost = e.initial ? initialsCost : placeCost * share * Double(e.place)
        let bonus = temporalApplies ? min(cost, max(0, e.temporal)) : 0
        return e.score + e.personal + bonus - cost
    }

    /// The probability that `x` is the word meant, against `y`.
    func probability(_ x: Entry, over y: Entry, among entries: [Entry], abbreviated: Bool, afterText: Bool) -> Double {
        let cx = candidates[x.index], cy = candidates[y.index]
        let modelFirst = entries.max { a, b in a.score < b.score }.map { $0.index == x.index } ?? false
        let features: [Double] = [
            1, x.score - y.score, x.personal - y.personal, Double(x.place), Double(y.place),
            Double(min(x.place, 8)).squareRoot(), abbreviated ? 1 : 0, afterText ? 1 : 0,
            Double(min(context, 40)) / 20, Double(keys) / 6, Double(cx.text.count - cy.text.count),
            cx.correction ? 1 : 0, cy.correction ? 1 : 0, cx.userPhrase ? 1 : 0, cy.userPhrase ? 1 : 0,
            modelFirst ? 1 : 0, Double(entries.count) / 8, x.score / 10, y.score / 10,
            style == .full ? 1 : 0, 0, style == .abbreviated ? 1 : 0,
        ]
        let logit = zip(features, Self.weights).reduce(0) { $0 + $1.0 * $1.1 }
        return 1 / (1 + exp(-logit))
    }

    /// The entry that goes first: `entries` start with Rime's first. Nil
    /// leaves the order as it is: where the season's words (the temporal
    /// prior) changed the pick, that pick stands, as the filter never saw them.
    func first(of entries: [Entry], placeCost: Double, initialsCost: Double, temporalApplies: (Entry) -> Bool,
               abbreviated: Bool, afterText: Bool) -> Int? {
        guard let rime = entries.first, entries.count > 1 else { return nil }
        func best(_ share: Double, temporal: Bool = true) -> Entry {
            var top = rime, topValue = -Double.infinity
            for e in entries {
                let v = value(e, placeCost: placeCost, share: share, initialsCost: initialsCost,
                              temporalApplies: temporal && temporalApplies(e))
                if v > topValue { top = e; topValue = v }
            }
            return top
        }
        func accepts(_ x: Entry, over y: Entry) -> Bool {
            probability(x, over: y, among: entries, abbreviated: abbreviated, afterText: afterText) > Self.threshold
        }
        let usual = best(1), loose = best(Self.looseShare)
        guard usual.index == best(1, temporal: false).index else { return nil }
        var first = usual.index == rime.index || accepts(usual, over: rime) ? usual : rime
        if loose.index != first.index, accepts(loose, over: first) { first = loose }
        return first.index
    }

    /// Logistic weights on the features above. The 21st, mixed pinyin, is
    /// kept in the vector the model was trained on and is always 0 here.
    static let weights: [Double] = [
        0.0566, 0.5765, 0.5807, 0.0639, 0.2553, -0.4691, -0.9022, 0.4422, -0.0658, -0.4385, -0.7549,
        -3.5613, 2.4930, 0.0000, 0.0000, -0.0581, 0.1313, 2.7006, -2.9775, -0.2095, -0.0071, 0.2076,
    ]
}
