import Foundation

/// Portable M9.5 S3b temporal prior for Chinese lexical candidate ranking.
///
/// Design invariants:
/// 1. **Zero extra model calls during typing**: consumes ONLY the `VimeML` scores already
///    produced by `ChineseCandidateRanking.score`, paired with an offline-precomputed table
///    of empty-context priors `lm(word | "")` bound to the active `modelVersion`.
/// 2. **Original rank protection (`plainPlace > 0`)**: never boosts candidates already at
///    Rime `plainPlace == 0`, nine-key initials, or multi-word sentence slots; effective
///    bonus is capped at `min(cap * w, placePenalty * Double(plainPlace))`.
/// 3. **Context-supported lift (`S3b`, `PMI_lift > 0.25`)**: requires non-empty left context
///    and positive relative context lift `(lm(fest|ctx) - p0(fest)) - (lm(top0|ctx) - p0(top0))`.
/// 4. **Fail-closed safety**: gracefully yields empty bonuses when disabled, model is off or
///    timed out, model version mismatches, date is outside the table's valid UTC+8 span,
///    candidates or empty-context priors are missing, or external resource data is corrupted.
/// 5. **Platform portability**: pure Swift + `Foundation` only, zero UIKit/AppKit/ICU
///    calendar calls at runtime (fixed UTC+8 epoch-day integer arithmetic).
nonisolated struct ChineseTemporalPrior: Sendable, Equatable {

    /// Portable offline resource table (JSON-decodable or compiled-in via `.bundledDefault`).
    struct Table: Codable, Sendable, Equatable {
        static let supportedSchemaVersion = 1
        /// Unix day index of `2020-01-01 00:00:00 UTC` (`18262 * 86400 == 1_577_836_800`).
        static let epochUnixDay: Int64 = 18_262

        let schemaVersion: Int
        let modelVersion: String
        let validFromEpochDay: UInt16
        let validThroughEpochDay: UInt16
        let utcOffsetSeconds: Int
        let beforeDays: Int
        let afterDays: Int
        let cap: Double
        let liftThreshold: Double
        /// Sorted ascending `UInt16` days since `2020-01-01` (UTC+8) per event key.
        let anchors: [String: [UInt16]]
        /// Curated `plainPlace > 0` whitelist word -> event key.
        let wordEvents: [String: String]
        /// Offline precomputed `lm(word | "")` for whitelist words and their Rime competitors.
        let emptyPriors: [String: Double]

        init(
            schemaVersion: Int = Self.supportedSchemaVersion,
            modelVersion: String,
            validFromEpochDay: UInt16,
            validThroughEpochDay: UInt16,
            utcOffsetSeconds: Int = 28_800,
            beforeDays: Int = 15,
            afterDays: Int = 3,
            cap: Double = 1.0,
            liftThreshold: Double = 0.25,
            anchors: [String: [UInt16]],
            wordEvents: [String: String],
            emptyPriors: [String: Double]
        ) {
            self.schemaVersion = schemaVersion
            self.modelVersion = modelVersion
            self.validFromEpochDay = validFromEpochDay
            self.validThroughEpochDay = validThroughEpochDay
            self.utcOffsetSeconds = utcOffsetSeconds
            self.beforeDays = beforeDays
            self.afterDays = afterDays
            self.cap = cap
            self.liftThreshold = liftThreshold
            self.anchors = anchors
            self.wordEvents = wordEvents
            self.emptyPriors = emptyPriors
        }

        /// Structural integrity check ensuring corrupted or unsupported tables fail closed.
        var isValid: Bool {
            guard schemaVersion == Self.supportedSchemaVersion,
                  !modelVersion.isEmpty,
                  validFromEpochDay <= validThroughEpochDay,
                  beforeDays >= 0,
                  afterDays >= 0,
                  cap.isFinite, cap >= 0,
                  liftThreshold.isFinite,
                  (-50400...50400).contains(utcOffsetSeconds)
            else { return false }

            for (_, days) in anchors {
                if days.count > 1 {
                    for i in 1..<days.count where days[i] < days[i - 1] {
                        return false
                    }
                }
            }
            for (_, prior) in emptyPriors where !prior.isFinite {
                return false
            }
            return true
        }

        /// Fail-closed JSON loader for external/updated resource bundles.
        static func decode(from data: Data) -> Table? {
            guard let table = try? JSONDecoder().decode(Table.self, from: data),
                  table.isValid
            else { return nil }
            return table
        }
    }

    /// Diagnostic reason when no temporal bonus is applied.
    enum FallbackReason: String, Sendable, Equatable {
        case disabled
        case invalidTable
        case modelUnavailable
        case modelVersionMismatch
        case emptyContext
        case sentenceComposition
        case expiredDate
        case noWhitelistCandidate
        case missingCompetitorSlot
        case missingCompetitorPrior
        case missingFestivalPrior
        case outOfWindow
        case insufficientContextLift
    }

    /// Lightweight, Rime-independent candidate descriptor for portable evaluation.
    struct CandidateSlot: Sendable, Equatable {
        let index: Int
        let text: String
        let plainPlace: Int
        let isSentence: Bool
        let isInitials: Bool
        let modelScore: Double

        init(
            index: Int,
            text: String,
            plainPlace: Int,
            isSentence: Bool = false,
            isInitials: Bool = false,
            modelScore: Double
        ) {
            self.index = index
            self.text = text
            self.plainPlace = plainPlace
            self.isSentence = isSentence
            self.isInitials = isInitials
            self.modelScore = modelScore
        }
    }

    /// Evaluation result carrying independent additive bonuses and diagnostic metadata.
    struct Evaluation: Sendable, Equatable {
        let bonuses: [Int: Double]
        let activeEpochDay: Int64?
        let fallbackReason: FallbackReason?

        init(bonuses: [Int: Double], activeEpochDay: Int64? = nil, fallbackReason: FallbackReason? = nil) {
            self.bonuses = bonuses
            self.activeEpochDay = activeEpochDay
            self.fallbackReason = fallbackReason
        }

        static let empty = Evaluation(bonuses: [:], activeEpochDay: nil, fallbackReason: nil)
    }

    static let bundled = ChineseTemporalPrior()
    static let manifestDigest = "424bd916e726849fbf915cdb0637cdc987fac3fd03f610327bbdb600b5478576"
    let table: Table
    let isEnabled: Bool
    /// Precomputed once at initialization so hot-path `evaluate` is O(k) without rescanning `table`.
    let isTableValid: Bool

    init(table: Table = .bundledDefault, isEnabled: Bool = true) {
        self.table = table
        self.isEnabled = isEnabled
        self.isTableValid = table.isValid
    }

    /// Fail-closed initializer from external JSON resource data.
    init?(resourceData: Data, isEnabled: Bool = true) {
        guard let decoded = Table.decode(from: resourceData) else { return nil }
        self.table = decoded
        self.isEnabled = isEnabled
        self.isTableValid = true
    }

    /// Pure integer UTC+8 epoch-day conversion (`2020-01-01 == 0`). Zero ICU/Calendar dependency.
    static func epochDay(for date: Date, utcOffsetSeconds: Int = 28_800) -> Int64? {
        let shifted = date.timeIntervalSince1970 + Double(utcOffsetSeconds)
        guard shifted.isFinite else { return nil }
        let unixDays = floor(shifted / 86_400.0)
        guard unixDays >= Double(Int64.min / 2), unixDays <= Double(Int64.max / 2) else { return nil }
        return Int64(unixDays) - Table.epochUnixDay
    }

    /// Signed day offset `queryDay - nearestAnchorDay` across year boundaries, or `nil` if expired/unknown.
    func nearestOffset(event: String, epochDay: Int64) -> Int? {
        guard isTableValid,
              epochDay >= Int64(table.validFromEpochDay),
              epochDay <= Int64(table.validThroughEpochDay),
              let arr = table.anchors[event],
              !arr.isEmpty
        else { return nil }

        let target = UInt16(epochDay)
        var lo = 0
        var hi = arr.count
        while lo < hi {
            let mid = lo + (hi - lo) / 2
            if arr[mid] < target {
                lo = mid + 1
            } else {
                hi = mid
            }
        }

        var bestAnchor = arr[min(lo, arr.count - 1)]
        var bestDist = abs(Int(epochDay) - Int(bestAnchor))
        if lo > 0 {
            let prev = arr[lo - 1]
            let prevDist = abs(Int(epochDay) - Int(prev))
            if prevDist < bestDist {
                bestAnchor = prev
                bestDist = prevDist
            }
        }
        return Int(epochDay) - Int(bestAnchor)
    }

    /// Asymmetric trapezoidal window weight:
    /// `[-beforeDays, 0]` linear `0.25 -> 1.0`, `(0, afterDays]` linear `1.0 -> 0.25`, else `0.0`.
    func windowWeight(offset: Int) -> Double {
        let before = table.beforeDays
        let after = table.afterDays
        if offset == 0 { return 1.0 }
        if offset < 0 {
            guard before > 0, offset >= -before else { return 0.0 }
            return 0.25 + 0.75 * Double(offset + before) / Double(before)
        } else {
            guard after > 0, offset <= after else { return 0.0 }
            return 1.0 - 0.75 * Double(offset) / Double(after)
        }
    }

    /// Convenience helper: active window weight for `(event, date)` (`0.0` when expired or out of window).
    func activeWeight(event: String, date: Date) -> Double {
        guard let day = Self.epochDay(for: date, utcOffsetSeconds: table.utcOffsetSeconds),
              let offset = nearestOffset(event: event, epochDay: day)
        else { return 0.0 }
        return windowWeight(offset: offset)
    }

    /// Portable S3b evaluation over already-scored slots (zero model calls).
    func evaluate(
        slots: [CandidateSlot],
        context: String,
        modelVersion: String?,
        date: Date,
        placePenalty: Double = 1.0
    ) -> Evaluation {
        guard isEnabled else {
            return Evaluation(bonuses: [:], activeEpochDay: nil, fallbackReason: .disabled)
        }
        guard isTableValid else {
            return Evaluation(bonuses: [:], activeEpochDay: nil, fallbackReason: .invalidTable)
        }
        guard !slots.isEmpty, slots.allSatisfy({ $0.modelScore.isFinite }) else {
            return Evaluation(bonuses: [:], activeEpochDay: nil, fallbackReason: .modelUnavailable)
        }
        guard let modelVersion, modelVersion == table.modelVersion else {
            return Evaluation(bonuses: [:], activeEpochDay: nil, fallbackReason: .modelVersionMismatch)
        }
        // S3b guardrail: require non-empty context (ignore whitespace-only strings).
        guard context.contains(where: { !$0.isWhitespace && !$0.isNewline }) else {
            return Evaluation(bonuses: [:], activeEpochDay: nil, fallbackReason: .emptyContext)
        }
        // Restrict strictly to word-level lexical competition (never distort multi-word sentences).
        guard !slots.contains(where: { $0.isSentence }) else {
            return Evaluation(bonuses: [:], activeEpochDay: nil, fallbackReason: .sentenceComposition)
        }
        // Expiration guard: strictly within [validFromEpochDay, validThroughEpochDay].
        guard let day = Self.epochDay(for: date, utcOffsetSeconds: table.utcOffsetSeconds),
              day >= Int64(table.validFromEpochDay),
              day <= Int64(table.validThroughEpochDay)
        else {
            return Evaluation(bonuses: [:], activeEpochDay: nil, fallbackReason: .expiredDate)
        }

        // Fast-path scan: find plainPlace == 0 competitor and any plainPlace > 0 whitelist hits.
        var top0: CandidateSlot?
        var hasWhitelistHit = false
        for slot in slots {
            if slot.isInitials { continue }
            if slot.plainPlace == 0 && top0 == nil {
                top0 = slot
            } else if slot.plainPlace > 0 && table.wordEvents[slot.text] != nil {
                hasWhitelistHit = true
            }
        }
        guard hasWhitelistHit else {
            return Evaluation(bonuses: [:], activeEpochDay: day, fallbackReason: .noWhitelistCandidate)
        }
        guard let competitor = top0 else {
            return Evaluation(bonuses: [:], activeEpochDay: day, fallbackReason: .missingCompetitorSlot)
        }
        guard let p0Top0 = table.emptyPriors[competitor.text], p0Top0.isFinite else {
            return Evaluation(bonuses: [:], activeEpochDay: day, fallbackReason: .missingCompetitorPrior)
        }

        var bonuses: [Int: Double] = [:]
        var lastRejection: FallbackReason?
        let effectivePenalty = max(0.0, placePenalty)

        for slot in slots {
            // Hard guardrail: strictly plainPlace > 0, never initials, never place 0.
            guard !slot.isInitials, slot.plainPlace > 0,
                  let event = table.wordEvents[slot.text]
            else { continue }

            guard let offset = nearestOffset(event: event, epochDay: day) else {
                lastRejection = .outOfWindow
                continue
            }
            let w = windowWeight(offset: offset)
            guard w > 0.0 else {
                lastRejection = .outOfWindow
                continue
            }
            guard let p0Fest = table.emptyPriors[slot.text], p0Fest.isFinite else {
                lastRejection = .missingFestivalPrior
                continue
            }
            // S3b context lift: PMI_lift = (lm(fest|ctx) - lm(fest|"")) - (lm(top0|ctx) - lm(top0|""))
            let pmiLift = (slot.modelScore - p0Fest) - (competitor.modelScore - p0Top0)
            guard pmiLift > table.liftThreshold else {
                lastRejection = .insufficientContextLift
                continue
            }
            let capped = min(table.cap * w, effectivePenalty * Double(slot.plainPlace))
            if capped > 0.0 {
                bonuses[slot.index] = capped
            }
        }

        return Evaluation(
            bonuses: bonuses,
            activeEpochDay: day,
            fallbackReason: bonuses.isEmpty ? (lastRejection ?? .noWhitelistCandidate) : nil
        )
    }

    /// Direct VimeCore adapter for `ChineseCandidateRanking.Slots` and `RimeCandidate`.
    func evaluate(
        candidates: [RimeCandidate],
        slots: ChineseCandidateRanking.Slots,
        scores: [Double]?,
        context: String,
        modelVersion: String?,
        date: Date,
        placePenalty: Double = ChineseCandidateRanking.placePenalty
    ) -> Evaluation {
        guard isEnabled else {
            return Evaluation(bonuses: [:], activeEpochDay: nil, fallbackReason: .disabled)
        }
        guard let scores, scores.count == slots.count, !scores.isEmpty else {
            return Evaluation(bonuses: [:], activeEpochDay: nil, fallbackReason: .modelUnavailable)
        }
        guard !slots.abbreviated else { return .empty }
        guard slots.sentences.isEmpty else {
            return Evaluation(bonuses: [:], activeEpochDay: nil, fallbackReason: .sentenceComposition)
        }
        // Quick O(k) pre-filter before constructing CandidateSlot array.
        var anyWhitelist = false
        for idx in slots.others where !slots.initials.contains(idx) {
            if candidates.indices.contains(idx), table.wordEvents[candidates[idx].genuine] != nil {
                anyWhitelist = true
                break
            }
        }
        guard anyWhitelist else {
            return Evaluation(bonuses: [:], activeEpochDay: nil, fallbackReason: .noWhitelistCandidate)
        }

        var mapped: [CandidateSlot] = []
        mapped.reserveCapacity(slots.others.count)
        var plainPlace = 0
        for (i, idx) in slots.others.enumerated() {
            guard candidates.indices.contains(idx) else { continue }
            let isInit = slots.initials.contains(idx)
            let pp = isInit ? -1 : plainPlace
            if !isInit { plainPlace += 1 }
            mapped.append(CandidateSlot(
                index: idx,
                text: candidates[idx].genuine,
                plainPlace: pp,
                isSentence: false,
                isInitials: isInit,
                modelScore: scores[i]
            ))
        }
        return evaluate(
            slots: mapped,
            context: context,
            modelVersion: modelVersion,
            date: date,
            placePenalty: placePenalty
        )
    }
}
