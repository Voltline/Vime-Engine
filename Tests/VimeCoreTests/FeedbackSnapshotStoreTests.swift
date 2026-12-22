import os
import XCTest
@testable import VimeCore

/// Aggregation and snapshot storage, in a temporary directory only.
final class FeedbackSnapshotStoreTests: XCTestCase {
    var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("FeedbackStore-" + UUID().uuidString)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    // MARK: Aggregates

    func rejection(_ episode: UInt64, keys: String, literal: String, rule: FeedbackRule = .adjacentKey,
                   at start: Int64) -> [FeedbackEvent] {
        let items = [FeedbackListItem(text: literal + "?", source: .wordCorrection, rule: rule),
                     FeedbackListItem(text: literal, source: .rime)]
        var events: [FeedbackEvent] = []
        var time = start
        func add(_ kind: FeedbackEvent.Kind, _ delay: Int64) {
            time += delay
            events.append(FeedbackEvent(time: time, episode: episode, field: "f1", kind: kind))
        }
        add(.edit(.insert, position: 0, keys: keys), 40)
        add(.list(generation: 1, items: items), 40)
        add(.painted(generation: 1, first: 0, last: 4), 20)
        add(.choose(generation: 1, index: 1, via: .tap), 500)
        add(.commit(text: literal, coversInput: true), 1)
        return events
    }

    func testRepeatsOfOneKeyStringNeverMakeAClassDislike() {
        var day = 20_000
        let learner = FeedbackLearner(today: { day })
        for episode in 1...6 {
            day += 1
            rejection(UInt64(episode), keys: "wanfan", literal: "晚饭", at: Int64(episode) * 20_000).forEach { learner.record($0) }
        }
        XCTAssertGreaterThan(learner.aggregates.rules[.adjacentKey]!.rejectedInstance, 5)
        XCTAssertFalse(learner.aggregates.dislikes(.adjacentKey))
    }

    func testRejectionsOnDifferentKeysMakeACandidate() {
        let learner = FeedbackLearner(aggregates: FeedbackAggregates(salt: 7, day: 20_000), today: { 20_000 })
        let words = [("wanfan", "晚饭"), ("chaoshi", "超市"), ("zaoshang", "早上"), ("xiawu", "下午")]
        for (index, word) in words.enumerated() {
            rejection(UInt64(index + 1), keys: word.0, literal: word.1, at: Int64(index) * 20_000).forEach { learner.record($0) }
        }
        XCTAssertTrue(learner.aggregates.dislikes(.adjacentKey))
        XCTAssertFalse(learner.aggregates.dislikes(.fuzzyNasal))
    }

    func testSameKeysAndSuggestionCountOncePerDay() {
        let learner = FeedbackLearner(today: { 20_000 })
        for episode in 1...3 {
            rejection(UInt64(episode), keys: "wanfan", literal: "晚饭", at: Int64(episode) * 20_000).forEach { learner.record($0) }
        }
        XCTAssertEqual(learner.aggregates.rules[.adjacentKey]!.rejectedInstance, 1)
    }

    func testCountsDecay() {
        var day = 20_000
        let learner = FeedbackLearner(today: { day })
        rejection(1, keys: "wanfan", literal: "晚饭", at: 0).forEach { learner.record($0) }
        day += 60
        rejection(2, keys: "chaoshi", literal: "超市", at: 20_000).forEach { learner.record($0) }
        XCTAssertEqual(learner.aggregates.rules[.adjacentKey]!.rejectedInstance, 1.5, accuracy: 1e-9)
    }

    func testAggregatesHoldNoKeysOrTexts() throws {
        let learner = FeedbackLearner(today: { 20_000 })
        rejection(1, keys: "wanfan", literal: "晚饭", at: 0).forEach { learner.record($0) }
        let json = String(decoding: try JSONEncoder().encode(learner.aggregates), as: UTF8.self)
        XCTAssertFalse(json.contains("wanfan"))
        XCTAssertFalse(json.contains("晚饭"))
        XCTAssertFalse(json.contains("\\u665a"))
    }

    // MARK: Store

    func snapshot(_ marker: Double, models: [String: FeedbackSnapshot.Model] = [:]) -> FeedbackSnapshot {
        var aggregates = FeedbackAggregates(salt: 1, day: 20_000)
        aggregates.rules[.edit] = .init()
        aggregates.rules[.edit]!.acceptedExplicit = marker
        return FeedbackSnapshot(aggregates: aggregates, models: models)
    }

    func marker(_ loaded: FeedbackSnapshotStore.Loaded?) -> Double? {
        loaded?.snapshot.aggregates.rules[.edit]?.acceptedExplicit
    }

