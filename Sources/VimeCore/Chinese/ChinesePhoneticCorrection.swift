import Foundation

/// Non-adjacent initial-consonant phonetic slip candidates (`n/l`, `f/h`, `r/l`)
/// aligned strictly to syllable boundaries so final `n` and `zh/ch/sh` medial `h`
/// are never rewritten. Kept separate from `PinyinSpellingCorrection` so touch-key
/// and phonetic prototypes evolve independently without file conflicts.
nonisolated enum ChinesePhoneticCorrection {
    typealias Edit = PinyinSpellingCorrection.Edit

    /// Eval knob switch (`1` on by default in this branch, `0` off for paired A/B).
    static var isEnabled: Bool {
        EvalKnobs.value("zh.phoneticCorrection", default: 1) > 0
    }

    /// Maximum phonetic candidates appended per sentence correction pass.
    static let limit = 16

    /// Common Mandarin initial confusions matching `FuzzyPinyin.initials`.
    static let initialConfusions: [Character: [Character]] = [
        "n": ["l"],
        "l": ["n", "r"],
        "f": ["h"],
        "h": ["f"],
        "r": ["l"],
    ]

    /// Splits `input` into syllable or initial segments minimizing the number of
    /// abbreviated syllables (tie-breaking on fewer total pieces). Set
    /// `preferLongerSuffix` to true to also recover splits like `hu + nan` instead
    /// of `hun + an`.
    static func segments(of input: String, preferLongerSuffix: Bool = false) -> [(range: Range<Int>, isFull: Bool)]? {
        let letters = Array(input)
        guard !letters.isEmpty else { return [] }
        let n = letters.count
        var best: [(abbr: Int, pieces: Int, start: Int, isFull: Bool)?] = Array(repeating: nil, count: n + 1)
        best[0] = (0, 0, 0, false)
        for end in 1...n {
            let low = max(0, end - 6)
            let starts = preferLongerSuffix ? Array(low..<end) : Array(stride(from: end - 1, through: low, by: -1))
            for start in starts {
                guard let prev = best[start] else { continue }
                let piece = String(letters[start..<end])
                let isFull: Bool
                let abbrAdd: Int
                if PinyinSpellingCorrection.syllables.contains(piece) {
                    isFull = true
                    abbrAdd = 0
                } else if PinyinSpellingCorrection.abbreviations.contains(piece) {
                    isFull = false
                    abbrAdd = 1
                } else {
                    continue
                }
                let cand = (prev.abbr + abbrAdd, prev.pieces + 1, start, isFull)
                if let cur = best[end] {
                    if cand.0 < cur.abbr || (cand.0 == cur.abbr && cand.1 < cur.pieces) {
                        best[end] = cand
                    }
                } else {
                    best[end] = cand
                }
            }
        }
        guard best[n] != nil else { return nil }
        var out: [(range: Range<Int>, isFull: Bool)] = []
        var pos = n
        while pos > 0, let step = best[pos] {
            out.append((step.start..<pos, step.isFull))
            pos = step.start
        }
        return out.reversed()
    }

    /// Generates one-syllable initial-confusion spellings (`n/l`, `f/h`, `r/l`)
    /// restricted to full syllables of length >= 2 whose start falls inside `windows`
    /// (all full syllables when `windows` is nil).
    static func spellings(
        for input: String,
        windows: [ClosedRange<Int>]?,
        excluding: Set<String> = [],
        limit: Int = limit
    ) -> [(spelling: String, edit: Edit)] {
        guard limit > 0 else { return [] }
        var candidateSegments: [(range: Range<Int>, isFull: Bool)] = []
        var seenRanges: Set<Range<Int>> = []
        for preferSuffix in [false, true] {
            if let parsed = segments(of: input, preferLongerSuffix: preferSuffix) {
                for seg in parsed where seg.isFull && seg.range.count >= 2 && seenRanges.insert(seg.range).inserted {
                    candidateSegments.append(seg)
                }
            }
        }
        guard !candidateSegments.isEmpty else { return [] }
        let letters = Array(input)
        var seen = excluding
        seen.insert(input)
        var results: [(spelling: String, edit: Edit)] = []
        for seg in candidateSegments {
            let start = seg.range.lowerBound
            if let windows, !windows.contains(where: { $0.contains(start) }) {
                continue
            }
            let initial = letters[start]
            guard let replacements = initialConfusions[initial] else { continue }
            let rest = String(letters[(start + 1)..<seg.range.upperBound])
            for replacement in replacements {
                let candidateSyllable = String(replacement) + rest
                guard PinyinSpellingCorrection.syllables.contains(candidateSyllable) else { continue }
                var mutated = letters
                mutated[start] = replacement
                let candidate = String(mutated)
                if seen.insert(candidate).inserted {
                    // Reuse `.neighbour` (penalty 1.0) and keep `leadMargin = 9.0` intact.
                    results.append((candidate, .neighbour))
                    if results.count >= limit { return results }
                }
            }
        }
        return results
    }
}
