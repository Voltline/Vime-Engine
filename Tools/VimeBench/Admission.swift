// Appended only to the isolated cache copy. No plaintext or on-disk trial state.
extension ChinesePersonalRankingCache {
    private struct Trial {
        let at: TimeInterval
        let evidence: Double
    }

    private func restoreTrial(_ key: String, now: TimeInterval) -> Double? {
        guard let trial = studyTrials.removeValue(forKey: key.hashValue),
              now >= trial.at, now - trial.at <= parameters.halfLife else { return nil }
        return decayed(trial.evidence, elapsed: now - trial.at)
    }

    private func retainRecent(now: TimeInterval) {
        // Compare two trim intervals at the same capacity. Only repeated entries can claim a recent slot.
        let limit = Policy.maximumEntries
        let keep = limit - (compactTrim ? 16 : limit / 8)
        let recent = entriesByKey.filter { $0.value.confirmations >= parameters.minimumSelections }
            .sorted { a, b in
                a.value.updatedAt != b.value.updatedAt ? a.value.updatedAt > b.value.updatedAt : a.key < b.key
            }.prefix(limit / 4)
        let protected = Set(recent.map { $0.key })
        let ranked = entriesByKey.map { item in
            (key: item.key, score: decayed(item.value.evidence, elapsed: max(0, now - item.value.updatedAt)))
        }.sorted { a, b in
            let x = protected.contains(a.key), y = protected.contains(b.key)
            if x != y { return x }
            return a.score != b.score ? a.score > b.score : a.key < b.key
        }
        for item in ranked.dropFirst(keep) {
            if let e = entriesByKey.removeValue(forKey: item.key), e.confirmations == 1 {
                studyTrials[item.key.hashValue] = Trial(at: e.updatedAt, evidence: e.evidence)
            }
        }
        if studyTrials.count > limit / 2 {
            let excess = studyTrials.count - limit / 2
            for item in studyTrials.sorted(by: { $0.value.at < $1.value.at }).prefix(excess) {
                studyTrials.removeValue(forKey: item.key)
            }
        }
    }
}
