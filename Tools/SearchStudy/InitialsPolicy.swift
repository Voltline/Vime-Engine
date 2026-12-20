import Foundation
@testable import VimeCore

/// Experimental veto only. Applies to plain pinyin, after the current decision.
/// A veto keeps the alternative available below the literal candidate.
enum InitialsPolicy {
    static func veto(keys: String, literal: String, proposed: String,
                     lexicon: ChinesePinyinLexicon) -> Bool {
        let letters = Array(keys.utf8)
        guard literal.unicodeScalars.count == letters.count,
              !PinyinSpellingCorrection.isFullSyllables(keys),
              matches(literal, letters, skipping: nil, lexicon) else { return false }
        if proposed.unicodeScalars.count == letters.count - 1 {
            for i in letters.indices.dropFirst() where letters[i] == letters[i-1] {
                if matches(proposed, letters, skipping: i, lexicon) { return false }
            }
        }
        return true
    }

    private static func matches(_ text: String, _ keys: [UInt8], skipping: Int?,
                                _ lexicon: ChinesePinyinLexicon) -> Bool {
        for (i, scalar) in text.unicodeScalars.enumerated() {
            let key = keys[i + (skipping.map { i >= $0 } == true ? 1 : 0)]
            if !lexicon.spellings(of: scalar).contains(where: { $0.count == 1 && $0.first == key }) {
                return false
            }
        }
        return true
    }
}
