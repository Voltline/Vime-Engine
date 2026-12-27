import Foundation
import XCTest
@_spi(Personalization) @testable import VimeCore

final class PersonalizationTests: XCTestCase {
    private func directory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        addTeardownBlock { try FileManager.default.removeItem(at: url) }
        return url
    }

    func testMetricsAddUpAndKeepRetiredCounts() throws {
        let root = try directory()
        let file = root.appendingPathComponent("totals-v1.json")
        XCTAssertEqual(try PersonalizationMetrics.read(directory: root)[.kept], 0)
        try Data(#"{"unknown":1,"kept":-1,"cacheScored":7}"#.utf8).write(to: file)
        var sample = PersonalizationMetrics()
        sample.count(.taps)
        for _ in 0..<4 { sample.append(to: root) }
        PersonalizationMetrics.drainForTesting()
        let result = try PersonalizationMetrics.read(directory: root)
        XCTAssertEqual(result[.taps], 4)
        XCTAssertEqual(result[.kept], 0)
        let raw = try JSONDecoder().decode([String: Int].self, from: Data(contentsOf: file))
        XCTAssertEqual(raw, ["taps": 4, "cacheScored": 7])
        try Data("invalid".utf8).write(to: file)
        sample.append(to: root)
        PersonalizationMetrics.drainForTesting()
        XCTAssertThrowsError(try PersonalizationMetrics.read(directory: root))
    }

    func testSpellingFeaturesUseOpenLettersAndSyllableCount() throws {
        let mixed = try XCTUnwrap(ChineseSpellingFeatures(letters: "mingtj", preedit: "ming t j"))
        XCTAssertEqual(mixed.keyCount, 6)
        XCTAssertEqual(mixed.syllableCount, 3)
        XCTAssertEqual(mixed.form, .mixed)
        XCTAssertEqual(try XCTUnwrap(ChineseSpellingFeatures(letters: "mtj", preedit: "m t j")).form, .initials)
        XCTAssertNil(ChineseSpellingFeatures(letters: "\u{0}mtj", preedit: "m t j"))
    }

    /// Written by the model this habit was taken out of: stored counts carry over.
    func testHabitReadsCountsStoredBefore() throws {
        let stored = Data(#"""
        {"acceptanceByKind":{},"acceptanceByLength":{},"aversionByKind":{},"formUsageByLength":{"short_1_3":{
        "abbreviated":{"lastDay":10,"longNeg":0,"longPos":8,"rawUpdates":8,"shortNeg":0,"shortPos":8},
        "full_pinyin":{"lastDay":10,"longNeg":8,"longPos":0,"rawUpdates":8,"shortNeg":8,"shortPos":0},
        "mixed_pinyin":{"lastDay":10,"longNeg":8,"longPos":0,"rawUpdates":8,"shortNeg":8,"shortPos":0}}},
        "lastRetreatDayByLength":{},"probeTrackers":{},"retreatCountByLength":{},"schemaVersion":1}
        """#.utf8)
        let habit = try XCTUnwrap(ChineseSpellingHabit(data: stored))
        XCTAssertTrue(habit.favors(.initials, syllables: 2, day: 10))
        XCTAssertFalse(habit.favors(.mixed, syllables: 2, day: 10))
        XCTAssertFalse(habit.favors(.initials, syllables: 4, day: 10), "lengths apart")
        XCTAssertFalse(habit.favors(.initials, syllables: 2, day: 200), "fades")
        XCTAssertEqual(ChineseSpellingHabit(data: try XCTUnwrap(habit.data)), habit)
        XCTAssertNil(ChineseSpellingHabit(data: Data(#"{"schemaVersion":2,"formUsageByLength":{}}"#.utf8)))
    }

    func testOptionsMoveToTheirReleasedNames() throws {
        let store = UserDefaults(suiteName: UUID().uuidString)!
        let preferences = KeyboardPreferences(defaults: store)
        store.set(true, forKey: "m8.active.spelling")
        store.set(true, forKey: "m8.active.semantic")
        store.set(false, forKey: KeyboardPreferences.personalizationSemanticKey)
        store.set(Data([1]), forKey: "m8.active.forms.v1")
        for _ in 0..<2 { preferences.migratePersonalization() }
        XCTAssertTrue(preferences.personalizesSpelling)
        XCTAssertFalse(preferences.personalizesCorrections)
        XCTAssertFalse(preferences.personalizesSemantic, "a choice under the new name wins")
        XCTAssertNil(store.object(forKey: "m8.active.spelling"))
        XCTAssertEqual(store.data(forKey: "m8.active.forms.v1"), Data([1]), "learned counts stay")
    }

    /// Looking for more adds one word after those shown anyway.
    @MainActor func testLookingForMoreOnlyAddsOneAtTheEnd() async throws {
        guard let path = ProcessInfo.processInfo.environment["M4_MODEL_BUNDLE"] else {
            throw XCTSkip("Requires a model bundle")
        }
        typealias Worker = JapaneseCandidateWorker
        let storage = Worker.LanguageModelStorage.shared
        let model = try ChineseLanguageModel(bundle: XCTUnwrap(Bundle(path: path)))
        Worker.modelQueue.sync { storage.useChinese(model) }
        defer { Worker.modelQueue.sync { storage.release() } }
        func generate(_ keys: String, lead: String, more: Bool) async -> ChineseSentenceGeneration.Decision? {
            await withCheckedContinuation { done in
                ChineseSentenceGeneration.generateAndWeigh(
                    findsMore: more, keys: keys, leftContext: "我们", currentLead: lead, leadProtected: false,
                    request: .init(deadline: .infinity), allows: { _ in true }) { done.resume(returning: $0) }
            }
        }
        var added = 0
        for (keys, lead) in [("mtj", "明天见"), ("qcf", "去吃饭"), ("xhmtj", "希望明天见"), ("mingtq", "明天去"), ("mingtianqu", "明天去")] {
            let plain = await generate(keys, lead: lead, more: false), more = await generate(keys, lead: lead, more: true)
            let shown = plain?.candidates.map(\.text) ?? [], next = more?.candidates.map(\.text) ?? []
            XCTAssertEqual(Array(next.prefix(shown.count)), shown, keys)
            XCTAssertEqual(more?.leads ?? false, plain?.leads ?? false, keys)
            XCTAssertEqual(next.count - shown.count, more?.supplemented == true ? 1 : 0, keys)
            added += next.count - shown.count
            if keys == "mingtianqu" { XCTAssertEqual(next, shown) }
        }
        XCTAssertGreaterThan(added, 0)
        print("looking for more added \(added)")
    }

    func testHeldWordsStayInFront() {
        typealias Slot = ChineseCandidateList.Slot
        let words: [Slot: String] = [.rime(0): "早餐", .rime(1): "早点", .rime(2): "早安", .correction(0): "找餐"]
        var slots: [Slot] = [.correction(0), .rime(0), .rime(1), .rime(2)]
        ChineseCandidateList.hold(["早餐", "早点"], in: &slots) { words[$0]! }
        XCTAssertEqual(slots, [.rime(0), .rime(1), .correction(0), .rime(2)])
        // The held second word is what the correction spells: it keeps its place.
        slots = [.rime(0), .correction(0), .rime(2)]
        ChineseCandidateList.hold(["早餐", "找餐"], in: &slots) { words[$0]! }
        XCTAssertEqual(slots, [.rime(0), .correction(0), .rime(2)])
        ChineseCandidateList.hold(["没有", "早安"], in: &slots) { words[$0]! }
        XCTAssertEqual(slots, [.rime(2), .rime(0), .correction(0)])
    }
}

extension PersonalizationTests {
    @MainActor func testSpellingReloadResetAndColdStart() async throws {
        let root = try directory()
        let prefs = UserDefaults(suiteName: root.lastPathComponent)!
        func open(_ reset: String) -> ChinesePersonalization {
            ChinesePersonalization(options: .init(spelling: true, corrections: false, resetID: reset),
                               defaults: prefs, directory: root, field: { "field" })
        }
        let short = try XCTUnwrap(ChineseSpellingFeatures(letters: "nh", preedit: "n h"))
        let full = try XCTUnwrap(ChineseSpellingFeatures(letters: "nihao", preedit: "ni hao"))
        let m = open("original")
        XCTAssertFalse(m.findsMore(short, day: 1))
        for _ in 0..<10 { m.kept(short, day: 1) }
        XCTAssertTrue(m.findsMore(short, day: 1))
        XCTAssertFalse(m.findsMore(full, day: 1))
        XCTAssertTrue(open("original").findsMore(short, day: 1))
        m.field = { nil }
        XCTAssertFalse(m.findsMore(short, day: 1))
        XCTAssertFalse(open("new").findsMore(short, day: 1))
    }

    @MainActor func testCorrectionsDeferOnlySecondWithConfirmedDistinctSkips() async throws {
        let root = try directory()
        let options = ChinesePersonalization(options: .init(spelling: false, corrections: true, resetID: nil),
            defaults: UserDefaults(suiteName: root.lastPathComponent)!, directory: root, field: { "field" })
        let candidates = ["早餐", "早点"].map { RimeCandidate(text: $0, comment: nil) }
        let original: [ChineseCandidateList.Slot] = [.rime(0), .correction(0), .rime(1)]
        func ordered(_ input: [ChineseCandidateList.Slot], _ kind: ChineseCorrectionKind) -> [ChineseCandidateList.Slot] {
            var result = input
            options.placeCorrection(&result, candidates: candidates) { _ in kind }
            return result
        }
        func skip(_ n: Int, field: String = "field", committed: String = "早点") {
            options.keptSkip(.init(kind: .spelling, fingerprint: n, document: field, expected: "早点"), text: committed)
        }
        for n in 0..<5 { skip(n); skip(n) }
        skip(5, field: "changed")
        skip(6, committed: "早餐")
        XCTAssertEqual(ordered(original, .spelling), original)
        skip(5)
        XCTAssertEqual(ordered(original, .spelling), [.rime(0), .rime(1), .correction(0)])
        XCTAssertEqual(ordered(original, .sentence), original)
        let multiple = original + [.correction(1)]
        XCTAssertEqual(ordered(multiple, .spelling), multiple)
        let lead: [ChineseCandidateList.Slot] = [.correction(0), .rime(0), .rime(1)]
        XCTAssertEqual(ordered(lead, .spelling), lead)
        options.accepted(.spelling)
        XCTAssertEqual(ordered(original, .spelling), original)
    }
}

extension PersonalizationTests {
    @MainActor func testLearningResetRetiresOldSpellingAndCorrectionState() throws {
        let root = try directory()
        let defaults = try XCTUnwrap(UserDefaults(suiteName: root.lastPathComponent))
        defer { defaults.removePersistentDomain(forName: root.lastPathComponent) }
        let requests = KeyboardLearningResetRequests(defaults: defaults)
        func open(_ id: String) -> ChinesePersonalization {
            ChinesePersonalization(options: .init(spelling: true, corrections: true, resetID: id),
                                   defaults: defaults, directory: root, field: { "field" })
        }
        let initial = requests.chineseAndGlobalID
        let old = open(initial)
        let short = try XCTUnwrap(ChineseSpellingFeatures(letters: "nh", preedit: "n h"))
        for i in 0..<10 {
            old.kept(short, day: 1)
            old.keptSkip(.init(kind: .spelling, fingerprint: i, document: "field", expected: "早餐"), text: "早餐")
        }
        XCTAssertTrue(old.findsMore(short, day: 1))
        XCTAssertTrue(old.shouldSwap(.spelling))
        requests.chinese.request()
        XCTAssertFalse(old.findsMore(short, day: 1))
        XCTAssertFalse(old.shouldSwap(.spelling))
        let fresh = open(requests.chineseAndGlobalID)
        old.kept(short, day: 1)
        XCTAssertNil(defaults.data(forKey: "m8.active.forms.v1"))
        fresh.kept(short, day: 1)
        let saved = try XCTUnwrap(defaults.data(forKey: "m8.active.forms.v1"))
        _ = open(initial)
        XCTAssertEqual(defaults.data(forKey: "m8.active.forms.v1"), saved)
        XCTAssertEqual(defaults.string(forKey: "m8.active.reset"), requests.chineseAndGlobalID)
    }
}
