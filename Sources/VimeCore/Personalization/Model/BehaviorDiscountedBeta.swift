import Foundation

/// Dual-scale exponentially discounted Beta statistics supporting:
/// - Pure read-only evaluation at arbitrary future timestamps (never mutates on predict).
/// - Bidirectional regime-shift conflict detection (catches both drop and recovery reversals).
/// - Effective sample capping so stale history never permanently freezes adaptation.
public struct BehaviorDiscountedBeta: Codable, Equatable, Sendable {
    public var longPos: Double
    public var longNeg: Double
    public var shortPos: Double
    public var shortNeg: Double
    public var lastDay: Double
    public var rawUpdates: Int

    public init(
        longPos: Double = 0.0,
        longNeg: Double = 0.0,
        shortPos: Double = 0.0,
        shortNeg: Double = 0.0,
        lastDay: Double = 0.0,
        rawUpdates: Int = 0
    ) {
        self.longPos = longPos
        self.longNeg = longNeg
        self.shortPos = shortPos
        self.shortNeg = shortNeg
        self.lastDay = lastDay
        self.rawUpdates = rawUpdates
    }

    public struct Posterior: Equatable, Sendable {
        public let mean: Double
        public let lowerBound: Double
        public let upperBound: Double
        public let effectiveN: Double
        public let conflictScore: Double
    }

    /// Validates all fields are finite and non-negative.
    public func validate() throws {
        let values = [longPos, longNeg, shortPos, shortNeg, lastDay]
        guard values.allSatisfy(\.isFinite) else {
            throw BehaviorSnapshotError.corruptedNumbers
        }
        guard longPos >= 0.0, longNeg >= 0.0, shortPos >= 0.0, shortNeg >= 0.0, rawUpdates >= 0 else {
            throw BehaviorSnapshotError.negativeCounts
        }
    }

    /// Pure non-mutating decayed counts at `nowDays`.
    public func decayedCounts(
        at nowDays: Double,
        longHalfLifeDays: Double,
        shortHalfLifeDays: Double
    ) -> (longPos: Double, longNeg: Double, shortPos: Double, shortNeg: Double) {
        guard nowDays.isFinite else {
            return (longPos, longNeg, shortPos, shortNeg)
        }
        let dt = max(0.0, nowDays - lastDay)
        guard dt > 0.0 else {
            return (longPos, longNeg, shortPos, shortNeg)
        }
        let gLong = pow(0.5, dt / max(longHalfLifeDays, 1e-6))
        let gShort = pow(0.5, dt / max(shortHalfLifeDays, 1e-6))
        return (
            longPos * gLong,
            longNeg * gLong,
            shortPos * gShort,
            shortNeg * gShort
        )
    }

    /// Mutating update with exponential decay and effective sample capping.
    public mutating func update(
        positive: Double,
        negative: Double,
        at nowDays: Double,
        longHalfLifeDays: Double,
        shortHalfLifeDays: Double,
        longCap: Double,
        shortCap: Double
    ) {
        guard positive.isFinite, negative.isFinite, nowDays.isFinite else { return }
        let pos = max(0.0, positive)
        let neg = max(0.0, negative)
        guard pos > 0.0 || neg > 0.0 else { return }

        if rawUpdates > 0 {
            let d = decayedCounts(
                at: nowDays,
                longHalfLifeDays: longHalfLifeDays,
                shortHalfLifeDays: shortHalfLifeDays
            )
            longPos = d.longPos
            longNeg = d.longNeg
            shortPos = d.shortPos
            shortNeg = d.shortNeg
        }
        lastDay = max(lastDay, nowDays)

        longPos += pos
        longNeg += neg
        shortPos += pos
        shortNeg += neg

        let longTotal = longPos + longNeg
        if longTotal > longCap && longCap > 0.0 {
            let scale = longCap / longTotal
            longPos *= scale
            longNeg *= scale
        }
        let shortTotal = shortPos + shortNeg
        if shortTotal > shortCap && shortCap > 0.0 {
            let scale = shortCap / shortTotal
            shortPos *= scale
            shortNeg *= scale
        }
        rawUpdates += 1
    }

    /// Pure non-mutating posterior evaluation at `nowDays`.
    public func posterior(
        priorAlpha: Double,
        priorBeta: Double,
        at nowDays: Double,
        longHalfLifeDays: Double,
        shortHalfLifeDays: Double,
        z: Double = 1.645
    ) -> Posterior {
        let d = decayedCounts(
            at: nowDays,
            longHalfLifeDays: longHalfLifeDays,
            shortHalfLifeDays: shortHalfLifeDays
        )
        let longN = d.longPos + d.longNeg
        let shortN = d.shortPos + d.shortNeg

        let longStats = Self.normalApproxBeta(
            alpha: priorAlpha + d.longPos,
            beta: priorBeta + d.longNeg,
            z: z
        )

        guard shortN >= 4.0, longN > 0.0 else {
            return Posterior(
                mean: longStats.mean,
                lowerBound: longStats.lcb,
                upperBound: longStats.ucb,
                effectiveN: longN,
                conflictScore: 0.0
            )
        }

        // Compare lightly-smoothed empirical rates so strong prior shrinkage on the
        // smaller short window never generates a false conflict when both windows agree.
        let empLong = (d.longPos + 0.5) / (longN + 1.0)
        let empShort = (d.shortPos + 0.5) / (shortN + 1.0)
        let diff = abs(empLong - empShort)
        guard diff > 0.06 else {
            return Posterior(
                mean: longStats.mean,
                lowerBound: longStats.lcb,
                upperBound: longStats.ucb,
                effectiveN: longN,
                conflictScore: 0.0
            )
        }

        let shortStats = Self.normalApproxBeta(
            alpha: priorAlpha + d.shortPos,
            beta: priorBeta + d.shortNeg,
            z: z
        )
        let shortWeight = min(1.0, (shortN - 3.0) / 8.0)
        let conflict = min(1.0, ((diff - 0.06) / 0.28) * shortWeight)

        let mean = (1.0 - conflict) * longStats.mean + conflict * shortStats.mean
        let lcb = (1.0 - conflict) * longStats.lcb + conflict * shortStats.lcb
        let ucb = (1.0 - conflict) * longStats.ucb + conflict * shortStats.ucb
        return Posterior(
            mean: mean,
            lowerBound: lcb,
            upperBound: ucb,
            effectiveN: longN,
            conflictScore: conflict
        )
    }

    private static func normalApproxBeta(
        alpha: Double,
        beta: Double,
        z: Double
    ) -> (mean: Double, lcb: Double, ucb: Double) {
        let total = alpha + beta
        guard total > 0.0 else { return (0.5, 0.0, 1.0) }
        let mean = alpha / total
        let variance = (alpha * beta) / (total * total * (total + 1.0))
        let sd = sqrt(max(variance, 0.0))
        return (
            mean,
            max(0.0, mean - z * sd),
            min(1.0, mean + z * sd)
        )
    }
}
