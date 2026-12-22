import CryptoKit
import Foundation

/// What a snapshot holds: the feedback aggregates and opaque model states.
/// Model states are owned by their models (for example a fuzzy-habit or
/// abbreviation model); the store only checks their version.
public struct FeedbackSnapshot: Codable, Sendable, Equatable {
    public struct Model: Codable, Sendable, Equatable {
        public var version: Int
        public var state: Data

        public init(version: Int, state: Data) {
            self.version = version
            self.state = state
        }
    }

    public var aggregates: FeedbackAggregates
    public var models: [String: Model]

    public init(aggregates: FeedbackAggregates, models: [String: Model] = [:]) {
        self.aggregates = aggregates
        self.models = models
    }
}

public enum FeedbackSnapshotError: Error, Equatable {
    /// The data is not a snapshot or its checksum does not match.
    case corrupt
    /// Written by a newer build; this build must not read or overwrite it.
    case newerFormat(Int)
    /// The aggregates inside use a version this build does not know.
    case unsupportedAggregates(Int)
    /// A newer-format generation exists in the directory; saving would bury it.
    case blockedByNewerFormat(Int)
    /// There is no earlier generation to roll back to.
    case nothingToRollBack
}

/// Keeps feedback snapshots in a directory of their own, never in an
/// existing user dictionary or settings file.
///
/// Every save writes a new numbered generation (`snapshot-000042.json`) and
/// keeps the last `keep` ones, so a bad save can be rolled back. Each file is
/// an envelope with a format number and a SHA-256 of its payload. Loading
/// takes the newest generation that checks out; a file that does not is moved
/// to `quarantine/` and the next older one is used. A file from a newer
/// format is left alone and blocks saving, so an older build cannot bury it.
///
/// Saves from two processes (keyboard and app) cannot clobber each other: a
/// generation file is only ever created, never replaced, and a lost race
/// retries with the next number.
/// Holds no mutable state; safe to share across threads and processes.
public final class FeedbackSnapshotStore: @unchecked Sendable {
    public static let format = 1

    public struct Loaded: Equatable {
        public var snapshot: FeedbackSnapshot
        public var generation: Int
        /// Models dropped because their version differs from what the caller expects.
        public var droppedModels: [String]
        /// Files moved to quarantine while loading.
        public var quarantined: [String]
    }

    private struct Envelope: Codable {
        var format: Int
        var sha256: String
        var payload: Data
    }

    public let directory: URL
    public let keep: Int
    private let fileManager = FileManager.default

    public init(directory: URL, keep: Int = 3) {
        self.directory = directory
        self.keep = max(2, keep)
    }

    var quarantine: URL { directory.appendingPathComponent("quarantine", isDirectory: true) }

    // MARK: Encoding

