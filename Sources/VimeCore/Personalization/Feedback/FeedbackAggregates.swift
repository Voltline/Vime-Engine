import CryptoKit
import Foundation

/// The only feedback state that reaches disk: decayed counts per correction
/// rule and a 64-bit sketch of how many different key strings were
/// rejected. No key string, candidate text, context or time of a single
/// event is kept.
///
/// The sketch is linear counting over a salted hash. One key string sets one
/// of 64 bits, so repeats of the same keys count once and the sketch cannot
/// be read back into key strings (every bit stands for a large share of all
/// inputs). It is rotated every `sketchDays`, keeping the previous one, so
/// old rejections fade.
public struct FeedbackAggregates: Codable, Sendable, Equatable {
    public static let version = 1

    public struct RuleStats: Codable, Sendable, Equatable {
        public var acceptedExplicit = 0.0
        public var acceptedWeak = 0.0
        public var rejectedInstance = 0.0
        public var rejectedByUndo = 0.0
        public var rejectedKeys: UInt64 = 0
        public var previousRejectedKeys: UInt64 = 0

        public init() {}

        var accepted: Double { acceptedExplicit + acceptedWeak }
        var rejected: Double { rejectedInstance + rejectedByUndo }

        /// Estimated number of different key strings rejected (linear counting).
        public var distinctRejectedKeys: Double {
            let zeros = Double((rejectedKeys | previousRejectedKeys).nonzeroBitCount)
            let empty = 64 - zeros
            return empty == 0 ? 64 * log(64.0) : -64 * log(empty / 64)
        }
    }

    public var version = FeedbackAggregates.version
    /// Random per install; never leaves the snapshot.
    public var salt: UInt64
    /// Day number (days since 1970) of the last decay.
    public var day: Int
    /// Day the current sketches started.
    public var sketchStart: Int
    public var rules: [FeedbackRule: RuleStats] = [:]
    /// Episodes that abstained, by reason. For calibration only.
    public var abstentions: [String: Double] = [:]

    public init(salt: UInt64 = UInt64.random(in: .min ... .max), day: Int) {
        self.salt = salt
        self.day = day
        self.sketchStart = day
    }

    public struct Policy: Sendable, Equatable {
        /// Counts halve over this many days.
        public var halfLifeDays = 60.0
        /// Sketches rotate after this many days.
        public var sketchDays = 90
        /// A rule needs rejections on this many different key strings...
        public var dislikeKeys = 3.0
        /// ...and accepts at most this share of its outcomes.
        public var dislikeMaxAcceptShare = 0.25

        public init() {}
    }

    /// Whether the user seems to dislike a whole rule class, not just single
    /// suggestions. Use only to show the class less often; never to change
    /// the first candidate.
    public func dislikes(_ rule: FeedbackRule, policy: Policy = Policy()) -> Bool {
        guard let stats = rules[rule] else { return false }
        let total = stats.accepted + stats.rejected
        guard total > 0, stats.distinctRejectedKeys >= policy.dislikeKeys else { return false }
        return stats.accepted / total <= policy.dislikeMaxAcceptShare
    }

    mutating func advance(to today: Int, policy: Policy) {
        if today > day {
            let factor = pow(0.5, Double(today - day) / policy.halfLifeDays)
            for rule in rules.keys {
                rules[rule]!.acceptedExplicit *= factor
                rules[rule]!.acceptedWeak *= factor
                rules[rule]!.rejectedInstance *= factor
                rules[rule]!.rejectedByUndo *= factor
            }
            for reason in abstentions.keys { abstentions[reason]! *= factor }
            day = today
        }
        if today - sketchStart >= policy.sketchDays {
            for rule in rules.keys {
                let stale = today - sketchStart >= 2 * policy.sketchDays
                rules[rule]!.previousRejectedKeys = stale ? 0 : rules[rule]!.rejectedKeys
                rules[rule]!.rejectedKeys = 0
            }
            sketchStart = today
        }
    }

    func bit(for keys: String) -> UInt64 {
        var data = withUnsafeBytes(of: salt.littleEndian) { Data($0) }
        data.append(contentsOf: Array(keys.utf8))
        let first = SHA256.hash(data: data).first(where: { _ in true }) ?? 0
        return 1 << UInt64(first & 63)
    }
}

/// Feeds attributed feedback into `FeedbackAggregates`, with the duplicate
/// protection the aggregates cannot do alone. Not thread-safe.
public final class FeedbackLearner {
    public let attributor: FeedbackAttributor
    public private(set) var aggregates: FeedbackAggregates
    public var policy: FeedbackAggregates.Policy
    private let today: () -> Int
    /// (day, outcome, keys, suggestion) already counted today. In memory only.
    private var countedToday: [String: UInt64] = [:]
    private var countedDay = Int.min

    public init(aggregates: FeedbackAggregates? = nil,
                attributor: FeedbackAttributor = FeedbackAttributor(),
                policy: FeedbackAggregates.Policy = .init(),
                today: @escaping () -> Int = { Int(Date().timeIntervalSince1970 / 86_400) }) {
        self.today = today
        self.attributor = attributor
        self.policy = policy
        self.aggregates = aggregates ?? FeedbackAggregates(day: today())
    }

    /// Feeds one event and applies what it decided; returns the decisions.
    @discardableResult
    public func record(_ event: FeedbackEvent) -> [FeedbackDecision] {
        record(event, onApplied: { _ in })
    }

    func record(_ event: FeedbackEvent, onApplied: (FeedbackDecision) -> Void) -> [FeedbackDecision] {
        let decisions = attributor.record(event)
        guard !decisions.isEmpty else { return decisions }
        let now = today()
        aggregates.advance(to: now, policy: policy)
        if now != countedDay {
            countedToday.removeAll()
            countedDay = now
        }
        for decision in decisions where apply(decision) { onApplied(decision) }
        return decisions
    }

    private func dedupeKey(_ label: FeedbackLabel) -> String {
        label.outcome.rawValue + "\u{1}" + label.keys + "\u{1}" + label.suggestion
    }

    private func apply(_ decision: FeedbackDecision) -> Bool {
        switch decision {
        case .label(let label):
            // The same keys and suggestion count once a day, whatever the episode.
            let key = dedupeKey(label)
            guard countedToday[key] == nil else { return false }
            countedToday[key] = label.episode
            var stats = aggregates.rules[label.rule] ?? .init()
            switch label.outcome {
            case .acceptedExplicit: stats.acceptedExplicit += 1
            case .acceptedWeak: stats.acceptedWeak += 1
            case .rejectedInstance, .rejectedByUndo:
                if label.outcome == .rejectedInstance { stats.rejectedInstance += 1 } else { stats.rejectedByUndo += 1 }
                stats.rejectedKeys |= aggregates.bit(for: label.keys)
            }
            aggregates.rules[label.rule] = stats
        case .retract(let label):
            let key = dedupeKey(label)
            guard countedToday[key] == label.episode, var stats = aggregates.rules[label.rule] else { return false }
            countedToday[key] = nil
            switch label.outcome {
            case .acceptedExplicit: stats.acceptedExplicit = max(0, stats.acceptedExplicit - 1)
            case .acceptedWeak: stats.acceptedWeak = max(0, stats.acceptedWeak - 1)
            case .rejectedInstance: stats.rejectedInstance = max(0, stats.rejectedInstance - 1)
            case .rejectedByUndo: stats.rejectedByUndo = max(0, stats.rejectedByUndo - 1)
            }
            aggregates.rules[label.rule] = stats
        case .abstain(let reason, _):
            aggregates.abstentions[reason.rawValue, default: 0] += 1
        }
        return true
    }
}
