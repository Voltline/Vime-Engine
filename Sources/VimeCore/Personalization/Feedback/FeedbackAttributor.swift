import Foundation

/// What a suggestion's fate says about it.
public enum FeedbackOutcome: String, Codable, Sendable, Equatable, CaseIterable {
    /// Tapped while it had been on screen long enough to be seen.
    case acceptedExplicit
    /// Led the list, had been seen, and Space took it without waiting.
    case acceptedWeak
    /// Stood above the reading as typed, had been seen, and the user tapped that reading.
    case rejectedInstance
    /// Accepted, then deleted whole and retyped with the same keys for the reading as typed.
    case rejectedByUndo
}

/// One attributed outcome. `keys` and `suggestion` stay in memory; the
/// aggregates keep only counts and a salted sketch of `keys`.
public struct FeedbackLabel: Sendable, Equatable {
    public var outcome: FeedbackOutcome
    public var rule: FeedbackRule
    public var episode: UInt64
    public var keys: String
    public var suggestion: String
}

/// Why an episode taught nothing.
public enum FeedbackAbstention: String, Sendable, Equatable, CaseIterable {
    /// The client never said what was on screen.
    case missingExposure
    /// The suggestion was drawn too briefly before the choice to count as seen.
    case exposureTooShort
    /// The list was rebuilt just before the tap: the finger may have hit a moved item.
    case listJustChanged
    /// Space came before the final list; what it took may never have been on screen.
    case spaceWaited
    /// Return committed the letters: the user wanted letters or rejected every reading.
    case rawLetters
    /// The suggestion above the choice was not on screen.
    case suggestionNotSeen
    /// After undoing an accepted suggestion the user typed different keys: a new wording.
    case rewordedAfterUndo
    /// After undoing an accepted suggestion the same keys led to another choice.
    case otherChoiceAfterUndo
    /// The composition moved to another text field.
    case fieldChanged
    /// The composition ended without a commit.
    case abandoned
}

public enum FeedbackDecision: Sendable, Equatable {
    case label(FeedbackLabel)
    /// A label given earlier no longer holds (an accept the user undid).
    case retract(FeedbackLabel)
    case abstain(FeedbackAbstention, episode: UInt64)
}

/// Turns composition events into feedback labels (Personalization round 2,
/// P0). Conservative by design: every case where the user may not have seen
/// the suggestion, or may have changed their mind about the wording,
/// abstains. A label is given once per episode, outcome and suggestion;
/// replayed episodes are ignored. Not thread-safe: feed it from the
/// session's queue.
public final class FeedbackAttributor {
    public struct Policy: Sendable, Equatable {
        /// A suggestion must have been drawn this long before the choice.
        public var dwell: Int64 = 300
        /// A tap this soon after the list was rebuilt may have hit a moved item.
        public var jump: Int64 = 250
        /// Deleting a commit counts as undoing it only within this window.
        public var undoWindow: Int64 = 8_000
        /// Finished episodes remembered for replay protection.
        public var memory = 512

        public init() {}
    }

    private struct Episode {
        var field: String
        var keys = ""
        var revised = false
        var lists: [Int: (time: Int64, items: [FeedbackListItem])] = [:]
        var painted: [Int: (time: Int64, first: Int, last: Int)] = [:]
        var choice: (time: Int64, generation: Int, index: Int, via: FeedbackChoice)?
    }

    private struct Commit {
        var episode: UInt64
        var field: String
        var keys: String
        var text: String
        var time: Int64
        var deletes = 0
        var deleted = false
        var accepted: FeedbackLabel?
    }

    private struct LabelKey: Hashable {
        var outcome: FeedbackOutcome
        var episode: UInt64
        var suggestion: String
    }

    public let policy: Policy
    private var episodes: [UInt64: Episode] = [:]
    private var finished: [UInt64] = []
    private var finishedSet: Set<UInt64> = []
    private var given: Set<LabelKey> = []
    private var lastCommit: Commit?

    public init(policy: Policy = Policy()) {
        self.policy = policy
    }

    /// Feeds one event; returns what it decided, usually nothing.
    @discardableResult
    public func record(_ event: FeedbackEvent) -> [FeedbackDecision] {
        if case .deletedAfterCommit(let count) = event.kind {
            return deleted(count, at: event.time, field: event.field)
        }
        guard !finishedSet.contains(event.episode) else { return [] }
        var decisions: [FeedbackDecision] = []
        if episodes[event.episode] == nil {
            if let commit = lastCommit, !commit.deleted || commit.field != event.field { lastCommit = nil }
            episodes[event.episode] = Episode(field: event.field)
        }
        guard var episode = episodes[event.episode] else { return [] }
        if episode.field != event.field {
            finish(event.episode)
            return [.abstain(.fieldChanged, episode: event.episode)]
        }
        switch event.kind {
        case .edit(let edit, let position, let keys):
            if edit == .delete || position < episode.keys.count { episode.revised = true }
            episode.keys = keys
        case .caret:
            episode.revised = true
        case .list(let generation, let items):
            episode.lists[generation] = (event.time, items)
        case .painted(let generation, let first, let last):
            episode.painted[generation] = (event.time, first, last)
        case .choose(let generation, let index, let via):
            episode.choice = (event.time, generation, index, via)
        case .commit(let text, let coversInput):
            finish(event.episode)
            guard coversInput else {
                lastCommit = nil
                return [.abstain(.abandoned, episode: event.episode)]
            }
            decisions += committed(episode, id: event.episode, text: text, at: event.time)
            return decisions
        case .abandon:
            lastCommit = nil
            finish(event.episode)
            return [.abstain(.abandoned, episode: event.episode)]
        case .deletedAfterCommit:
            break
        }
        episodes[event.episode] = episode
        return decisions
    }

