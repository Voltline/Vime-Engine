import Foundation
import KanaKanjiConverterModule

/// Words typed by a common misreading (ふいんき → 雰囲気, やむおえない →
/// やむを得ない), from Mozc's reading correction table
/// (Shared/Resources/JapaneseMisreadings.tsv: word, misreading, reading).
/// Only a whole typed reading matches, so a lookup is one dictionary access.
nonisolated final class JapaneseMisreadings: Sendable {
    struct Entry: Equatable, Sendable {
        let surface: String
        /// The right reading, in katakana.
        let reading: String
    }

    static let shared = JapaneseMisreadings(
        text: Bundle.sharedResources.url(forResource: "JapaneseMisreadings", withExtension: "tsv")
            .flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? "")

    private let entries: [String: [Entry]]

    init(text: String) {
        var entries: [String: [Entry]] = [:]
        for line in text.split(separator: "\n") where !line.hasPrefix("#") {
            let fields = line.split(separator: "\t").map(String.init)
            guard fields.count >= 3, !fields[0].isEmpty, fields[1] != fields[2] else { continue }
            let misreading = RomajiConverter.katakana(fields[1])
            let entry = Entry(surface: fields[0], reading: RomajiConverter.katakana(fields[2]))
            if entries[misreading]?.contains(entry) != true { entries[misreading, default: []].append(entry) }
        }
        self.entries = entries
    }

    func entries(forReading katakana: String) -> [Entry] { entries[katakana] ?? [] }
}

/// Places misread words after the first `insertionIndex` candidates: a
/// misreading may also be what the user meant (さむい is 寒い before it is
/// 作務衣), so it never takes the lead or the first row. Words the engine
/// already lists are not repeated, and a range-limited conversion gets none.
nonisolated enum JapaneseMisreadingCandidates {
    static let insertionIndex = 5

    static func merge(_ engine: [CandidateSnapshot], composing: ComposingText, revision: Int,
                      table: JapaneseMisreadings) -> [CandidateSnapshot] {
        let kana = composing.convertTarget
        guard !kana.isEmpty, !kana.unicodeScalars.contains(where: \.isASCII) else { return engine }
        let added = table.entries(forReading: RomajiConverter.katakana(kana))
            .filter { entry in !engine.contains { $0.text == entry.surface } }
            .prefix(2)
            .map { snapshot($0, composing: composing, revision: revision) }
        guard !added.isEmpty else { return engine }
        let split = min(insertionIndex, engine.count)
        return Array(engine[..<split]) + added + engine[split...]
    }

    /// Like a pinyin lookup word it carries no dictionary data and is no
    /// learning target: its reading is not the typed kana. The snapshot's
    /// reading is the right one, which its note shows.
    static func snapshot(_ entry: JapaneseMisreadings.Entry, composing: ComposingText, revision: Int) -> CandidateSnapshot {
        let consumed = composing.input.count
        let candidate = Candidate(text: entry.surface, value: .zero, composingCount: .inputCount(consumed),
            lastMid: MIDData.EOS.mid, data: [], isLearningTarget: false)
        return CandidateSnapshot(candidate: candidate, revision: revision, source: .misreading,
            remainingComposition: ComposingText(), originalInputCount: consumed,
            consumedInputCount: consumed, queryReading: RomajiConverter.katakana(composing.convertTarget),
            engineRank: 1000, readingOverride: entry.reading, predictionStatus: false)
    }
}
