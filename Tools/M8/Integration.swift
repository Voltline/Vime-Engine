import Foundation
@_spi(M8Survey) @testable import VimeCore

/// A synthetic, single-suggestion fixture. These features belong only to
/// the fixture. Live q and displaced mass require calibration.
@main struct Integration {
    @MainActor static func checkSession(data: URL, learning: Bool) async throws {
        let id = UUID().uuidString
        let user = FileManager.default.temporaryDirectory.appendingPathComponent(id)
        try FileManager.default.createDirectory(at: user, withIntermediateDirectories: false)
        let defaults = UserDefaults(suiteName: id)!
        let engine = RimeEngine(data: data, userDirectory: user,
            resetRequests: KeyboardLearningResetRequests(defaults: defaults), permitsLearning: learning)
        let input = ChineseInputSession(engine: engine, learningCache: .init(directory: nil))
        let history = try ChineseBehaviorShadow()
        input.spellingShadow = history
        input.leftContextProvider = { "" }
        input.setChineseLanguageModel(false)
        _ = input.type("zaocan")
        for _ in 0..<1500 {
            if input.candidatesAreCurrent && !input.candidatePresentations.isEmpty { break }
            try await Task.sleep(for: .milliseconds(2))
        }
        guard let token = input.candidatePresentations.first?.selectionToken else {
            throw NSError(domain: "MissingMenu", code: 1)
        }
        let before = input.candidatePresentations.map(\.text)
        if learning {
            guard case .list(let generation, let items) = input.shadowMenu(for: token),
                  generation == token.generation, items.count == before.count,
                  items.first?.text == before.first else { throw NSError(domain: "MenuMismatch", code: 2) }
            let shadow = try ChineseBehaviorShadow()
            shadow.record(.init(time: 0, episode: 1, field: id, kind: .edit(.insert, position: 0, keys: input.raw)))
            shadow.record(.init(time: 10, episode: 1, field: id, kind: .list(generation: generation, items: items)))
            precondition(shadow.aggregates.rules.isEmpty)
        } else {
            precondition(input.shadowMenu(for: token) == nil)
        }
        precondition(input.candidatePresentations.map(\.text) == before)
        _ = input.space()
        for _ in 0..<1500 {
            if !input.isComposing && input.candidatesAreCurrent { break }
            try await Task.sleep(for: .milliseconds(2))
        }
        input.finishLearningFeedback()
        precondition(history.model.snapshot.formUsageByLength.isEmpty == !learning, "kept space commit")
        precondition(history.model.snapshot.acceptanceByKind.isEmpty)
        let kept = history.model.snapshot
        for undo in [true, false] {
            _ = input.type("zaocan")
            for _ in 0..<1500 {
                if input.candidatesAreCurrent && !input.candidatePresentations.isEmpty { break }
                try await Task.sleep(for: .milliseconds(2))
            }
            let next = input.candidatePresentations.first!.selectionToken!
            _ = input.chooseCandidate(next)
            for _ in 0..<1500 {
                if !input.isComposing && input.candidatesAreCurrent { break }
                try await Task.sleep(for: .milliseconds(2))
            }
            if undo { input.noteDeletedBackward(count: 2) }
            input.finishLearningFeedback()
            precondition((history.model.snapshot == kept) == (undo || !learning), "tap/undo isolation")
        }
        if learning {
            for (keys, form) in [("nh", BehaviorSpellingForm.abbreviated), ("nihaosj", .mixedPinyin)] {
                _ = input.type(keys)
                for _ in 0..<1500 {
                    if input.candidatesAreCurrent && !input.candidatePresentations.isEmpty { break }
                    try await Task.sleep(for: .milliseconds(2))
                }
                _ = input.space()
                for _ in 0..<1500 {
                    if !input.isComposing && input.candidatesAreCurrent { break }
                    try await Task.sleep(for: .milliseconds(2))
                }
                input.finishLearningFeedback()
                precondition(history.model.snapshot.formUsageByLength.values.contains { ($0[form]?.longPos ?? 0) > 0 },
                             "missing spelling form")
            }
            precondition(history.model.snapshot.acceptanceByKind.isEmpty)
        }
        input.reset(preservingContext: false)
        precondition(input.shadowMenu(for: token) == nil)
        let sandbox = user.appendingPathComponent("trial")
        input.configureTrial(cache: true, spelling: true, corrections: true, resetID: "test",
                             defaults: defaults, directory: sandbox, field: { "test" })
        precondition(input.observesTrialCorrections == learning)
        input.leftContextProvider = { "今天" }
        for attempt in 0..<9 {
            let allowed = attempt != 8
            input.configureTrial(cache: true, spelling: true, corrections: true, resetID: "test",
                                 defaults: defaults, directory: sandbox, field: { allowed ? "test" : nil })
            _ = input.type("nh")
            for _ in 0..<1500 {
                if input.candidatesAreCurrent && !input.candidatePresentations.isEmpty { break }
                try await Task.sleep(for: .milliseconds(2))
            }
            if attempt >= 6 {
                _ = input.chooseCandidate(input.candidatePresentations.first!.selectionToken!)
            } else { _ = input.space() }
            for _ in 0..<1500 {
                if !input.isComposing && input.candidatesAreCurrent { break }
                try await Task.sleep(for: .milliseconds(2))
            }
            if attempt == 7 { input.noteDeletedBackward(count: 2) }
            input.finishLearningFeedback()
        }
        precondition((defaults.data(forKey: "m8.active.forms.v1") != nil) == learning)
        let trial = ChineseActiveTrial(options: .init(cache: false, spelling: true, corrections: false, resetID: "test"),
                                       defaults: defaults, directory: sandbox, field: { "test" })
        let features = ChineseBehaviorFeatures(letters: "nh", preedit: "n h")!
        let day = Date().timeIntervalSince1970 / 86400
        precondition(trial.budget(features, day: day) == (learning ? .reusePool : .standard))
        input.configureTrial(cache: false, spelling: false, corrections: false, resetID: "test",
                             defaults: defaults, directory: sandbox, field: { "test" })
        precondition(!input.observesTrialCorrections)
        M8TrialMetrics.drainForTesting()
        let totals = try M8TrialMetrics.read(directory: sandbox)
        precondition(totals[.kept] == (learning ? 7 : 0) && totals[.taps] == (learning ? 1 : 0))
        precondition(totals[.abbreviated] == totals[.kept])
        precondition((totals[.promotedEntries] > 0) == learning)
        let reloaded = ChinesePersonalRankingCache(directory: sandbox, parameters: .init(capacity: .probation))
        precondition((reloaded.entryCount > 0) == learning)
        precondition(!FileManager.default.fileExists(atPath: sandbox.appendingPathComponent("ChinesePersonalRanking.json").path))
        print("PASS Rime menu, active trial and rollback, learning enabled =", learning)
    }

