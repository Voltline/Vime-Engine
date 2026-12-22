import Foundation
import XCTest
@_spi(M8Survey) @testable import VimeCore

final class M8LearningTests: XCTestCase {
    private func directory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        addTeardownBlock { try FileManager.default.removeItem(at: url) }
        return url
    }

    func testTrialMetrics() throws {
        let root = try directory()
        let file = root.appendingPathComponent("totals-v1.json")
        XCTAssertEqual(try M8TrialMetrics.read(directory: root)[.kept], 0)
        try Data(#"{"unknown":1,"kept":-1}"#.utf8).write(to: file)
        var sample = M8TrialMetrics()
        sample.compare([1, 0], baseline: [0, 1], chosen: 1, tap: true)
        sample.compare([1, 0], baseline: [0, 1], chosen: 0, tap: true)
        sample.compare([0, 2], baseline: [0, 1], chosen: 2, tap: false)
        sample.compare([0], baseline: [0], chosen: nil, tap: false)
        for _ in 0..<4 { sample.append(to: root) }
        M8TrialMetrics.drainForTesting()
        let result = try M8TrialMetrics.read(directory: root)
        XCTAssertEqual(result[.cacheHit], 16)
        XCTAssertEqual(result[.changed], 12)
        XCTAssertEqual(result[.leadChanged], 8)
        XCTAssertEqual(result[.movedUp], 4)
        XCTAssertEqual(result[.tappedUp], 4)
        XCTAssertEqual(result[.movedDown], 4)
        XCTAssertEqual(result[.newlyRanked], 4)
        XCTAssertEqual(result[.kept], 0)
        XCTAssertFalse(try String(contentsOf: file, encoding: .utf8).contains("unknown"))
        try Data("invalid".utf8).write(to: file)
        sample.append(to: root)
        M8TrialMetrics.drainForTesting()
        XCTAssertThrowsError(try M8TrialMetrics.read(directory: root))
    }

    func testTrialPromotionReloadAndReset() throws {
        let root = try directory()
        let params = ChinesePersonalRankingCache.Parameters(capacity: .probation)
        let at = Date(timeIntervalSince1970: 1_700_000_040)
        func open() -> ChinesePersonalRankingCache { .init(directory: root, parameters: params) }
        let a = open()
        a.record(prevText: "早上", committed: "早餐", now: at, exclusionsActive: false)
        XCTAssertEqual(a.entryCount, 0)
        XCTAssertEqual(a.trialCount, 1)
        a.flushSynchronously()
        let b = open()
        XCTAssertEqual(b.trialCount, 1)
        XCTAssertEqual(b.bonus(prevText: "早上", candidate: "早餐", now: at), 0)
        b.record(prevText: "早上", committed: "早餐", now: at, exclusionsActive: false)
        XCTAssertEqual(b.entryCount, 1)
        XCTAssertEqual(b.trialCount, 0)
        b.flushSynchronously()
        let c = open()
        XCTAssertGreaterThan(c.bonus(prevText: "早上", candidate: "早餐", now: at), 0)
        c.record(prevText: "明天", committed: "午饭", now: at, exclusionsActive: false)
        c.applyResetIfNeeded(resetID: "fixture")
        c.flushSynchronously()
        XCTAssertEqual(open().trialCount, 0)
        XCTAssertEqual(open().entryCount, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("ChinesePersonalRanking.json").path))
    }

    func testTrialHalfWeightAndBound() {
        var t = SpellingTrials()
        for i in 0..<40000 { _ = t.observe(String(i), weight: 1, at: Double(i * 60)) }
        XCTAssertLessThanOrEqual(t.count, 16384)
        XCTAssertNil(t.observe("prefix", weight: 0.5, at: 3_000_000))
        var restored = SpellingTrials()
        restored.load(t.packed())
        XCTAssertEqual(restored.count, t.count)
        XCTAssertEqual(restored.observe("prefix", weight: 1, at: 3_000_060)?.weight, 0.5)
    }
}

extension M8LearningTests {
    @MainActor func testActiveSpellingReloadResetAndColdStart() async throws {
        let root = try directory()
        let prefs = UserDefaults(suiteName: root.lastPathComponent)!
        func open(_ reset: String) -> ChineseActiveTrial {
            ChineseActiveTrial(options: .init(cache: false, spelling: true, corrections: false, resetID: reset),
                               defaults: prefs, directory: root, field: { "field" })
        }
        let short = try XCTUnwrap(ChineseBehaviorFeatures(letters: "nh", preedit: "n h"))
        let full = try XCTUnwrap(ChineseBehaviorFeatures(letters: "nihao", preedit: "ni hao"))
        let m = open("original")
        XCTAssertNil(m.cache)
        XCTAssertEqual(m.budget(short, day: 1), .standard)
        for _ in 0..<10 { m.kept(short, day: 1) }
        XCTAssertEqual(m.budget(short, day: 1), .reusePool)
        XCTAssertEqual(m.budget(full, day: 1), .standard)
        XCTAssertEqual(open("original").budget(short, day: 1), .reusePool)
        m.field = { nil }
        XCTAssertEqual(m.budget(short, day: 1), .standard)
        XCTAssertEqual(open("new").budget(short, day: 1), .standard)
    }

    @MainActor func testTrialDefersOnlySecondWithConfirmedDistinctSkips() async throws {
        let root = try directory()
        let trial = ChineseActiveTrial(options: .init(cache: true, spelling: false, corrections: true, resetID: nil),
            defaults: UserDefaults(suiteName: root.lastPathComponent)!, directory: root, field: { "field" })
        let candidates = ["早餐", "早点"].map { RimeCandidate(text: $0, comment: nil) }
        let original: [ChineseCandidateList.Slot] = [.rime(0), .correction(0), .rime(1)]
        func ordered(_ input: [ChineseCandidateList.Slot], _ kind: ChineseCorrectionKind) -> [ChineseCandidateList.Slot] {
            var result = input
            trial.placeCorrection(&result, candidates: candidates) { _ in kind }
            return result
        }
        func skip(_ n: Int, field: String = "field", committed: String = "早点") {
            trial.keptSkip(.init(kind: .spelling, fingerprint: n, document: field, expected: "早点"), text: committed)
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
        trial.accepted(.spelling)
        XCTAssertEqual(ordered(original, .spelling), original)
    }
}
