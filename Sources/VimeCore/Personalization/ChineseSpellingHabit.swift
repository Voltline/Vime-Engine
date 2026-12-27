import Foundation

/// How often the user spells short, medium and long words in full, in part or
/// by initials alone. Counts fade with a 28-day half-life. Holds no keys and
/// no words, so it is stored in the preferences as is.
nonisolated struct ChineseSpellingHabit: Equatable, Sendable {
    enum Form: String, CaseIterable {
        case full = "full_pinyin", mixed = "mixed_pinyin", initials = "abbreviated"

        /// The share expected of a user nothing is known about.
        var prior: Double {
            switch self {
            case .full: 0.62
            case .mixed: 0.24
            case .initials: 0.14
            }
        }
    }

    private enum Policy {
        static let halfLife = 28.0, recentHalfLife = 7.0
        static let cap = 70.0, recentCap = 16.0
        static let priorStrength = 12.0
        /// Kept inputs of one length before the habit says anything.
        static let minimumEvidence = 4.0
        static let floor = 0.05
    }

    /// Inputs in one form against the other two, over a long and a recent
    /// span, so a change of habit shows soon.
    private struct Evidence: Codable, Equatable, Sendable {
        var longPos = 0.0, longNeg = 0.0, shortPos = 0.0, shortNeg = 0.0
        var lastDay = 0.0
        var rawUpdates = 0

        var isValid: Bool {
            [longPos, longNeg, shortPos, shortNeg].allSatisfy { $0.isFinite && $0 >= 0 } && lastDay.isFinite && rawUpdates >= 0
        }

        private func decayed(to day: Double) -> Evidence {
            var next = self
            let elapsed = max(0, day - lastDay)
            let long = pow(0.5, elapsed / Policy.halfLife), recent = pow(0.5, elapsed / Policy.recentHalfLife)
            next.longPos *= long; next.longNeg *= long
            next.shortPos *= recent; next.shortNeg *= recent
            return next
        }

        mutating func add(_ matches: Bool, day: Double) {
            var next = decayed(to: day)
            if matches { next.longPos += 1; next.shortPos += 1 } else { next.longNeg += 1; next.shortNeg += 1 }
            let long = min(1, Policy.cap / (next.longPos + next.longNeg))
            let recent = min(1, Policy.recentCap / (next.shortPos + next.shortNeg))
            next.longPos *= long; next.longNeg *= long
            next.shortPos *= recent; next.shortNeg *= recent
            next.lastDay = max(lastDay, day)
            if next.rawUpdates < Int.max { next.rawUpdates += 1 }
            self = next
        }

        /// The share of this form, leaning to the recent span when the two disagree.
        func share(prior: Double, day: Double) -> (mean: Double, count: Double) {
            let now = decayed(to: day)
            let long = now.longPos + now.longNeg, recent = now.shortPos + now.shortNeg
            func mean(_ matches: Double, _ total: Double) -> Double {
                (Policy.priorStrength * prior + matches) / (Policy.priorStrength + total)
            }
            let whole = mean(now.longPos, long)
            guard recent >= 4 else { return (whole, long) }
            let gap = abs((now.longPos + 0.5) / (long + 1) - (now.shortPos + 0.5) / (recent + 1))
            guard gap > 0.06 else { return (whole, long) }
            let shift = min(1, (gap - 0.06) / 0.28 * min(1, (recent - 3) / 8))
            return ((1 - shift) * whole + shift * mean(now.shortPos, recent), long)
        }
    }

    /// Length, then form; both under the names they are stored by.
    private var usage: [String: [String: Evidence]] = [:]

    init() {}

    private static func length(_ syllables: Int) -> String {
        syllables <= 3 ? "short_1_3" : syllables <= 5 ? "medium_4_5" : "long_6_plus"
    }

    mutating func record(_ form: Form, syllables: Int, day: Double) {
        guard day.isFinite else { return }
        for other in Form.allCases {
            usage[Self.length(syllables), default: [:]][other.rawValue, default: Evidence()].add(other == form, day: day)
        }
    }

    /// Whether the user spells inputs of this length in `form` more than most do.
    func favors(_ form: Form, syllables: Int, day: Double) -> Bool {
        let known = usage[Self.length(syllables)] ?? [:]
        let shares = Form.allCases.map { ($0, (known[$0.rawValue] ?? Evidence()).share(prior: $0.prior, day: day)) }
        guard shares.contains(where: { $0.1.count >= Policy.minimumEvidence }) else { return false }
        let excess = shares.map { ($0.0, max(0, $0.1.mean - Policy.floor)) }
        let total = excess.reduce(0) { $0 + $1.1 }
        guard total > 0, let own = excess.first(where: { $0.0 == form })?.1 else { return false }
        return Policy.floor + (1 - Policy.floor * Double(shares.count)) * own / total > form.prior
    }

    // MARK: Storage

    private struct Archive: Codable {
        var schemaVersion = 1
        var formUsageByLength: [String: [String: Evidence]]
    }

    /// nil when the data is damaged or from a newer version.
    init?(data: Data) {
        guard let archive = try? JSONDecoder().decode(Archive.self, from: data), archive.schemaVersion == 1,
              archive.formUsageByLength.values.allSatisfy({ $0.values.allSatisfy(\.isValid) }) else { return nil }
        usage = archive.formUsageByLength
    }

    var data: Data? { try? JSONEncoder().encode(Archive(formUsageByLength: usage)) }
}