    // MARK: Episodes

    private func finish(_ id: UInt64) {
        episodes[id] = nil
        guard finishedSet.insert(id).inserted else { return }
        finished.append(id)
        if finished.count > policy.memory {
            let old = finished.removeFirst()
            finishedSet.remove(old)
            given = given.filter { $0.episode != old }
        }
    }

    private func give(_ label: FeedbackLabel) -> [FeedbackDecision] {
        let key = LabelKey(outcome: label.outcome, episode: label.episode, suggestion: label.suggestion)
        guard given.insert(key).inserted else { return [] }
        return [.label(label)]
    }

    private func committed(_ episode: Episode, id: UInt64, text: String, at time: Int64) -> [FeedbackDecision] {
        var decisions: [FeedbackDecision] = []
        var accepted: FeedbackLabel?
        if let undone = lastCommit, undone.deleted, let previous = undone.accepted, undone.field == episode.field {
            lastCommit = nil
            decisions += retyped(episode, id: id, after: undone, accepted: previous)
        } else {
            let own = attribute(episode, id: id)
            decisions += own
            for case .label(let label) in own where label.outcome == .acceptedExplicit || label.outcome == .acceptedWeak {
                accepted = label
            }
        }
        lastCommit = Commit(episode: id, field: episode.field, keys: episode.keys, text: text, time: time, accepted: accepted)
        return decisions
    }

    /// The commit after an accepted suggestion was deleted whole.
    private func retyped(_ episode: Episode, id: UInt64, after undone: Commit,
                         accepted: FeedbackLabel) -> [FeedbackDecision] {
        guard episode.keys == undone.keys, !episode.revised else {
            return [.abstain(.rewordedAfterUndo, episode: id)]
        }
        guard let choice = episode.choice, let list = episode.lists[choice.generation],
              list.items.indices.contains(choice.index), list.items[choice.index].isLiteral else {
            return [.abstain(.otherChoiceAfterUndo, episode: id)]
        }
        guard case .tap = choice.via, let drawn = episode.painted[choice.generation],
              drawn.first <= choice.index, choice.index <= drawn.last else {
            return [.abstain(.missingExposure, episode: id)]
        }
        guard choice.time - list.time >= policy.jump else {
            return [.abstain(.listJustChanged, episode: id)]
        }
        guard choice.time - drawn.time >= policy.dwell else {
            return [.abstain(.exposureTooShort, episode: id)]
        }
        return give(FeedbackLabel(outcome: .rejectedByUndo, rule: accepted.rule, episode: undone.episode,
                                  keys: undone.keys, suggestion: accepted.suggestion))
    }

    // MARK: Suggestions shown in one episode

    private func attribute(_ episode: Episode, id: UInt64) -> [FeedbackDecision] {
        guard let choice = episode.choice, let list = episode.lists[choice.generation] else { return [] }
        let suggestions = list.items.indices.filter { list.items[$0].isSuggestion }
        guard !suggestions.isEmpty else { return [] }
        let literal = list.items.firstIndex { $0.isLiteral }
        switch choice.via {
        case .rawLetters: return [.abstain(.rawLetters, episode: id)]
        case .space(waited: true): return [.abstain(.spaceWaited, episode: id)]
        case .tap where choice.time - list.time < policy.jump: return [.abstain(.listJustChanged, episode: id)]
        default: break
        }
        guard let painted = episode.painted[choice.generation] else { return [.abstain(.missingExposure, episode: id)] }
        let longEnough = choice.time - painted.time >= policy.dwell
        func drawn(_ index: Int) -> Bool { painted.first <= index && index <= painted.last }

        var decisions: [FeedbackDecision] = []
        for index in suggestions {
            let item = list.items[index]
            func label(_ outcome: FeedbackOutcome) -> FeedbackLabel {
                FeedbackLabel(outcome: outcome, rule: item.rule, episode: id, keys: episode.keys, suggestion: item.text)
            }
            if choice.index == index {
                guard drawn(index) else { return [.abstain(.suggestionNotSeen, episode: id)] }
                guard longEnough else { return [.abstain(.exposureTooShort, episode: id)] }
                switch choice.via {
                case .tap: return give(label(.acceptedExplicit))
                case .space(waited: false) where index == 0: return give(label(.acceptedWeak))
                default: return []
                }
            }
            if case .tap = choice.via, let literal, choice.index == literal, index < literal {
                guard drawn(index) else { decisions.append(.abstain(.suggestionNotSeen, episode: id)); continue }
                guard longEnough else { decisions.append(.abstain(.exposureTooShort, episode: id)); continue }
                decisions += give(label(.rejectedInstance))
            }
        }
        return decisions
    }

    // MARK: Undo

    private func deleted(_ count: Int, at time: Int64, field: String) -> [FeedbackDecision] {
        guard count > 0, var commit = lastCommit else { return [] }
        guard commit.field == field, time - commit.time <= policy.undoWindow else {
            lastCommit = nil
            return []
        }
        commit.deletes += count
        if commit.deletes > commit.text.count {
            // Deleting past the commit is editing earlier text.
            lastCommit = nil
            return []
        }
        var decisions: [FeedbackDecision] = []
        if commit.deletes == commit.text.count, !commit.deleted {
            commit.deleted = true
            if let accepted = commit.accepted {
                given.remove(LabelKey(outcome: accepted.outcome, episode: accepted.episode, suggestion: accepted.suggestion))
                decisions.append(.retract(accepted))
            }
        }
        lastCommit = commit
        return decisions
    }
}
