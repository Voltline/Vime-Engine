import Foundation

/// A closed schema. Neither the on-disk snapshot nor exports accept arbitrary keys.
@_spi(M8Survey) public nonisolated struct M8TrialMetrics: Codable, Sendable {
    public enum Key: String, CaseIterable, Sendable {
        case kept, taps, cacheScored, cacheHit, changed, leadChanged, promotedEntries
        case movedUp, movedDown, newlyRanked, tappedUp
        case full, abbreviated, mixed, expanded, extraOffered, extraChosen
        case correctionSecond, confirmedSkip, deferred, choseLiteral, choseDeferred
        // Semantic nomination: rounds that met the conditions, had a nominee,
        // passed the model's pair check, were shown with it; commits of the
        // nominee kept, and taken back at once.
        case semanticTriggered, semanticNominated, semanticPassed, semanticShown
        case semanticChosen, semanticUndone, semanticLearned
    }

    private var totals: [String: Int] = [:]
    public init() {}
    public subscript(_ key: Key) -> Int { totals[key.rawValue] ?? 0 }

    public init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode([String: Int].self)
        for key in Key.allCases {
            if let n = raw[key.rawValue], n > 0 { totals[key.rawValue] = n }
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

    // Same Rime pool, model scores and filters. No second inference.
    mutating func compare(_ actual: [Int], baseline: [Int], chosen: Int?, tap: Bool) {
        count(.cacheHit)
        guard actual != baseline else { return }
        count(.changed)
        if actual.first != baseline.first { count(.leadChanged) }
        guard let chosen, let rank = actual.firstIndex(of: chosen) else { return }
        guard let old = baseline.firstIndex(of: chosen) else { count(.newlyRanked); return }
        if rank < old {
            count(.movedUp)
            if tap { count(.tappedUp) }
        } else if rank > old { count(.movedDown) }
    }

    private static let writer = DispatchQueue(label: "Vime.M8TrialMetrics", qos: .utility)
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
