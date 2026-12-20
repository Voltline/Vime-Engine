import Foundation
@testable import VimeCore

/// A synthetic, single-suggestion fixture. These features belong only to
/// the fixture. Live q and displaced mass require calibration.
@main struct Integration {
    @MainActor static func main() throws {
        let learner = FeedbackLearner(today: { 1 })
        var model = PersonalBehaviorModel()
        let request = BehaviorPredictionContext(correctionKind: .spellingEdit, lengthBucket: .short,
            spellingForm: .fullPinyin, slot: .second, publicCorrectProb: 0.7, displacedStandardMass: 0.1,
            publicWouldShow: true, timestampDays: 1)
        let cold = model.predict(for: request)
        precondition(cold.usedColdStartFallback && !cold.shouldSuppressBackSlot)
        let menu = [FeedbackListItem(text:"早点",source:.generated),
                    FeedbackListItem(text:"早饭",source:.wordCorrection,rule:.edit),
                    FeedbackListItem(text:"早餐",source:.rime)]
        var probability = 0.7
        func feed(_ id: UInt64, _ ms: Int64, _ kind: FeedbackEvent.Kind) {
            let decisions = learner.record(.init(time:Int64(id)*2000+ms,episode:id,field:"fixture",kind:kind))
            for decision in decisions {
                switch decision {
                case .label(let label):
                    let outcome: BehaviorFeedbackOutcome
                    switch label.outcome {
                    case .acceptedExplicit: outcome = .accepted
                    case .acceptedWeak: continue
                    case .rejectedInstance: outcome = .explicitDismiss
                    case .rejectedByUndo: outcome = .undone
                    }
                    let result = model.recordFeedback(.init(eventID:label.episode,correctionKind:.spellingEdit,
                        lengthBucket:.short,spellingForm:.fullPinyin,slot:.second,wasExposed:true,
                        publicCorrectProb:probability,outcome:outcome,timestampDays:1))
                    precondition(result == .applied)
                case .retract(let label): precondition(model.undo(eventID:label.episode))
                case .abstain: break
                }
            }
        }
        func choose(_ id: UInt64,_ slot:Int, painted:Bool=true, keys: String = "zaocan") {
            feed(id,0,.edit(.insert,position:0,keys:keys))
            feed(id,50,.list(generation:1,items:menu))
            if painted { feed(id,60,.painted(generation:1,first:0,last:2)) }
            feed(id,600,.choose(generation:1,index:slot,via:.tap))
            feed(id,620,.commit(text:menu[slot].text,coversInput:true))
        }
        choose(1,1,painted:false)
        precondition(model.predict(for:request)==cold)
        choose(2,1)
        precondition(learner.aggregates.rules[.edit]?.acceptedExplicit == 1)
        feed(2,900,.deletedAfterCommit(count:2))
        precondition(model.predict(for:request)==cold)
        choose(3,2)
        precondition(learner.aggregates.rules[.edit]?.rejectedByUndo==1)
        // Controlled distinct synthetic episodes. The items stand in for a
        // known suggestion and literal, not real per-key recognizer output.
        probability = 0.4
        for i in 0..<60 {
            choose(UInt64(i+4),2,keys:"zaocan"+String(UnicodeScalar(97+i/26)!)+String(UnicodeScalar(97+i%26)!))
        }
        precondition(learner.aggregates.rules[.edit]?.rejectedInstance == 60)
        let encoded = try model.encodeSnapshot()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let store = FeedbackSnapshotStore(directory:root)
        let version = BehaviorModelSnapshot.currentSchemaVersion
        _ = try store.save(.init(aggregates:learner.aggregates,models:["behavior":.init(version:version,state:encoded)]))
        let backup = try store.exportBackup()!
        let recovery = FeedbackSnapshotStore(directory:root.appendingPathComponent("restore"))
        _ = try recovery.restoreBackup(backup)
        let loaded = try recovery.load(expectedModels:["behavior":version])!
        let restored = try PersonalBehaviorModel.decodeSnapshot(loaded.snapshot.models["behavior"]!.state)
        precondition(restored.predict(for:request)==model.predict(for:request))
        precondition(loaded.snapshot.aggregates==learner.aggregates)
        let adapter = ModelAdapter()
        let features = ChineseBehaviorFeatures(letters: "zaocan", preedit: "zao can")!
        adapter.estimate = { _,_,_ in ModelAdapter.Estimate(correct: 0.4, displaced: 0.2) }
        precondition(!adapter.deferSuggestion(.spelling,position:1,features:features))
        adapter.model = restored
        var slots: [ChineseCandidateList.Slot] = [.rime(0),.correction(0),.rime(1),.rime(2)]
        ChineseCandidateList.deferBackSuggestion(&slots) { _, position in
            adapter.deferSuggestion(.spelling,position:position,features:features)
        }
        precondition(slots == [.rime(0),.rime(1),.rime(2),.correction(0)])
        precondition(!adapter.deferSuggestion(.spelling,position:0,features:features))
        adapter.estimate = { _,_,_ in nil }
        precondition(!adapter.deferSuggestion(.spelling,position:1,features:features))
        print("PASS synthetic attribution, undo, retype, backup and restore. Model bytes",encoded.count)
    }
}
