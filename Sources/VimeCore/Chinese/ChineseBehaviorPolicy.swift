/// Session-local limits for the letter layout. No raw keys leave the session.
/// The model supplies decisions only; candidate identities stay with the engine.
nonisolated enum ChineseSearchBudget: Sendable {
    case standard, reusePool, rescoreTail
}

nonisolated enum ChineseCorrectionKind: Sendable {
    case spelling, sentence
}

struct ChineseBehaviorFeatures {
    let keyCount: Int
    let syllableCount: Int
    let fullSyllables: Bool
    let initialsOnly: Bool

    init?(letters: String, preedit: String) {
        guard !letters.isEmpty, letters.utf8.allSatisfy({ (97...122).contains($0) }) else { return nil }
        keyCount = letters.utf8.count
        syllableCount = RimeEngine.syllableCount(preedit)
        fullSyllables = ChineseSentenceGeneration.isFullSyllables(letters)
        initialsOnly = !fullSyllables && syllableCount == keyCount
    }
}

@MainActor protocol ChineseBehaviorPolicy: AnyObject {
    func searchBudget(for features: ChineseBehaviorFeatures) -> ChineseSearchBudget
    func deferSuggestion(_ kind: ChineseCorrectionKind, position: Int, features: ChineseBehaviorFeatures) -> Bool
}

extension ChineseCandidateList {
    /// Move at most one suggestion beyond the first three. A lead and the
    /// remaining candidates keep their identity and relative order.
    static func deferBackSuggestion(_ slots: inout [Slot], shouldDefer: (Int, Int) -> Bool) {
        guard slots.count >= 4 else { return }
        for index in 1...2 {
            if case .correction(let source) = slots[index], shouldDefer(source, index) {
                let moved = slots.remove(at: index)
                slots.insert(moved, at: 3)
                return
            }
        }
    }
}

extension ChineseSentenceGeneration {
    /// A reserve can only fill an unused alternative slot. The original
    /// decision, including a protected lead or a decision to abstain from
    /// promotion, is never reranked against the new entries.
    static func supplement(_ baseline: Decision?, pool: [Pooled], reserve: [Pooled],
                           lead: String) -> Decision? {
        let kept = baseline?.candidates ?? []
        guard kept.count < maxShown, let reference = pool.max(by: { $0.total < $1.total }),
              pool.contains(where: { $0.text == lead }) else { return baseline }
        // Keep the existing LM-only secondary floor on the LM scale.
        // Extra task results must also clear the unified secondary floor.
        let seen = Set(kept.map(\.text) + [lead])
        let eligible = (pool + reserve).filter { entry in
            entry.generated && !seen.contains(entry.text) && entry.total.isFinite &&
            entry.model - reference.model >= secondaryMargin &&
            (pool.contains { $0.text == entry.text } || entry.total - reference.total >= tuning.secondaryMargin)
        }
        guard let extra = eligible.max(by: { $0.total < $1.total }) else { return baseline }
        return Decision(candidates: kept + [extra.candidate], leads: baseline?.leads ?? false)
    }
}
