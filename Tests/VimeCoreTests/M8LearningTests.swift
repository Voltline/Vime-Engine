import Foundation
import XCTest
@testable import VimeCore

final class M8LearningTests: XCTestCase {
    private func directory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        addTeardownBlock { try FileManager.default.removeItem(at: url) }
        return url
    }

    func testBackupPreservesSingleWithoutPromotingImportedWords() throws {
        func store() throws -> ChineseLearnedWords {
            let url = try directory()
            return ChineseLearnedWords(userDirectory: url, pendingDirectory: url.appendingPathComponent("pending"),
                                       defaults: UserDefaults(suiteName: url.lastPathComponent)!)
        }
        let first = try store()
        let fixture = Data("茶点\tcha dian\t1\tvime-learned\n茶店\tcha dian\t1\n".utf8)
        XCTAssertEqual(try first.restoreBackup(fixture), 2)
        _ = try first.importFile(Data("早点\tzao dian\t1\tvime-learned\n".utf8))
        XCTAssertTrue(first.applyPending())
        let backup = try XCTUnwrap(first.backupData())
        let second = try store()
        _ = try second.importFile(Data("早点\tzao dian\t7\n".utf8))
        XCTAssertTrue(second.applyPending())
        for _ in 0..<2 {
            XCTAssertEqual(try second.restoreBackup(backup), 3)
            for pending in [true, false] {
                if !pending { XCTAssertTrue(second.applyPending()) }
                let words = try second.words()
                XCTAssertEqual(words.filter(\.wasLearned).map(\.text), ["茶点"])
                XCTAssertEqual(words.first { $0.text == "茶点" }?.commits, 1)
                XCTAssertEqual(words.first { $0.text == "早点" }?.commits, 7)
                XCTAssertFalse(String(decoding: ChineseLearnedWords.exportText(words), as: UTF8.self).contains("vime-learned"))
            }
        }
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
