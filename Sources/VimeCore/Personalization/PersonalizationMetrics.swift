import Foundation

/// A closed schema. Neither the on-disk snapshot nor exports accept arbitrary keys.
@_spi(Personalization) public nonisolated struct PersonalizationMetrics: Codable, Sendable {
    public enum Key: String, CaseIterable, Sendable {
        case kept, taps
        case full, abbreviated, mixed, expanded, extraOffered, extraChosen
        case correctionSecond, confirmedSkip, deferred, choseLiteral, choseDeferred
        // Semantic nomination: rounds that met the conditions, had a nominee,
        // passed the model's pair check, were shown with it; commits of the
        // nominee kept, and taken back at once.
        case semanticTriggered, semanticNominated, semanticPassed, semanticShown
        case semanticChosen, semanticUndone, semanticLearned
    }

    /// Counts of an option that is standard now. Files keep them.
    private static let retired = ["cacheScored", "cacheHit", "changed", "leadChanged", "promotedEntries",
                                  "movedUp", "movedDown", "newlyRanked", "tappedUp"]

    private var totals: [String: Int] = [:]
    public init() {}
    public subscript(_ key: Key) -> Int { totals[key.rawValue] ?? 0 }
    /// The folder of the counts, inside the keyboard's shared container.
    public static let folder = "M8Trial-v1"

    public init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode([String: Int].self)
        for key in Key.allCases.map(\.rawValue) + Self.retired {
            if let n = raw[key], n > 0 { totals[key] = n }
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(totals)
    }

    mutating func count(_ key: Key, _ n: Int = 1) {
        guard n > 0 else { return }
        totals[key.rawValue] = min(self[key], Int.max - n) + n
    }

    private static let writer = DispatchQueue(label: "Vime.PersonalizationMetrics", qos: .utility)
    private static let name = "totals-v1.json"
    public static func read(directory: URL) throws -> Self {
        do {
            return try JSONDecoder().decode(Self.self, from: Data(contentsOf: directory.appendingPathComponent(name)))
        } catch CocoaError.fileReadNoSuchFile { return Self() }
    }

    static func drainForTesting() { writer.sync {} }

    func append(to directory: URL) {
        Self.writer.async {
            do {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                let url = directory.appendingPathComponent(Self.name)
                #if os(Android)
                // No NSFileCoordinator in Android's Foundation; the serial writer is the only one there.
                try self.merge(into: url)
                #else
                NSFileCoordinator().coordinate(writingItemAt: url, options: [], error: nil) { target in
                    try? self.merge(into: target)
                }
                #endif
            } catch { /* A missed observation must never interrupt typing. */ }
        }
    }

    private func merge(into url: URL) throws {
        var all = try Self.read(directory: url.deletingLastPathComponent())
        for key in Key.allCases { all.count(key, self[key]) }
        var options: Data.WritingOptions = .atomic
        #if os(iOS)
        options.insert(.completeFileProtection)
        #endif
        try JSONEncoder().encode(all).write(to: url, options: options)
    }
}
