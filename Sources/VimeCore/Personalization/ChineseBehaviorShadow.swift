import Foundation

/// One serial event stream per experiment. Predictions never drive the live menu.
/// Only callers with actual paint information may submit painted events.
@MainActor final class ChineseBehaviorShadow {
    private struct Menu {
        let generation: Int
        let items: [FeedbackListItem]
        let context: BehaviorPredictionContext?
        var choice: Int?
    }
    private let learner: FeedbackLearner
    private let otherModels: [String: FeedbackSnapshot.Model]
    private var active: (id: UInt64, field: String)?
    private var menu: Menu?
    private var accepted: (id: UInt64, context: BehaviorPredictionContext)?
    private(set) var model: PersonalBehaviorModel
    private var nextCommitID = UInt64.max
    func keptSpelling(_ features: ChineseBehaviorFeatures, day: Double) {
        guard features.syllableCount > 0 else { return }
        let form: BehaviorSpellingForm = features.fullSyllables ? .fullPinyin :
            (features.initialsOnly ? .abbreviated : .mixedPinyin)
        model.recordSpellingCommit(eventID: nextCommitID, length: .from(syllableCount: features.syllableCount),
                                   form: form, day: day)
        nextCommitID &-= 1
    }
    var aggregates: FeedbackAggregates { learner.aggregates }

    init(snapshot: FeedbackSnapshot? = nil) throws {
        if let version = snapshot?.aggregates.version, version != FeedbackAggregates.version {
            throw FeedbackSnapshotError.unsupportedAggregates(version)
        }
        var models = snapshot?.models ?? [:]
        if let saved = models.removeValue(forKey: "behavior") {
            guard saved.version == BehaviorModelSnapshot.currentSchemaVersion else {
                throw BehaviorSnapshotError.unsupportedVersion(saved.version)
            }
            model = try PersonalBehaviorModel.decodeSnapshot(saved.state)
        } else {
            model = PersonalBehaviorModel()
        }
        otherModels = models
        learner = FeedbackLearner(aggregates: snapshot?.aggregates)
    }

    func snapshot() throws -> FeedbackSnapshot {
        var models = otherModels
        models["behavior"] = .init(version: BehaviorModelSnapshot.currentSchemaVersion,
                                   state: try model.encodeSnapshot())
        return FeedbackSnapshot(aggregates: aggregates, models: models)
    }

    /// Freeze the calibrated estimate at publication. One outcome per episode.
    /// Ambiguous multi-suggestion lists can inform aggregates only.
    private func validated(_ context: BehaviorPredictionContext?, items: [FeedbackListItem]) -> BehaviorPredictionContext? {
        guard let context, context.publicWouldShow, context.timestampDays.isFinite,
              (0...1).contains(context.publicCorrectProb), (0...1).contains(context.displacedStandardMass),
              items.indices.contains(context.slot.rawValue), items.filter(\.isSuggestion).count == 1 else { return nil }
        let item = items[context.slot.rawValue]
        switch (item.source, item.rule, context.correctionKind) {
        case (.wordCorrection, .edit, .spellingEdit), (.sentenceCorrection, .sentence, .sentenceCorrection),
             (.rimeRule, .fuzzyNasal, .fuzzyPinyin), (.rimeRule, .fuzzyInitials, .fuzzyPinyin),
             (.rimeRule, .fuzzyRetroflex, .fuzzyPinyin): return context
        default: return nil
        }
    }

    @discardableResult
    func record(_ event: FeedbackEvent, estimate: BehaviorPredictionContext? = nil) -> [FeedbackDecision] {
        var input = event
        if case .deletedAfterCommit = event.kind {
            guard active == nil else { return [] }
            return learner.record(event, onApplied: apply)
        }
        if let active, active.id != event.episode || active.field != event.field {
            learner.record(.init(time: event.time, episode: active.id, field: active.field, kind: .abandon(.fieldChanged)))
            self.active = nil
            menu = nil
            accepted = nil
        }
        if active == nil {
            guard case .edit = event.kind else { return [] }
            active = (event.episode, event.field)
        }
        var finish = false
        switch event.kind {
        case .edit, .caret:
            menu = nil
        case .list(let generation, let items):
            guard generation > (menu?.generation ?? Int.min) else { return [] }
            let full = items.map { $0.coversInput ? $0 : FeedbackListItem(text: $0.text, source: .other, coversInput: false) }
            input.kind = .list(generation: generation, items: full)
            menu = Menu(generation: generation, items: full, context: validated(estimate, items: full))
        case .painted(let generation, let first, let last):
            guard generation == menu?.generation, first >= 0, first <= last, last < (menu?.items.count ?? 0) else { return [] }
        case .choose(let generation, let index, _):
            guard generation == menu?.generation, menu?.items.indices.contains(index) == true else {
                menu = nil
                return []
            }
            menu?.choice = index
        case .commit(let text, let covers):
            finish = true
            guard covers, let menu, let i = menu.choice, menu.items[i].coversInput,
                  menu.items[i].text == text, !text.isEmpty else {
                input.kind = .abandon(.reset)
                break
            }
        case .abandon: finish = true
        case .deletedAfterCommit: break
        }
        let result = learner.record(input, onApplied: apply)
        if finish {
            if accepted?.id != event.episode { accepted = nil }
            active = nil
            menu = nil
        }
        return result
    }

    private func apply(_ decision: FeedbackDecision) {
        switch decision {
        case .abstain: return
        case .retract(let label):
            if accepted?.id == label.episode { _ = model.undo(eventID: label.episode) }
        case .label(let label):
            let context: BehaviorPredictionContext
            let outcome: BehaviorFeedbackOutcome
            switch label.outcome {
            case .acceptedWeak: return
            case .rejectedByUndo:
                guard let accepted, accepted.id == label.episode else { return }
                context = accepted.context
                outcome = .undone
            case .acceptedExplicit, .rejectedInstance:
                guard let estimate = menu?.context else { return }
                context = estimate
                outcome = label.outcome == .acceptedExplicit ? .accepted : .explicitDismiss
            }
            let result = model.recordFeedback(.init(eventID: label.episode, correctionKind: context.correctionKind,
                lengthBucket: context.lengthBucket, spellingForm: context.spellingForm, slot: context.slot,
                wasExposed: true, publicCorrectProb: context.publicCorrectProb, outcome: outcome,
                isRushed: context.isRushed, timestampDays: context.timestampDays))
            if result == .applied, label.outcome == .acceptedExplicit { accepted = (label.episode, context) }
        }
    }
}
