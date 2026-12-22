import Foundation
import XCTest
@testable import VimeCore

final class ChineseRankingHistoryTests: XCTestCase {
    private typealias Cache = ChinesePersonalRankingCache
    private let now = Date(timeIntervalSince1970: 1_700_000_040)

    private func archiveURL() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        addTeardownBlock { try FileManager.default.removeItem(at: root) }
        return root.appendingPathComponent("ChinesePersonalRanking.json")
    }

    func testVersionOneSingletonAndPenaltiesSurviveUpgrade() throws {
        let url = try archiveURL()
        let legacy = """
        {"version":1,"resetID":"same","entries":[
          {"ctxHash":"e34d6f7fef1b8e1c","surface":"早餐","evidence":1,"confirmations":1,"updatedAt":1700000040},
          {"ctxHash":"e34d6f7fef1b8e1c","surface":"买菜","evidence":2,"confirmations":2,"updatedAt":1700000040}],
          "penalties":[{"ctxHash":"e34d6f7fef1b8e1c","surface":"散步","evidence":2,"confirmations":2,"updatedAt":1700000040}]}
        """
        try Data(legacy.utf8).write(to: url)
        let cache = Cache(directory: url.deletingLastPathComponent())
        cache.applyResetIfNeeded(resetID: "same")
        XCTAssertEqual(cache.entryCount, 2)
        XCTAssertEqual(cache.bonus(prevText: "今天", candidate: "早餐", now: now), 0)
        XCTAssertGreaterThan(cache.bonus(prevText: "今天", candidate: "买菜", now: now), 0)
        let penalty = cache.penalty(prevText: "今天", candidate: "散步", now: now)
        XCTAssertGreaterThan(penalty, 0)
        cache.record(prevText: "今天", committed: "早餐", now: now, exclusionsActive: false)
        cache.record(prevText: "明天", committed: "跑步", now: now, exclusionsActive: false)
        cache.flushSynchronously()
        let loaded = Cache(directory: url.deletingLastPathComponent())
        XCTAssertGreaterThan(loaded.bonus(prevText: "今天", candidate: "早餐", now: now), 0)
        XCTAssertEqual(loaded.penalty(prevText: "今天", candidate: "散步", now: now), penalty)
        XCTAssertEqual(loaded.firstHitCount, 1)
        let raw = try String(contentsOf: url, encoding: .utf8)
        XCTAssertFalse(raw.contains("明天"))
        XCTAssertFalse(raw.contains("跑步"))
        XCTAssertTrue(raw.contains("早餐"))
    }

    func testFirstHitsPromoteAcrossReloadAndRespectResetAndExclusions() throws {
        let url = try archiveURL()
        func open() -> Cache { Cache(directory: url.deletingLastPathComponent()) }
        let a = open()
        let excluded = LearningExclusionList(data: LearningExclusionList.encode(blocked: ["点心"], allowed: []))
        a.record(prevText: "今天", committed: "点心", exclusionsActive: true, exclusionList: excluded)
        XCTAssertEqual(a.firstHitCount, 0)
        a.record(prevText: "今天", committed: "早餐吃面", now: now, exclusionsActive: false)
        XCTAssertEqual(a.firstHitCount, 3)
        XCTAssertEqual(a.entryCount, 0)
        a.flushSynchronously()
        let b = open()
        XCTAssertEqual(b.firstHitCount, 3)
        let later = now.addingTimeInterval(Cache.Policy.halfLife)
        b.record(prevText: "今天", committed: "早餐", now: later, exclusionsActive: false)
        XCTAssertEqual(b.firstHitCount, 2)
        XCTAssertEqual(b.entryCount, 1)
        // Half-weight prefix after one half-life plus a full exact match.
        let expected = 0.9 * 1.45 * log1p(1.25) * 1.25 / 2.25
        XCTAssertEqual(b.bonus(prevText: "今天", candidate: "早餐", now: later), expected, accuracy: 0.00001)
        b.applyResetIfNeeded(resetID: "next")
        b.flushSynchronously()
        let c = open()
        XCTAssertEqual(c.entryCount, 0)
        XCTAssertEqual(c.firstHitCount, 0)
        c.record(prevText: "今天", committed: "早餐吃面", now: later, exclusionsActive: false)
        XCTAssertEqual(c.entryCount, 0)
        c.clear()
        XCTAssertEqual(c.firstHitCount, 0)
    }

    func testFirstHitsSurviveHolesLeftByPromotions() {
        var table = ChineseCollocationHistory()
        let keys = (0..<1800).map { "饮品\($0)" }
        for key in keys { _ = table.observe(key, weight: 1, at: now.timeIntervalSince1970) }
        let initial = table.count
        var promoted = 0
        for key in keys {
            if table.observe(key, weight: 1, at: now.timeIntervalSince1970) != nil { promoted += 1 }
        }
        // Only a bucket that overflowed during the first pass may lose a hit.
        XCTAssertGreaterThanOrEqual(promoted, initial - 4 * (keys.count - initial))
    }

    func testArchivePressurePreservesConfirmedEntriesBeforeFirstHits() throws {
        let url = try archiveURL()
        let c = Cache(directory: url.deletingLastPathComponent())
        // Three-character fixtures avoid the separate prefix-learning path.
        func label(_ prefix: String, _ i: Int) -> String {
            prefix + String(UnicodeScalar(0xe000 + i / 256)!) + String(UnicodeScalar(0xe000 + i % 256)!)
        }
        for i in 0..<2048 {
            for _ in 0..<2 {
                c.record(prevText: "今天", committed: label("茶", i), now: now, exclusionsActive: false)
            }
        }
        for i in 0..<32_000 {
            c.record(prevText: "明天", committed: label("汤", i), now: now, exclusionsActive: false)
            if i < 512 {
                c.recordNegative(prevText: "今天", input: "", rejected: "今天早上想吃一碗小米粥\(i)", now: now, exclusionsActive: false)
            }
        }
        XCTAssertEqual(c.entryCount, 2048)
        c.flushSynchronously()
        let reload = Cache(directory: url.deletingLastPathComponent())
        XCTAssertEqual(reload.entryCount, 2048)
        XCTAssertEqual(reload.penaltyEntryCount, 512)
        XCTAssertGreaterThan(reload.firstHitCount, 0)
        XCTAssertLessThan(reload.firstHitCount, c.firstHitCount)
        XCTAssertLessThanOrEqual(try Data(contentsOf: url).count, Cache.Policy.maximumFileBytes)
        XCTAssertGreaterThan(reload.bonus(prevText: "今天", candidate: label("茶", 0), now: now), 0)
    }

    func testUnknownAndDamagedArchivesAreNotOverwritten() throws {
        for bytes in [Data(#"{"version":2,"entries":[]}"#.utf8), Data("broken".utf8)] {
            let url = try archiveURL()
            try bytes.write(to: url)
            let c = Cache(directory: url.deletingLastPathComponent())
            c.record(prevText: "今天", committed: "读书", now: now, exclusionsActive: false)
            c.flushSynchronously()
            XCTAssertEqual(try Data(contentsOf: url), bytes)
        }
    }

    func testOnlyANewResetReplacesADamagedArchive() throws {
        let url = try archiveURL(), broken = Data("broken".utf8)
        func open() -> Cache { Cache(directory: url.deletingLastPathComponent()) }
        try broken.write(to: url)
        // Which reset the file follows is unknown at first, so it stays.
        for _ in 0..<2 {
            let c = open()
            c.applyResetIfNeeded(resetID: "first")
            c.flushSynchronously()
            XCTAssertEqual(try Data(contentsOf: url), broken)
        }
        let c = open()
        c.applyResetIfNeeded(resetID: "second")
        for _ in 0..<2 { c.record(prevText: "今天", committed: "读书", now: now, exclusionsActive: false) }
        c.flushSynchronously()
        let d = open()
        d.applyResetIfNeeded(resetID: "second")
        XCTAssertEqual(d.entryCount, 1)
    }

    func testTheFirstResetEverReplacesADamagedArchive() throws {
        let url = try archiveURL()
        let c = Cache(directory: url.deletingLastPathComponent())
        c.applyResetIfNeeded(resetID: nil)
        c.flushSynchronously()
        try Data("broken".utf8).write(to: url)
        let d = Cache(directory: url.deletingLastPathComponent())
        d.applyResetIfNeeded(resetID: "first")
        d.flushSynchronously()
        XCTAssertNotEqual(try Data(contentsOf: url), Data("broken".utf8))
    }

    func testTrialMemoryJoinsOnceAndItsFileStays() throws {
        let root = try archiveURL().deletingLastPathComponent()
        // Records learned in a cache of its own, stored as the trial stored them.
        let source = Cache(directory: root.appendingPathComponent("source"))
        for _ in 0..<2 { source.record(prevText: "今天", committed: "读书", now: now, exclusionsActive: false) }
        for _ in 0..<2 { source.record(prevText: "今天", committed: "跑步", now: now, exclusionsActive: false) }
        source.record(prevText: "今天", committed: "喝茶", now: now, exclusionsActive: false)
        source.recordNegative(prevText: "今天", input: "du", rejected: "毒树", now: now, exclusionsActive: false)
        source.flushSynchronously()
        var archive = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: root
            .appendingPathComponent("source/ChinesePersonalRanking.json"))) as? [String: Any])
        archive["version"] = 2
        archive["resetID"] = "same"
        archive["trials"] = Data(base64Encoded: try XCTUnwrap(archive.removeValue(forKey: "firstHits") as? String))
        let file = root.appendingPathComponent("M8-probation.plist")
        let bytes = try PropertyListSerialization.data(fromPropertyList: archive, format: .binary, options: 0)
        try bytes.write(to: file)

        func open(_ name: String) -> Cache { Cache(directory: root.appendingPathComponent(name)) }
        let c = open("main")
        c.applyResetIfNeeded(resetID: "same")
        for _ in 0..<2 { c.record(prevText: "今天", committed: "读书", now: now, exclusionsActive: false) }
        let before = c.bonus(prevText: "今天", candidate: "读书", now: now)
        c.adoptTrial(in: root, resetID: "same")
        XCTAssertGreaterThan(c.bonus(prevText: "今天", candidate: "读书", now: now), before)
        XCTAssertGreaterThan(c.bonus(prevText: "今天", candidate: "跑步", now: now), 0)
        XCTAssertEqual(c.firstHitCount, 1)
        XCTAssertEqual(c.penaltyEntryCount, source.penaltyEntryCount)
        c.record(prevText: "今天", committed: "喝茶", now: now, exclusionsActive: false)
        XCTAssertGreaterThan(c.bonus(prevText: "今天", candidate: "喝茶", now: now), 0, "a second choice confirms the first")
        c.flushSynchronously()
        let score = c.bonus(prevText: "今天", candidate: "读书", now: now)
        let d = open("main")
        d.adoptTrial(in: root, resetID: "same")
        XCTAssertEqual(d.bonus(prevText: "今天", candidate: "读书", now: now), score, accuracy: 1e-9)
        XCTAssertEqual(try Data(contentsOf: file), bytes)
        // Learning was reset after the trial: nothing comes back.
        let e = open("reset")
        e.applyResetIfNeeded(resetID: "later")
        e.adoptTrial(in: root, resetID: "later")
        XCTAssertEqual(e.entryCount, 0)
        // Wait for their writes before the folder goes.
        for cache in [c, d, e] { cache.flushSynchronously() }
    }
}
