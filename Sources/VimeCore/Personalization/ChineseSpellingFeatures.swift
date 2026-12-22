nonisolated enum ChineseCorrectionKind: Sendable {
    case spelling, sentence
}

/// How the open full-pinyin input is spelled. No raw keys leave the session.
struct ChineseSpellingFeatures {
    let keyCount: Int
    let syllableCount: Int
    let fullSyllables: Bool
    let initialsOnly: Bool

    init?(letters: String, preedit: String) {
        guard !letters.isEmpty, letters.utf8.allSatisfy({ (97...122).contains($0) }) else { return nil }
        keyCount = letters.utf8.count
        syllableCount = RimeEngine.syllableCount(preedit)
        fullSyllables = ChineseSentenceGeneration.isFullSyllables(letters)
        initialsOnly = !fullSyllables && syllableCount == keyCount
    }

    var form: ChineseSpellingHabit.Form { fullSyllables ? .full : initialsOnly ? .initials : .mixed }
}
