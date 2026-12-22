import CryptoKit
import Foundation

/// On-device contextual collocation cache for Chinese candidate personalization.
///
/// Design invariants:
/// - **Chinese only**: Japanese already has contextual memory in `CandidatePreferenceMemory`.
/// - **Hashed context only**: preceding text is stored exclusively as truncated SHA-256
///   digests (never plaintext), in two tiers (`last4` and `last2` trailing Han characters).
/// - **Sentence-compatible matching**:
///   - On `record(prevText:committed:)`: records `(ctxHash, committed)` at weight `1.0`.
///     For multi-word/sentence commits (`committed.count >= 4`), also records leading
///     2- and 3-character prefixes at `0.5` weight so subsequent segmented typing benefits.
///   - On `bonus(prevText:candidate:)`: checks exact candidate match (`1.0x`), and for
///     sentence candidates (`candidate.count > 2`) checks leading 2/3/4-character prefixes
///     (`0.85x`, taking the best match), so whole-sentence candidates can match learned
///     "prev word -> next word" collocations.
/// - **Score scale aligned with `ChineseCandidateRanking`**:
///   each position costs 1.0 for ordinary input and 0.5 for short abbreviations.
///   The bonus stays below `keepBonus = 2.0` (`maximumBonus = 1.9`,
///   natural-log scale) with `minimumSelections = 2`, 30-day half-life and `priorMass = 1.0`
///   Bayesian shrinkage, so it never overrides lead-stability protection.
/// - **Lazy-loaded & debounced background writes**: never parses or writes JSON on the
///   main thread per keystroke.
/// - **Compliance**: respects `LearningExclusionPolicy`, clears on both global and Chinese-only
///   learning reset requests, and lives inside App Group `Vime/` so system backup may include it.
public nonisolated final class ChinesePersonalRankingCache: @unchecked Sendable {
    enum Policy {
        static let minimumSelections = 2
        static let halfLife: TimeInterval = 30 * 24 * 60 * 60
        static let priorMass = 1.0
        static let contextWeight = 1.45
        static let sentencePrefixFactor = 0.85
        static let shortContextFactor = 0.90
        static let maximumBonus = 1.9
        static let maximumEntries = 2048
        static let maximumFileBytes = 512 * 1024
        static let writeCoalesceDelay: TimeInterval = 1.5

        // Negative feedback (skipped lead / immediate backspace undo after commit).
        /// Weight recorded when the user skips rank 1 to pick a lower full-input candidate.
        static let skipWeight = 1.0
        /// Weight recorded when the user deletes the exact freshly committed word and retypes.
        /// Kept below `negativeMinimumEvidence` so a single accidental delete never triggers a penalty.
        static let undoWeight = 1.2
        /// Minimum decayed negative evidence before any penalty applies (at least 2 independent events).
        static let negativeMinimumEvidence = 1.4
        /// Faster decay than positive memory so transient mistakes fade naturally.
        static let negativeHalfLife: TimeInterval = 14 * 24 * 60 * 60
        static let negativeWeight = 1.6
        static let maximumPenalty = 2.4
        static let maximumPenaltyEntries = 512
        static let undoWindowSeconds: TimeInterval = 5.0
    }

    struct Parameters: Equatable, Sendable {
        var minimumSelections: Int = Policy.minimumSelections
        var halfLife: TimeInterval = Policy.halfLife
        var priorMass: Double = Policy.priorMass
        var contextWeight: Double = Policy.contextWeight
        var sentencePrefixFactor: Double = Policy.sentencePrefixFactor
        var shortContextFactor: Double = Policy.shortContextFactor
        var maximumBonus: Double = Policy.maximumBonus
        var negativeMinimumEvidence: Double = Policy.negativeMinimumEvidence
        var negativeHalfLife: TimeInterval = Policy.negativeHalfLife
        var negativeWeight: Double = Policy.negativeWeight
        var maximumPenalty: Double = Policy.maximumPenalty
    }

    private struct Entry: Codable, Equatable {
        var ctxHash: String
        var surface: String
        var evidence: Double
        var confirmations: Int
        var updatedAt: TimeInterval
    }

    private struct Archive: Codable {
        var version = 1
        var resetID: String?
        var entries: [Entry]
        var penalties: [Entry]?
        // Optional v1 extension. Older clients can continue reading the confirmed entries.
        var firstHits: Data?
        /// Whether `adoptTrial` has run.
        var adopted: Bool?
    }

    public static let shared = ChinesePersonalRankingCache(directory: ChinesePersonalRankingCache.defaultDirectory())

    private let lock = NSLock()
    private let ioQueue = DispatchQueue(label: "com.Voltline.Vime.ChinesePersonalRankingCache.io", qos: .utility)
    private let fileURL: URL?
    private let parameters: Parameters

    private var firstHits = ChineseCollocationHistory()
    private var loaded = false
    /// The file could not be read. It stays as it is until the user resets learning.
    private var preserveArchive = false
    private var adopted = false
    private var entriesByKey: [String: Entry] = [:]
    private var penaltiesByKey: [String: Entry] = [:]
    private var totalEvidenceByContext: [String: Double] = [:]
    private var lastResetID: String?
    private var dirty = false
    private var pendingFlushWork: DispatchWorkItem?

    init(directory: URL?, parameters: Parameters = Parameters()) {
        self.fileURL = directory?.appendingPathComponent("ChinesePersonalRanking.json")
        self.parameters = parameters
    }

    static func defaultDirectory() -> URL? {
        let fm = FileManager.default
        let root = fm.containerURL(forSecurityApplicationGroupIdentifier: KeyboardPreferences.appGroup)
            ?? fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
        return root?.appendingPathComponent("Vime", isDirectory: true)
    }

    // MARK: Public API (Pure read/write hooks)

    /// Records a confirmed Chinese commit following `prevText` (and optional `input` pinyin).
    /// When `clearsPenalty` is true, also clears any negative penalty on `committed` for the
    /// same context/input (self-healing). Callers tracking an immediate-undo window can pass
    /// `clearsPenalty: false` and call `clearPenalty(...)` once the commit is kept.
    func record(
        prevText: String,
        committed: String,
        input: String = "",
        clearsPenalty: Bool = true,
        now: Date = Date(),
        exclusionsActive: Bool = LearningExclusionPolicy.isActive(),
        exclusionList: LearningExclusionList = .shared
    ) {
        let surface = committed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !surface.isEmpty, surface.count <= 24, containsHan(surface) else { return }
        guard LearningExclusionPolicy.allowsLearning(surface, active: exclusionsActive, list: exclusionList),
              LearningExclusionPolicy.allowsLearning(prevText, active: exclusionsActive, list: exclusionList) else {
            return
        }

        let contexts = Self.contextHashes(from: prevText)
        let negKeys = clearsPenalty ? Self.negativeHashes(prevText: prevText, input: input, surface: surface) : []
        guard !contexts.isEmpty || !negKeys.isEmpty else { return }

        let ts = now.timeIntervalSince1970
        lock.lock()
        ensureLoadedLocked()
        var mutated = false
        for ctx in contexts {
            recordLocked(ctxHash: ctx.hash, surface: surface, weight: 1.0, at: ts)
            mutated = true
            // For longer sentence commits, also store leading 2- and 3-char prefixes at 0.5x
            // so future segmented typing after the same context benefits.
            if surface.count >= 4 {
                let p2 = String(surface.prefix(2))
                let p3 = String(surface.prefix(3))
                recordLocked(ctxHash: ctx.hash, surface: p2, weight: 0.5, at: ts)
                recordLocked(ctxHash: ctx.hash, surface: p3, weight: 0.5, at: ts)
            }
        }
        for hash in negKeys {
            if penaltiesByKey.removeValue(forKey: compositeKey(ctxHash: hash, surface: surface)) != nil {
                mutated = true
            }
        }
        guard mutated else {
            lock.unlock()
            return
        }
        pruneLocked(now: ts)
        dirty = true
        scheduleFlushLocked()
        lock.unlock()
    }

    /// Clears any negative penalty for `candidate` in the given context/input (self-healing
    /// once a committed candidate is kept rather than immediately deleted).
    func clearPenalty(prevText: String, input: String = "", candidate: String) {
        let surface = candidate.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !surface.isEmpty, containsHan(surface) else { return }
        let keys = Self.negativeHashes(prevText: prevText, input: input, surface: surface)
        guard !keys.isEmpty else { return }

        lock.lock()
        ensureLoadedLocked()
        var mutated = false
        for hash in keys {
            if penaltiesByKey.removeValue(forKey: compositeKey(ctxHash: hash, surface: surface)) != nil {
                mutated = true
            }
        }
        if mutated {
            dirty = true
            scheduleFlushLocked()
        }
        lock.unlock()
    }

    /// Records negative feedback when the user skips rank 1 (`rejected`) to pick a lower
    /// candidate covering the same input, or immediately deletes a freshly committed word.
    /// Existing positive entries are kept so both coexist and combine via `adjustment`.
    func recordNegative(
        prevText: String,
        input: String,
        rejected: String,
        weight: Double = Policy.skipWeight,
        now: Date = Date(),
        exclusionsActive: Bool = LearningExclusionPolicy.isActive(),
        exclusionList: LearningExclusionList = .shared
    ) {
        let surface = rejected.trimmingCharacters(in: .whitespacesAndNewlines)
        guard weight > 0, !surface.isEmpty, surface.count <= 24, containsHan(surface) else { return }
        guard LearningExclusionPolicy.allowsLearning(surface, active: exclusionsActive, list: exclusionList),
              LearningExclusionPolicy.allowsLearning(prevText, active: exclusionsActive, list: exclusionList) else {
            return
        }

        let keys = Self.negativeHashes(prevText: prevText, input: input, surface: surface)
        guard !keys.isEmpty else { return }

        let ts = now.timeIntervalSince1970
        lock.lock()
        ensureLoadedLocked()
        for hash in keys {
            recordPenaltyLocked(ctxHash: hash, surface: surface, weight: weight, at: ts)
        }
        prunePenaltiesLocked(now: ts)
        dirty = true
        scheduleFlushLocked()
        lock.unlock()
    }

    /// Computes a bounded log-probability-scale penalty (`0.0 ... Policy.maximumPenalty`)
    /// for `candidate` given `prevText` and `input`. Pure O(1) in-memory lookup; returns
    /// early before computing SHA-256 hashes when no penalties are stored.
    func penalty(prevText: String, input: String = "", candidate: String, now: Date = Date()) -> Double {
        lock.lock()
        ensureLoadedLocked()
        let empty = penaltiesByKey.isEmpty
        lock.unlock()
        guard !empty else { return 0 }

        let surface = candidate.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !surface.isEmpty, containsHan(surface) else { return 0 }
        let keys = Self.negativeHashes(prevText: prevText, input: input, surface: surface)
        guard !keys.isEmpty else { return 0 }

        let ts = now.timeIntervalSince1970
        lock.lock()
        defer { lock.unlock() }
        return penaltyLocked(surface, keys: keys, now: ts)
    }

    private func penaltyLocked(_ surface: String, keys: [String], now ts: TimeInterval) -> Double {
        var worst = 0.0
        for hash in keys {
            let p = penaltyScoreLocked(ctxHash: hash, surface: surface, now: ts)
            if p > worst { worst = p }
        }
        return min(parameters.maximumPenalty, worst)
    }

    /// Net personal log-probability adjustment (`bonus - penalty`) in
    /// `-Policy.maximumPenalty ... +Policy.maximumBonus`.
    func adjustment(prevText: String, input: String = "", candidate: String, now: Date = Date()) -> Double {
        bonus(prevText: prevText, candidate: candidate, now: now)
            - penalty(prevText: prevText, input: input, candidate: candidate, now: now)
    }

    /// Computes a bounded log-probability-scale bonus (`0.0 ... Policy.maximumBonus`)
    /// for `candidate` given `prevText`. Pure O(1) in-memory lookup; never touches disk on hit.
    func bonus(prevText: String, candidate: String, now: Date = Date()) -> Double {
        let surface = candidate.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !surface.isEmpty, containsHan(surface) else { return 0 }
        let contexts = Self.contextHashes(from: prevText)
        guard !contexts.isEmpty else { return 0 }

        let ts = now.timeIntervalSince1970
        lock.lock()
        ensureLoadedLocked()
        defer { lock.unlock() }
        return bonusLocked(surface, contexts: contexts, now: ts)
    }

    /// Prepare only the keys shared by a single scoring pass. Read the live
    /// tables under one lock per candidate so a reset never leaves stale scores.
    func scorer(prevText: String, input: String, now: Date = Date()) -> (String) -> Double {
        lock.lock()
        ensureLoadedLocked()
        let positive = !entriesByKey.isEmpty
        let negative = !penaltiesByKey.isEmpty
        lock.unlock()
        guard positive || negative else { return { _ in 0 } }
        let contexts = Self.contextHashes(from: prevText)
        let keys = negative ? Self.penaltyKeys(contexts, input: input) : nil
        let ts = now.timeIntervalSince1970
        return { [self] candidate in
            let surface = candidate.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !surface.isEmpty, containsHan(surface) else { return 0 }
            let penalties = keys?.forSurface(surface) ?? []
            lock.lock()
            defer { lock.unlock() }
            return bonusLocked(surface, contexts: contexts, now: ts)
                - penaltyLocked(surface, keys: penalties, now: ts)
        }
    }

    private func bonusLocked(_ surface: String, contexts: [ContextKey], now ts: TimeInterval) -> Double {
        guard !entriesByKey.isEmpty else { return 0 }
        var best = 0.0
        for ctx in contexts {
            let ctxScale = ctx.isShort ? parameters.shortContextFactor : 1.0

            // 1. Exact candidate match (word or full sentence).
            let exact = scoreLocked(ctxHash: ctx.hash, surface: surface, now: ts) * ctxScale
            if exact > best { best = exact }

            // 2. Whole-sentence leading-word match: check 2-, 3-, and 4-char prefixes.
            if surface.count > 2 {
                let maxPrefix = min(4, surface.count - 1)
                for len in 2...maxPrefix {
                    let prefix = String(surface.prefix(len))
                    let prefixScore = scoreLocked(ctxHash: ctx.hash, surface: prefix, now: ts)
                        * ctxScale * parameters.sentencePrefixFactor
                    if prefixScore > best { best = prefixScore }
                }
            }
        }
        return min(parameters.maximumBonus, best)
    }

    /// Clears cached collocations if either the global or Chinese learning reset ID changed.
    public func applyResetIfNeeded(resetID: String?) {
        let id = resetID ?? ""
        guard !id.isEmpty else { return noteReset("", replacing: false) }
        lock.lock()
        ensureLoadedLocked()
        // An unreadable file does not say which reset it follows, so ask the note
        // beside it: only a reset made since may replace the file.
        if lastResetID != id, !preserveArchive || isNewReset(id) {
            preserveArchive = false
            firstHits = ChineseCollocationHistory()
            entriesByKey.removeAll()
            penaltiesByKey.removeAll()
            totalEvidenceByContext.removeAll()
            lastResetID = id
            dirty = true
            scheduleFlushLocked(immediate: true)
        }
        lock.unlock()
        noteReset(id)
    }

    private var resetNote: URL? { fileURL?.deletingPathExtension().appendingPathExtension("reset") }

    private func isNewReset(_ id: String) -> Bool {
        guard let resetNote, let noted = try? String(contentsOf: resetNote, encoding: .utf8) else { return false }
        return noted != id
    }

    private func noteReset(_ id: String, replacing: Bool = true) {
        guard let resetNote else { return }
        ioQueue.async {
            let known = try? String(contentsOf: resetNote, encoding: .utf8)
            guard replacing ? known != id : known == nil else { return }
            try? FileManager.default.createDirectory(at: resetNote.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? Data(id.utf8).write(to: resetNote, options: .atomic)
        }
    }

    /// Adds what the larger memory learned while it was a trial with a file of
    /// its own in `directory`. Runs once; the trial's file stays. A reset made
    /// since the trial last ran leaves it out.
    public func adoptTrial(in directory: URL, resetID: String?) {
        let url = directory.appendingPathComponent("M8-probation.plist")
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        struct Trial: Decodable {
            var version: Int
            var resetID: String?
            var entries: [Entry]
            var penalties: [Entry]?
            var trials: Data?
        }
        lock.lock()
        defer { lock.unlock() }
        ensureLoadedLocked()
        guard !adopted, !preserveArchive, let data = try? Data(contentsOf: url),
              let trial = try? PropertyListDecoder().decode(Trial.self, from: data), trial.version == 2 else { return }
        adopted = true
        if (trial.resetID ?? "") == (resetID ?? "") {
            merge(trial.entries, into: &entriesByKey, halfLife: parameters.halfLife)
            merge(trial.penalties ?? [], into: &penaltiesByKey, halfLife: parameters.negativeHalfLife)
            if let hits = trial.trials { firstHits.merge(hits) }
            rebuildContextTotalsLocked()
            let now = Date().timeIntervalSince1970
            pruneLocked(now: now)
            prunePenaltiesLocked(now: now)
        }
        dirty = true
        scheduleFlushLocked(immediate: true)
    }

    /// Each choice went to one memory or the other, so evidence for the same words adds up.
    private func merge(_ entries: [Entry], into known: inout [String: Entry], halfLife: TimeInterval) {
        for entry in entries where entry.evidence.isFinite && entry.updatedAt.isFinite {
            let key = compositeKey(ctxHash: entry.ctxHash, surface: entry.surface)
            guard var sum = known[key] else { known[key] = entry; continue }
            let at = max(sum.updatedAt, entry.updatedAt)
            sum.evidence = decayed(sum.evidence, elapsed: at - sum.updatedAt, halfLife: halfLife)
                + decayed(entry.evidence, elapsed: at - entry.updatedAt, halfLife: halfLife)
            sum.confirmations += entry.confirmations
            sum.updatedAt = at
            known[key] = sum
        }
    }

    /// Immediately clears all in-memory and on-disk collocation entries.
    func clear(resetID: String? = nil) {
        lock.lock()
        loaded = true
        preserveArchive = false
        firstHits = ChineseCollocationHistory()
        entriesByKey.removeAll()
        penaltiesByKey.removeAll()
        totalEvidenceByContext.removeAll()
        if let resetID { lastResetID = resetID }
        pendingFlushWork?.cancel()
        pendingFlushWork = nil
        dirty = false
        let url = fileURL
        lock.unlock()

        if let url {
            ioQueue.sync {
                try? FileManager.default.removeItem(at: url)
            }
        }
        if let resetID { noteReset(resetID) }
    }

    /// Forces any pending coalesced write to disk immediately (used in tests and lifecycle hooks).
    func flushSynchronously() {
        lock.lock()
        pendingFlushWork?.cancel()
        pendingFlushWork = nil
        let snapshot = makeArchiveSnapshotLocked()
        dirty = false
        lock.unlock()

        // A scheduled reset may already have taken the snapshot. Wait for
        // that write as well before a caller reopens the archive.
        ioQueue.sync {
            if let snapshot { self.writeArchiveToDisk(snapshot) }
        }
    }

    var entryCount: Int {
        lock.lock()
        ensureLoadedLocked()
        let count = entriesByKey.count
        lock.unlock()
        return count
    }

    var firstHitCount: Int {
        lock.lock()
        defer { lock.unlock() }
        ensureLoadedLocked()
        return firstHits.count
    }

    var penaltyEntryCount: Int {
        lock.lock()
        ensureLoadedLocked()
        let count = penaltiesByKey.count
        lock.unlock()
        return count
    }

    // MARK: Context Hashing (never stores plaintext)

    private struct ContextKey {
        let hash: String
        let isShort: Bool
    }

    private static func normalizedInput(_ input: String) -> String {
        input.lowercased().filter { ("a"..."z").contains($0) || ("0"..."9").contains($0) }
    }

    /// Keys used for negative feedback:
    /// - Always pairs left Han context with input (`ci:<ctxHash>:<input>`) when context exists,
    ///   so short high-frequency syllables (e.g. `shi` -> "是") are never penalized globally.
    /// - Allows an input-only key (`in:<input>`) only for phrases of at least 3 Han characters
    ///   (>= 3 syllables, >= 6 pinyin characters) so multi-syllable mistakes at sentence start can
    ///   still be learned without risking cross-context regressions on short words.
    private static func negativeHashes(prevText: String, input: String, surface: String) -> [String] {
        penaltyKeys(contextHashes(from: prevText), input: input).forSurface(surface)
    }

    private struct PenaltyKeys {
        let contextual: [String]
        let includingInput: [String]?

        func forSurface(_ surface: String) -> [String] {
            guard let includingInput else { return contextual }
            var count = 0
            for character in surface where isHanCharacter(character) {
                count += 1
                if count == 3 { return includingInput }
            }
            return contextual
        }
    }

    private static func penaltyKeys(_ contexts: [ContextKey], input: String) -> PenaltyKeys {
        let norm = normalizedInput(input)
        let length = norm.count
        let valid = (1...48).contains(length)
        let keys = contexts.map { valid ? sha256Prefix("ci:" + $0.hash + ":" + norm) : $0.hash }
        let extended = valid && length >= 6 ? keys + [sha256Prefix("in:" + norm)] : nil
        return PenaltyKeys(contextual: keys, includingInput: extended)
    }

    /// Extracts trailing Han characters from `prevText` (stopping at punctuation/whitespace)
    /// and returns up to two hashed context keys (`last4` and `last2`).
    private static func contextHashes(from prevText: String) -> [ContextKey] {
        guard !prevText.isEmpty else { return [] }
        // Take the trailing contiguous Han characters before the caret.
        let tail = String(prevText.reversed().prefix(4).prefix(while: { isHanCharacter($0) }).reversed())
        guard !tail.isEmpty else { return [] }

        var result: [ContextKey] = []
        if tail.count >= 4 {
            result.append(ContextKey(hash: sha256Prefix("4:" + String(tail.suffix(4))), isShort: false))
        }
        let shortLen = min(2, tail.count)
        let shortSlice = String(tail.suffix(shortLen))
        result.append(ContextKey(hash: sha256Prefix("2:" + shortSlice), isShort: true))
        return result
    }

    /// Every candidate of a key asks with the same context and input, so
    /// their few hashes repeat; ranking a keystroke's candidates hashed them
    /// again for each one. Bounded: a full table just starts over.
    private static let hashLock = NSLock()
    nonisolated(unsafe) private static var hashes: [String: String] = [:]

    private static func sha256Prefix(_ input: String) -> String {
        hashLock.lock(); defer { hashLock.unlock() }
        if let known = hashes[input] { return known }
        let digest = SHA256.hash(data: Data(input.utf8))
        let hash = digest.prefix(8).map { String(format: "%02x", $0) }.joined()
        if hashes.count >= 256 { hashes.removeAll(keepingCapacity: true) }
        hashes[input] = hash
        return hash
    }

    private static func isHanCharacter(_ ch: Character) -> Bool {
        ch.unicodeScalars.contains { scalar in
            switch scalar.value {
            case 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF, 0x20000...0x2CEAF:
                return true
            default:
                return false
            }
        }
    }

    private func containsHan(_ text: String) -> Bool {
        text.contains(where: Self.isHanCharacter)
    }

    // MARK: Scoring & Decay

    private func compositeKey(ctxHash: String, surface: String) -> String {
        ctxHash + "\0" + surface
    }

    private func decayed(_ value: Double, elapsed: TimeInterval, halfLife: TimeInterval? = nil) -> Double {
        let hl = halfLife ?? parameters.halfLife
        guard elapsed > 0, hl > 0 else { return value }
        return value * exp(-log(2.0) * elapsed / hl)
    }

    private func recordPenaltyLocked(ctxHash: String, surface: String, weight: Double, at ts: TimeInterval) {
        let key = compositeKey(ctxHash: ctxHash, surface: surface)
        if var existing = penaltiesByKey[key] {
            let dt = max(0, ts - existing.updatedAt)
            existing.evidence = decayed(existing.evidence, elapsed: dt, halfLife: parameters.negativeHalfLife) + weight
            existing.confirmations += 1
            existing.updatedAt = ts
            penaltiesByKey[key] = existing
        } else {
            penaltiesByKey[key] = Entry(ctxHash: ctxHash, surface: surface, evidence: weight, confirmations: 1, updatedAt: ts)
        }
    }

    private func penaltyScoreLocked(ctxHash: String, surface: String, now ts: TimeInterval) -> Double {
        let key = compositeKey(ctxHash: ctxHash, surface: surface)
        guard let entry = penaltiesByKey[key] else { return 0 }
        let dt = max(0, ts - entry.updatedAt)
        let ev = decayed(entry.evidence, elapsed: dt, halfLife: parameters.negativeHalfLife)
        guard ev >= parameters.negativeMinimumEvidence else { return 0 }
        let raw = parameters.negativeWeight * log1p(ev - parameters.negativeMinimumEvidence + 1.0)
        return min(parameters.maximumPenalty, raw)
    }

    private func prunePenaltiesLocked(now ts: TimeInterval) {
        guard penaltiesByKey.count > Policy.maximumPenaltyEntries else { return }
        penaltiesByKey = strongest(penaltiesByKey, keeping: Policy.maximumPenaltyEntries, now: ts,
                                   halfLife: parameters.negativeHalfLife)
    }

    /// The `limit` entries with the most decayed evidence, cut to 7/8 of it:
    /// a full table then sorts once per many commits, not on every one
    /// (3.6 ms on the main thread in Debug when it sorted every time).
    private func strongest(_ entries: [String: Entry], keeping limit: Int, now ts: TimeInterval,
                           halfLife: TimeInterval) -> [String: Entry] {
        let ranked = entries.map { (key: $0.key, value: $0.value,
                                    score: decayed($0.value.evidence, elapsed: max(0, ts - $0.value.updatedAt), halfLife: halfLife)) }
            .sorted { $0.score > $1.score }
        return Dictionary(uniqueKeysWithValues: ranked.prefix(limit - limit / 8).map { ($0.key, $0.value) })
    }

    private func recordLocked(ctxHash: String, surface: String, weight: Double, at ts: TimeInterval) {
        let key = compositeKey(ctxHash: ctxHash, surface: surface)
        if var existing = entriesByKey[key] {
            let dt = max(0, ts - existing.updatedAt)
            let prevEvidence = existing.evidence
            let newEvidence = decayed(prevEvidence, elapsed: dt) + weight
            existing.evidence = newEvidence
            existing.confirmations += 1
            existing.updatedAt = ts
            entriesByKey[key] = existing
            totalEvidenceByContext[ctxHash] = max(0, (totalEvidenceByContext[ctxHash] ?? 0) - prevEvidence) + newEvidence
        } else {
            // A single observation cannot affect ranking. Keep just its fingerprint
            // until the next confirmation, then include both (decayed) weights.
            var evidence = weight
            var confirmations = 1
            if parameters.minimumSelections > 1 {
                guard let first = firstHits.observe(key, weight: weight, at: ts) else { return }
                evidence += decayed(first.weight, elapsed: ts - first.at)
                confirmations = 2
            }
            entriesByKey[key] = Entry(ctxHash: ctxHash, surface: surface, evidence: evidence,
                                      confirmations: confirmations, updatedAt: ts)
            totalEvidenceByContext[ctxHash, default: 0] += evidence
        }
    }

    private func scoreLocked(ctxHash: String, surface: String, now ts: TimeInterval) -> Double {
        let key = compositeKey(ctxHash: ctxHash, surface: surface)
        guard let entry = entriesByKey[key],
              entry.confirmations >= parameters.minimumSelections else {
            return 0
        }
        let dt = max(0, ts - entry.updatedAt)
        let ev = decayed(entry.evidence, elapsed: dt)
        guard ev > 0.05 else { return 0 }
        let totalCtx = max(ev, totalEvidenceByContext[ctxHash] ?? ev)
        // Shrink sparse contexts toward 0 via priorMass (mirrors CandidatePreferenceMemory).
        let confidence = totalCtx / (totalCtx + parameters.priorMass)
        let raw = parameters.contextWeight * log1p(ev) * confidence
        return min(parameters.maximumBonus, raw)
    }

    private func pruneLocked(now ts: TimeInterval) {
        guard entriesByKey.count > Policy.maximumEntries else { return }
        entriesByKey = strongest(entriesByKey, keeping: Policy.maximumEntries, now: ts, halfLife: parameters.halfLife)
        rebuildContextTotalsLocked()
    }

    private func rebuildContextTotalsLocked() {
        var totals: [String: Double] = [:]
        for entry in entriesByKey.values {
            totals[entry.ctxHash, default: 0] += entry.evidence
        }
        totalEvidenceByContext = totals
    }

    // MARK: Lazy Persistence (coalesced background writes)

    private func ensureLoadedLocked() {
        guard !loaded else { return }
        loaded = true
        guard let url = fileURL else { return }
        let archive: Archive
        do {
            let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
            guard let size = attrs[.size] as? Int, size <= Policy.maximumFileBytes else {
                preserveArchive = true
                return
            }
            let data = try Data(contentsOf: url)
            archive = try JSONDecoder().decode(Archive.self, from: data)
            guard archive.version == 1 else { preserveArchive = true; return }
        } catch CocoaError.fileReadNoSuchFile {
            return
        } catch {
            // Never replace an unreadable learning file with a fresh empty cache.
            preserveArchive = true
            return
        }
        if let packed = archive.firstHits { firstHits.load(packed) }
        // Keep legacy singletons in place. A second observation upgrades them
        // through the normal update path without losing their original timestamp.
        lastResetID = archive.resetID
        adopted = archive.adopted == true
        entriesByKey.removeAll(keepingCapacity: true)
        penaltiesByKey.removeAll(keepingCapacity: true)
        for entry in archive.entries.prefix(Policy.maximumEntries) {
            entriesByKey[compositeKey(ctxHash: entry.ctxHash, surface: entry.surface)] = entry
        }
        for entry in (archive.penalties ?? []).prefix(Policy.maximumPenaltyEntries) {
            penaltiesByKey[compositeKey(ctxHash: entry.ctxHash, surface: entry.surface)] = entry
        }
        rebuildContextTotalsLocked()
    }

    private struct Snapshot {
        var archive: Archive
        let history: ChineseCollocationHistory
    }

    private func makeArchiveSnapshotLocked() -> Snapshot? {
        guard dirty, fileURL != nil, !preserveArchive else { return nil }
        return Snapshot(archive: Archive(
            resetID: lastResetID,
            entries: Array(entriesByKey.values),
            penalties: penaltiesByKey.isEmpty ? nil : Array(penaltiesByKey.values),
            adopted: adopted ? true : nil
        ), history: firstHits)
    }

    private func scheduleFlushLocked(immediate: Bool = false) {
        guard fileURL != nil else { return }
        pendingFlushWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.lock.lock()
            let snapshot = self.makeArchiveSnapshotLocked()
            self.dirty = false
            self.pendingFlushWork = nil
            self.lock.unlock()
            if let snapshot {
                self.writeArchiveToDisk(snapshot)
            }
        }
        pendingFlushWork = work
        if immediate {
            ioQueue.async(execute: work)
        } else {
            ioQueue.asyncAfter(deadline: .now() + Policy.writeCoalesceDelay, execute: work)
        }
    }

    private func writeArchiveToDisk(_ snapshot: Snapshot) {
        guard let url = fileURL else { return }
        let fm = FileManager.default
        try? fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = .withoutEscapingSlashes
        var archive = snapshot.archive
        // Keep the most valuable entries first for clients with the old 1,024 limit.
        let now = archive.entries.map(\.updatedAt).max() ?? 0
        archive.entries = archive.entries.map { entry in
            (entry, decayed(entry.evidence, elapsed: now - entry.updatedAt))
        }.sorted { $0.1 > $1.1 }.map { $0.0 }
        if snapshot.history.count > 0 { archive.firstHits = snapshot.history.packed() }
        while let data = try? encoder.encode(archive) {
            if data.count <= Policy.maximumFileBytes {
                try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                         withIntermediateDirectories: true)
                try? data.write(to: url, options: .atomic)
                return
            }
            // Each 12-byte record costs exactly 16 Base64 bytes. Drop the oldest
            // unconfirmed records before trimming the weakest positive entries.
            if let hits = archive.firstHits {
                let excess = data.count - Policy.maximumFileBytes
                let trim = ((excess + 15) / 16) * ChineseCollocationHistory.recordBytes
                archive.firstHits = trim >= hits.count ? nil : Data(hits.dropLast(trim))
            } else if !archive.entries.isEmpty {
                archive.entries.removeLast(max(1, archive.entries.count / 8))
            } else {
                return
            }
        }
    }
}
