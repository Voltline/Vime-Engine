import Foundation

/// Decides whether a sentence generated after a pause may replace the lead.
///
/// For abbreviations and mixed pinyin the search's best sentence used to
/// take first place whenever it scored above the lead. On two words typed
/// right, it moved a right lead away more often than it mended a wrong one,
/// and a right word that changes during a pause costs more trust than a
/// wrong one left first. This small logistic model keeps the lead unless the
/// replacement is right at least twice as often as it is wrong; the
/// generated sentence still shows second. Full syllables are left to
/// `fullLeadMargin`: the filter changed little there.
///
/// Trained on simulated typing of public short dialogues (LCCC, MIT
/// licence) with learning on.
nonisolated enum ChineseSentenceLeadFilter {
    /// Replace only when right ≥ 2 × wrong.
    static let threshold = 2.0 / 3.0

    struct Ranked {
        let text: String
        let generationScore: Double
        let modelScore: Double?
        let score: Double
    }

    /// Whether `ranked.first` may take the lead from `lead`. `margin` and
    /// `leadScore` are the decision's own; `keys` the typed letters.
    static func allows(ranked: [Ranked], lead: String, leadInPool: Bool, leadScore: Double?, margin: Double,
                       tolerated: Bool, fullSyllables: Bool, keys: String) -> Bool {
        guard let top = ranked.first else { return true }
        let second = ranked.count > 1 ? ranked[1] : top
        let letters = keys.filter(\.isLetter)
        let vowels = letters.filter { "aeiouv".contains($0) }.count
        let features: [Double] = [
            1, margin, (top.modelScore ?? 0) - (leadScore ?? top.modelScore ?? 0), top.generationScore / 10, top.score / 10,
            top.score - second.score, leadInPool ? 1 : 0, tolerated ? 1 : 0, fullSyllables ? 1 : 0,
            Double(keys.count) / 10, Double(top.text.count - lead.count),
            Double(vowels) / Double(max(1, letters.count)), Double(min(ranked.count, 8)) / 8,
        ]
        let logit = zip(features, weights).reduce(0) { $0 + $1.0 * $1.1 }
        return 1 / (1 + exp(-logit)) > threshold
    }

    static let weights: [Double] = [
        1.8469, 0.1932, -0.0520, 3.2941, 0.1129, 0.1397, -0.9912, 6.2581, 0.0657, -0.7652, 1.5789, -0.0096, 0.0000,
    ]
}