    @MainActor static func main() async throws {
        if CommandLine.arguments.count == 3 {
            defer { RimeEngine.closeUserDictionaries() }
            try await checkSession(data: URL(fileURLWithPath: CommandLine.arguments[1]),
                                   learning: CommandLine.arguments[2] == "enabled")
            return
        }
        let shadow = try ChineseBehaviorShadow()
        var model: PersonalBehaviorModel { shadow.model }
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
            let estimate = BehaviorPredictionContext(correctionKind: .spellingEdit, lengthBucket: .short,
                spellingForm: .fullPinyin, slot: .second, publicCorrectProb: probability,
                displacedStandardMass: 0.1, publicWouldShow: true, timestampDays: 1)
            shadow.record(.init(time: Int64(id)*2000+ms, episode: id, field: "fixture", kind: kind),
                          estimate: estimate)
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
        precondition(shadow.aggregates.rules[.edit]?.acceptedExplicit == 1)
        feed(2,900,.deletedAfterCommit(count:2))
        precondition(model.predict(for:request)==cold)
        choose(3,2)
        precondition(shadow.aggregates.rules[.edit]?.rejectedByUndo==1)
        // Controlled distinct synthetic episodes. The items stand in for a
        // known suggestion and literal, not real per-key recognizer output.
        probability = 0.4
        for i in 0..<60 {
            choose(UInt64(i+4),2,keys:"zaocan"+String(UnicodeScalar(97+i/26)!)+String(UnicodeScalar(97+i%26)!))
        }
        precondition(shadow.aggregates.rules[.edit]?.rejectedInstance == 60)
        let encoded = try model.encodeSnapshot()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let store = FeedbackSnapshotStore(directory:root)
        let version = BehaviorModelSnapshot.currentSchemaVersion
        _ = try store.save(shadow.snapshot())
        let backup = try store.exportBackup()!
        let recovery = FeedbackSnapshotStore(directory:root.appendingPathComponent("restore"))
        _ = try recovery.restoreBackup(backup)
        let loaded = try recovery.load(expectedModels:["behavior":version])!
        let restored = try ChineseBehaviorShadow(snapshot: loaded.snapshot).model
        precondition(restored.predict(for:request)==model.predict(for:request))
        precondition(loaded.snapshot.aggregates==shadow.aggregates)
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