    func files(_ directory: URL) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []).sorted()
    }

    func testEmptyDirectoryLoadsNothing() throws {
        XCTAssertNil(try FeedbackSnapshotStore(directory: root).load())
    }

    func testSaveLoadAndPrune() throws {
        let store = FeedbackSnapshotStore(directory: root, keep: 3)
        for value in 1...5 { try store.save(snapshot(Double(value))) }
        XCTAssertEqual(marker(try store.load()), 5)
        XCTAssertEqual(store.generations(), [5, 4, 3])
    }

    func testRollBackSetsNewestAside() throws {
        let store = FeedbackSnapshotStore(directory: root)
        try store.save(snapshot(1))
        try store.save(snapshot(2))
        XCTAssertEqual(try store.rollBack(), 1)
        XCTAssertEqual(marker(try store.load()), 1)
        XCTAssertEqual(files(store.quarantine).count, 1, "rolled-back file is kept, not deleted")
        XCTAssertThrowsError(try store.rollBack()) { XCTAssertEqual($0 as? FeedbackSnapshotError, .nothingToRollBack) }
    }

    func testCorruptNewestIsQuarantinedAndOlderUsed() throws {
        let store = FeedbackSnapshotStore(directory: root)
        try store.save(snapshot(1))
        let newest = try store.save(snapshot(2))
        let url = root.appendingPathComponent(String(format: "snapshot-%06d.json", newest))
        var data = try Data(contentsOf: url)
        data[data.count / 2] ^= 0x01
        try data.write(to: url)
        let loaded = try store.load()
        XCTAssertEqual(marker(loaded), 1)
        XCTAssertEqual(loaded?.quarantined.count, 1)
        XCTAssertEqual(store.generations(), [1])
    }

    func testTruncatedFileIsQuarantined() throws {
        let store = FeedbackSnapshotStore(directory: root)
        let generation = try store.save(snapshot(1))
        try Data("{\"format\":1".utf8).write(to: root.appendingPathComponent(String(format: "snapshot-%06d.json", generation)))
        XCTAssertNil(try store.load())
        XCTAssertEqual(files(store.quarantine).count, 1)
    }

    func testNewerFormatIsLeftAloneAndBlocksSaving() throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let future = Data(#"{"format":2,"sha256":"00","payload":""}"#.utf8)
        let url = root.appendingPathComponent("snapshot-000001.json")
        try future.write(to: url)
        let store = FeedbackSnapshotStore(directory: root)
        XCTAssertThrowsError(try store.load()) { XCTAssertEqual($0 as? FeedbackSnapshotError, .newerFormat(2)) }
        XCTAssertThrowsError(try store.save(snapshot(1))) { XCTAssertEqual($0 as? FeedbackSnapshotError, .blockedByNewerFormat(2)) }
        XCTAssertEqual(try Data(contentsOf: url), future)
    }

    func testModelVersionMismatchIsDropped() throws {
        let store = FeedbackSnapshotStore(directory: root)
        try store.save(snapshot(1, models: [
            "fuzzy": .init(version: 2, state: Data([1, 2])),
            "abbrev": .init(version: 1, state: Data([3])),
        ]))
        let loaded = try store.load(expectedModels: ["fuzzy": 3, "abbrev": 1])
        XCTAssertEqual(loaded?.droppedModels, ["fuzzy"])
        XCTAssertEqual(loaded?.snapshot.models["abbrev"]?.state, Data([3]))
    }

    func testBackupRestoreKeepsPreviousStateOneRollbackAway() throws {
        let source = FeedbackSnapshotStore(directory: root.appendingPathComponent("a"))
        try source.save(snapshot(7, models: ["fuzzy": .init(version: 1, state: Data([9]))]))
        let backup = try XCTUnwrap(try source.exportBackup())

        let target = FeedbackSnapshotStore(directory: root.appendingPathComponent("b"))
        try target.save(snapshot(1))
        try target.restoreBackup(backup)
        let restored = try target.load(expectedModels: ["fuzzy": 1])
        XCTAssertEqual(marker(restored), 7)
        XCTAssertEqual(restored?.snapshot.models["fuzzy"]?.state, Data([9]))
        try target.rollBack()
        XCTAssertEqual(marker(try target.load()), 1)
    }

    func testCorruptBackupWritesNothing() throws {
        let store = FeedbackSnapshotStore(directory: root)
        try store.save(snapshot(1))
        var backup = try XCTUnwrap(try store.exportBackup())
        backup[backup.count / 2] ^= 0x01
        XCTAssertThrowsError(try store.restoreBackup(backup))
        XCTAssertEqual(store.generations(), [1])
    }

    func testConcurrentSavesNeverReplaceAGeneration() throws {
        let store = FeedbackSnapshotStore(directory: root, keep: 50)
        let other = FeedbackSnapshotStore(directory: root, keep: 50)
        let snapshots = (0..<16).map { snapshot(Double($0)) }
        let failures = OSAllocatedUnfairLock(initialState: 0)
        DispatchQueue.concurrentPerform(iterations: 16) { index in
            do { try (index.isMultiple(of: 2) ? store : other).save(snapshots[index]) } catch { failures.withLock { $0 += 1 } }
        }
        XCTAssertEqual(failures.withLock { $0 }, 0)
        XCTAssertEqual(store.generations().count, 16)
        let markers = try store.generations().map { generation -> Double in
            let data = try Data(contentsOf: root.appendingPathComponent(String(format: "snapshot-%06d.json", generation)))
            return try FeedbackSnapshotStore.decode(data).aggregates.rules[.edit]!.acceptedExplicit
        }
        XCTAssertEqual(Set(markers), Set((0..<16).map(Double.init)), "every save kept its own generation")
        XCTAssertFalse(files(root).contains { $0.hasPrefix(".pending-") })
    }
}
