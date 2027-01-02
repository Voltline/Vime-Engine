import Foundation

/// Where each typed letter was touched, as evidence for spelling corrections.
/// For every letter the keyboard gives, per neighbouring letter, how much
/// likelier the touch was meant for that neighbour than for the letter typed:
/// log P(touch | neighbour) − log P(touch | typed), from the same per-letter
/// touch models key hit correction uses. Far below zero: the touch sat on the
/// typed key. Near zero: on the border. Letters typed without a touch (a
/// hardware key, a glide, a paste) carry none.
///
/// Nothing learns here and nothing is persisted: the log lives as long as
/// the composition and only when its letters still match the input.
public nonisolated struct ChineseTouchEvidence: Sendable, Equatable {
    public typealias Odds = [Character: Double]

    private(set) var letters: [Character] = []
    private(set) var odds: [Odds?] = []

    public init() {}

    /// How much the touch moves a neighbour edit's penalty: at 2 a centred
    /// touch adds about 1, a touch on the border takes about 1 off. The eval
    /// knob zh.touchK overrides it (0 turns touch evidence off).
    static let defaultWeight = 2.0

    /// Keeps the evidence of the letters `input` still begins with, so a
    /// delete or an edit drops what it replaced, then adds `letter`.
    mutating func append(_ letter: Character, odds touch: Odds?, after input: String) {
        let kept = Array(input)
        var shared = 0
        while shared < min(kept.count, letters.count), kept[shared] == letters[shared] { shared += 1 }
        // Letters the log did not see have no touch.
        letters = kept
        odds = Array(odds.prefix(shared)) + Array(repeating: nil, count: kept.count - shared)
        letters.append(letter)
        odds.append(touch)
    }

    mutating func reset() {
        letters = []
        odds = []
    }

    /// The touch's say on typing `replacement` at `index` of `input` instead
    /// of what was typed there; nil when the log does not end with `input`
    /// (the part still open after words were chosen from the front).
    func odds(for input: String, at index: Int, replacement: Character) -> Double? {
        let open = Array(input), offset = letters.count - open.count
        guard offset >= 0, Array(letters[offset...]) == open, open.indices.contains(index) else { return nil }
        return odds[offset + index]?[replacement]
    }

    /// How far, in key widths along the line between two keys, a slip over
    /// the border typically lands, as odds: the scale that maps odds onto the
    /// penalty. One key width away from a centred touch is about −11.
    static let centredOdds = -0.5 / 0.044

    /// Places in `input` whose touch landed near a neighbouring key: where a
    /// slip is worth searching for even when the sentence reads well there,
    /// and on inputs too short to search otherwise. Empty with the knob off.
    func borderIndices(input: String) -> [Int] {
        guard EvalKnobs.value("zh.touchK", default: Self.defaultWeight) > 0 else { return [] }
        let border = EvalKnobs.value("zh.touchBorder", default: 0.4)
        let open = Array(input)
        return open.indices.filter { index in
            PinyinSpellingCorrection.neighbours(of: open[index]).contains { neighbour in
                guard let value = odds(for: input, at: index, replacement: neighbour) else { return false }
                return value / Self.centredOdds <= border
            }
        }
    }

    /// The penalty added to a one-letter neighbour edit of `input` into
    /// `spelling`: positive when the touch sat on the typed key, negative
    /// when it was near the neighbour. 0 without evidence or with the knob
    /// off, so behaviour is today's.
    func neighbourPenalty(input: String, spelling: String) -> Double {
        let weight = EvalKnobs.value("zh.touchK", default: Self.defaultWeight)
        guard weight > 0 else { return 0 }
        let typed = Array(input), edited = Array(spelling)
        guard typed.count == edited.count,
              let index = typed.indices.first(where: { typed[$0] != edited[$0] }),
              typed.indices.dropFirst(index + 1).allSatisfy({ typed[$0] == edited[$0] }),
              let value = odds(for: input, at: index, replacement: edited[index]) else { return 0 }
        // 1 on the typed key's centre, 0 on the border, below 0 past it.
        let centred = min(1, max(-1, value / Self.centredOdds))
        let middle = EvalKnobs.value("zh.touchMid", default: 0.5)
        return weight * (centred - middle)
    }
}
