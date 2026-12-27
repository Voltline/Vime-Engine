import Foundation

/// The user's interest direction for the semantic nomination trial, kept as
/// sums of table directions: no word, sentence or key is stored.
///
/// Within one day it is the equal-weight profile P2.3b validated: the unit
/// sum of the confirmed words' directions. Each day then counts as one
/// direction of weight min(1, words / `fullDay`), so a single day of an
/// unusual topic weighs at most as much as any other day. Older days fade
/// with a `halfLife`-day half-life. Until `fullDay` words have been learned
/// (P2.3b's eight), and once the faded weight of all days falls below
/// `minimumEvidence` (about two months unused), there is no profile and
/// nothing is nominated.
/// The day cap and half-life are conservative defaults, not tuned results.
nonisolated struct ChineseSemanticProfile: Codable, Equatable, Sendable {
    static let fullDay = 8.0
    static let halfLife = 30.0
    static let minimumEvidence = 0.25

    /// The table fingerprint the sums belong to; another table resets them.
    var fingerprint: Data
    private(set) var past: [Float]
    private(set) var pastWeight = 0.0
    private(set) var today: [Float]
    private(set) var todayCount = 0
    /// Words learned since the profile began, for the cold start.
    private(set) var words = 0
    private(set) var day: Int

    init(fingerprint: Data, day: Int) {
        self.fingerprint = fingerprint
        past = Array(repeating: 0, count: ChineseSemanticTable.dimensions)
        today = past
        self.day = day
    }

    fileprivate var validSnapshot: Bool {
        // The persisted day comes from a calendar, and every confirmation
        // contributes at most one unit to a component of the daily sum.
        guard Int32(exactly: day) != nil, todayCount >= 0, words >= todayCount, words < Int.max,
              pastWeight.isFinite, pastWeight >= 0, pastWeight <= Double(words),
              past.count == ChineseSemanticTable.dimensions, today.count == past.count else { return false }
        return today.allSatisfy { $0.isFinite && abs($0) <= Float(todayCount) }
            && past.allSatisfy { $0.isFinite && abs($0) <= Float(words) }
    }

    var isEmpty: Bool { pastWeight == 0 && todayCount == 0 }

    private static func unit(_ v: [Float]) -> [Float]? {
        let norm = v.reduce(Float(0)) { $0 + $1 * $1 }.squareRoot()
        return norm.isFinite && norm > 1e-10 ? v.map { $0 / norm } : nil
    }

    private static func decay(_ days: Int) -> Double { days > 0 ? pow(0.5, Double(days) / halfLife) : 1 }

    private var todayWeight: Double { min(1, Double(todayCount) / Self.fullDay) }

    /// Folds finished days into the past when `now` is a later day.
    private mutating func roll(to now: Int) {
        guard now > day else { return }
        let delta = now.subtractingReportingOverflow(day)
        let decay = Self.decay(delta.overflow ? Int.max : delta.partialValue)
        let fade = Float(decay)
        past = past.map { $0 * fade }
        pastWeight *= decay
        if let direction = Self.unit(today) {
            let weight = Float(todayWeight) * Float(decay)
            past = zip(past, direction).map { $0 + $1 * weight }
            pastWeight += todayWeight * decay
        }
        today = Array(repeating: 0, count: today.count)
        todayCount = 0
        day = now
    }

    /// Adds one confirmed word's direction on day `now`; a day before the
    /// current one (the clock moved back) counts as the current one.
    mutating func learn(_ direction: [Float], day now: Int) {
        guard direction.count == today.count, let unit = Self.unit(direction),
              words < Int.max, todayCount < Int.max else { return }
        roll(to: now)
        today = zip(today, unit).map(+)
        todayCount += 1
        words += 1
    }

    /// The profile direction on day `now`, or nil while evidence is short.
    func direction(day now: Int) -> [Float]? {
        var copy = self
        copy.roll(to: now)
        let todayDirection = Self.unit(copy.today)
        let evidence = copy.pastWeight + (todayDirection == nil ? 0 : copy.todayWeight)
        guard Double(copy.words) >= Self.fullDay, evidence >= Self.minimumEvidence else { return nil }
        let weight = Float(copy.todayWeight)
        var sum = copy.past
        if let todayDirection { sum = zip(sum, todayDirection).map { $0 + $1 * weight } }
        return Self.unit(sum)
    }

    /// Calendar day number of `date`, in the device's time zone.
    static func dayNumber(_ date: Date = Date(), calendar: Calendar = .current) -> Int {
        let start = calendar.startOfDay(for: date)
        return Int((start.timeIntervalSince1970 + Double(calendar.timeZone.secondsFromGMT(for: start))) / 86400)
    }
}

/// Where the profile lives: the keyboard's preference store, beside the
/// other options' state. Not part of settings backups; a learning reset or
/// `clear(in:)` removes it and nothing else.
nonisolated enum ChineseSemanticProfileStore {
    static let key = "m8.semantic.profile.v1"

    static func load(from defaults: UserDefaults, fingerprint: Data, day: Int) -> ChineseSemanticProfile {
        loadForUpdate(from: defaults, fingerprint: fingerprint, day: day)
            ?? ChineseSemanticProfile(fingerprint: fingerprint, day: day)
    }

    /// Missing data or a new table starts a fresh profile. Leave unreadable
    /// state intact until an explicit clear, just as for spelling habits.
    static func loadForUpdate(from defaults: UserDefaults, fingerprint: Data, day: Int) -> ChineseSemanticProfile? {
        if let data = defaults.data(forKey: key) {
            guard let profile = try? JSONDecoder().decode(ChineseSemanticProfile.self, from: data),
                  profile.validSnapshot else { return nil }
            if profile.fingerprint == fingerprint { return profile }
        }
        return ChineseSemanticProfile(fingerprint: fingerprint, day: day)
    }

    static func save(_ profile: ChineseSemanticProfile, to defaults: UserDefaults) {
        if let data = try? JSONEncoder().encode(profile) { defaults.set(data, forKey: key) }
    }

    static func clear(in defaults: UserDefaults) { defaults.removeObject(forKey: key) }
}