    static func encode(_ snapshot: FeedbackSnapshot) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let payload = try encoder.encode(snapshot)
        return try encoder.encode(Envelope(format: format, sha256: digest(payload), payload: payload))
    }

    static func decode(_ data: Data) throws -> FeedbackSnapshot {
        guard let envelope = try? JSONDecoder().decode(Envelope.self, from: data) else {
            throw FeedbackSnapshotError.corrupt
        }
        guard envelope.format <= format else { throw FeedbackSnapshotError.newerFormat(envelope.format) }
        guard envelope.format >= 1, digest(envelope.payload) == envelope.sha256,
              let snapshot = try? JSONDecoder().decode(FeedbackSnapshot.self, from: envelope.payload) else {
            throw FeedbackSnapshotError.corrupt
        }
        guard snapshot.aggregates.version <= FeedbackAggregates.version else {
            throw FeedbackSnapshotError.unsupportedAggregates(snapshot.aggregates.version)
        }
        return snapshot
    }

    private static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    // MARK: Generations

    private func name(_ generation: Int) -> String {
        String(format: "snapshot-%06d.json", generation)
    }

    /// Generation numbers on disk, newest first.
    func generations() -> [Int] {
        let names = (try? fileManager.contentsOfDirectory(atPath: directory.path)) ?? []
        return names.compactMap { name -> Int? in
            guard name.hasPrefix("snapshot-"), name.hasSuffix(".json") else { return nil }
            return Int(name.dropFirst("snapshot-".count).dropLast(".json".count))
        }.sorted(by: >)
    }

    private func url(_ generation: Int) -> URL {
        directory.appendingPathComponent(name(generation))
    }

    private func moveToQuarantine(_ generation: Int, reason: String) -> String? {
        try? fileManager.createDirectory(at: quarantine, withIntermediateDirectories: true)
        let target = quarantine.appendingPathComponent("\(reason)-\(Int(Date().timeIntervalSince1970))-\(name(generation))")
        do {
            try fileManager.moveItem(at: url(generation), to: target)
            return target.lastPathComponent
        } catch {
            return nil
        }
    }

    // MARK: Public operations

    /// The newest snapshot that checks out, or nil when there is none.
    /// `expectedModels` maps model names to the version this build reads;
    /// models with another version, or not listed, are dropped.
    public func load(expectedModels: [String: Int] = [:]) throws -> Loaded? {
        var quarantined: [String] = []
        for generation in generations() {
            guard let data = try? Data(contentsOf: url(generation)) else { continue }
            do {
                var snapshot = try Self.decode(data)
                let dropped = snapshot.models.keys.filter { expectedModels[$0] != snapshot.models[$0]!.version }.sorted()
                for name in dropped { snapshot.models[name] = nil }
                return Loaded(snapshot: snapshot, generation: generation, droppedModels: dropped, quarantined: quarantined)
            } catch FeedbackSnapshotError.newerFormat(let format) {
                throw FeedbackSnapshotError.newerFormat(format)
            } catch FeedbackSnapshotError.unsupportedAggregates(let version) {
                throw FeedbackSnapshotError.unsupportedAggregates(version)
            } catch {
                if let moved = moveToQuarantine(generation, reason: "corrupt") { quarantined.append(moved) }
            }
        }
        return nil
    }

    /// Writes a new generation and prunes old ones. Returns its number.
    @discardableResult
    public func save(_ snapshot: FeedbackSnapshot) throws -> Int {
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        let existing = generations()
        if let newest = existing.first, let data = try? Data(contentsOf: url(newest)),
           case .newerFormat(let format)? = (Result { try Self.decode(data) }).failure as? FeedbackSnapshotError {
            throw FeedbackSnapshotError.blockedByNewerFormat(format)
        }
        let data = try Self.encode(snapshot)
        let temporary = directory.appendingPathComponent(".pending-\(UUID().uuidString)")
        try data.write(to: temporary, options: .atomic)
        defer { try? fileManager.removeItem(at: temporary) }
        var generation = (existing.first ?? 0) + 1
        while true {
            do {
                // A hard link fails atomically if the name exists, so a
                // generation is created once and never replaced. (moveItem
                // checks, then renames, and can replace under a race.)
                try fileManager.linkItem(at: temporary, to: url(generation))
                break
            } catch {
                guard fileManager.fileExists(atPath: url(generation).path) else { throw error }
                generation += 1
            }
        }
        prune()
        return generation
    }

    private func prune() {
        for old in generations().dropFirst(keep) {
            try? fileManager.removeItem(at: url(old))
        }
    }

    /// Sets the newest generation aside (in quarantine, not deleted) so the
    /// previous one becomes current. Returns the generation now current.
    @discardableResult
    public func rollBack() throws -> Int {
        let existing = generations()
        guard existing.count >= 2 else { throw FeedbackSnapshotError.nothingToRollBack }
        guard moveToQuarantine(existing[0], reason: "rolledback") != nil else {
            throw CocoaError(.fileWriteUnknown)
        }
        return existing[1]
    }

    /// The current snapshot as backup data (the same envelope as on disk).
    public func exportBackup() throws -> Data? {
        guard let loaded = try load(expectedModels: [:]) else { return nil }
        // Export what is on disk, models included, not the filtered copy.
        return try Data(contentsOf: url(loaded.generation))
    }

    /// Restores backup data as a new generation, so the state before the
    /// restore stays one rollback away. Throws without writing anything if
    /// the data is corrupt or from a newer format.
    @discardableResult
    public func restoreBackup(_ data: Data) throws -> Int {
        try save(Self.decode(data))
    }
}

private extension Result {
    var failure: Failure? {
        if case .failure(let error) = self { return error }
        return nil
    }
}
