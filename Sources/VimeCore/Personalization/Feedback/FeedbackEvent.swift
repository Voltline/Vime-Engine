import Foundation

/// One observation from a Chinese composition, as the session sees it.
///
/// Events stay in memory: they carry key strings and candidate texts, which
/// never reach disk. Only `FeedbackAggregates` and model snapshots persist
/// (`FeedbackSnapshotStore`). `time` is a monotonic clock in milliseconds;
/// `episode` numbers a composition from its first key to its commit or
/// abandonment; `field` is an opaque token compared for equality only (on
/// iOS the document identifier, on Android `packageName:fieldId`).
public struct FeedbackEvent: Sendable, Equatable {
    public var time: Int64
    public var episode: UInt64
    public var field: String
    public var kind: Kind

    public init(time: Int64, episode: UInt64, field: String, kind: Kind) {
        self.time = time
        self.episode = episode
        self.field = field
        self.kind = kind
    }

    public enum Kind: Sendable, Equatable {
        /// A key typed or deleted inside the open composition. `position` is
        /// the caret before the edit; `keys` the whole open input after it.
        case edit(FeedbackKeyEdit, position: Int, keys: String)
        /// The caret moved inside the composition.
        case caret(to: Int)
        /// A candidate list was built; `generation` grows with every rebuild.
        case list(generation: Int, items: [FeedbackListItem])
        /// The client drew items `first...last` of that list on screen.
        case painted(generation: Int, first: Int, last: Int)
        /// The user took item `index` of a list.
        case choose(generation: Int, index: Int, via: FeedbackChoice)
        /// Text went into the document and the composition ended.
        case commit(text: String, coversInput: Bool)
        /// The composition ended without a commit.
        case abandon(FeedbackAbandonReason)
        /// Backspaces on committed text while no composition is open.
        case deletedAfterCommit(count: Int)
    }
}

public enum FeedbackKeyEdit: String, Sendable, Equatable {
    case insert, delete
}

/// How the user took a candidate.
public enum FeedbackChoice: Sendable, Equatable {
    case tap
    /// Space took the first item. `waited` is true when Space came before the
    /// final list and the session committed whatever led once it arrived.
    case space(waited: Bool)
    /// Return committed the letters as typed.
    case rawLetters
}

public enum FeedbackAbandonReason: String, Sendable, Equatable {
    case deletedWhole, fieldChanged, reset, switchedLayout
}

public struct FeedbackListItem: Sendable, Equatable {
    public var text: String
    public var source: FeedbackSource
    public var rule: FeedbackRule
    public var coversInput: Bool
    /// Ephemeral Rime edge identifiers. Never part of a persisted label.
    public var correctionPath: String?

    public init(text: String, source: FeedbackSource, rule: FeedbackRule = .none, coversInput: Bool = true, correctionPath: String? = nil) {
        self.correctionPath = correctionPath
        self.text = text
        self.source = source
        self.rule = rule
        self.coversInput = coversInput
    }

    /// A correction offered in place of the reading of the keys as typed.
    var isSuggestion: Bool {
        switch source {
        case .sentenceCorrection, .wordCorrection, .rimeRule: true
        default: false
        }
    }

    /// The reading of the keys as typed.
    var isLiteral: Bool { source == .rime && rule == .none }
}

/// Where a list item came from (ChineseCandidateList slots).
public enum FeedbackSource: String, Codable, Sendable, Equatable, CaseIterable {
    case rime, rimeRule, sentenceCorrection, wordCorrection, generated, phrase, mixed, other
}

/// Which correction rule made a suggestion. The engine at d3116db exposes
/// only a boolean (`RimeCandidate.correction`); `.unknown` stands for that.
public enum FeedbackRule: String, Codable, CodingKeyRepresentable, Sendable, Equatable, CaseIterable {
    case none, adjacentKey, fuzzyRetroflex, fuzzyNasal, fuzzyInitials, edit, sentence, unknown
}
