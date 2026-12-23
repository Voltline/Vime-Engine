import Foundation
import XCTest
@testable import VimeCore

final class ChineseLearnedProvenanceTests: XCTestCase {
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
        // 早点 is there already, and the second time everything is.
        for added in [2, 0] {
            XCTAssertEqual(try second.restoreBackup(backup), added)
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

    /// The keyboard may merge a waiting file and delete it while the app reads.
    func testWordsMergedDuringAReadAreNotMissed() throws {
        let url = try directory()
        let learned = ChineseLearnedWords(userDirectory: url, pendingDirectory: url.appendingPathComponent("pending"),
                                          defaults: UserDefaults(suiteName: url.lastPathComponent)!)
        _ = try learned.importFile(Data("早点\tzao dian\t2\n茶店\tcha dian\t1\n".utf8))
        XCTAssertTrue(learned.applyPending())
        _ = try learned.importFile(Data("茶点\tcha dian\t3\n早点\tzao dian\t7\n".utf8))
        try learned.delete([ChineseLearnedWord(text: "茶店", pinyin: "cha dian", commits: 1)])
        let during = try learned.words(betweenReads: { XCTAssertTrue(learned.applyPending()) })
        XCTAssertEqual(Set(during.map(\.text)), ["早点", "茶点"])
        XCTAssertEqual(during, try learned.words())
        XCTAssertEqual(during.first { $0.text == "早点" }?.commits, 7)
    }

    private func mixedStore() throws -> (ChineseLearnedWords, KeyboardLearningResetRequests, URL) {
        let url = try directory()
        let defaults = UserDefaults(suiteName: url.lastPathComponent)!
        let learned = ChineseLearnedWords(userDirectory: url, pendingDirectory: url.appendingPathComponent("pending"), defaults: defaults)
        _ = try learned.restoreBackup(Data("茶点\tcha dian\t3\tvime-learned\n".utf8))
        _ = try learned.importFile(Data("茶店\tcha dian\t1\n早点\tzao dian\t7\n".utf8))
        XCTAssertTrue(learned.applyPending())
        return (learned, KeyboardLearningResetRequests(defaults: defaults), url)
    }

    func testClearingLearnedWordsKeepsImportedOnes() throws {
        let (learned, requests, url) = try mixedStore()
        try learned.clearLearned(requests: requests)
        XCTAssertTrue(requests.chinese.isPending)
        XCTAssertFalse(requests.isPending, "Other languages are not reset")
        // Before the keyboard acts, twice over, and after it deleted its database.
        XCTAssertEqual(Set(try learned.words(resetPending: true).map(\.text)), ["茶店", "早点"])
        try learned.clearLearned(requests: requests)
        try FileManager.default.removeItem(at: url.appendingPathComponent("vime_pinyin.userdb"))
        XCTAssertTrue(learned.applyPending())
        let words = try learned.words()
        XCTAssertEqual(Set(words.map(\.text)), ["茶店", "早点"])
        XCTAssertFalse(words.contains(where: \.wasLearned))
        XCTAssertEqual(words.first { $0.text == "早点" }?.commits, 7)
    }

    /// A reset of every language stays pending until Japanese carries it out.
    /// Chinese is done once its own database is gone, and words merged since count.
    func testAFinishedChineseResetDoesNotWaitForJapanese() throws {
        let (learned, requests, url) = try mixedStore()
        requests.request()
        XCTAssertTrue(learned.isResetPending(requests))
        requests.complete(try XCTUnwrap(requests.requestID), for: ChineseLearnedWords.resetStore(url))
        XCTAssertTrue(requests.isPending, "Japanese has not run")
        XCTAssertFalse(learned.isResetPending(requests))
        try learned.clearLearned(requests: requests)
        XCTAssertTrue(learned.isResetPending(requests))
        XCTAssertEqual(Set(try learned.words(resetPending: true).map(\.text)), ["茶店", "早点"], "Imported words survive")
    }

    func testClearingImportedWordsKeepsLearnedOnes() throws {
        let (learned, requests, _) = try mixedStore()
        try learned.clearImported()
        for merged in [false, true] {
            if merged { XCTAssertTrue(learned.applyPending()) }
            XCTAssertEqual(try learned.words().map(\.text), ["茶点"])
        }
        XCTAssertFalse(requests.chinese.isPending)
    }

    /// The app may be killed between asking for the reset and handing the words over.
    func testHeldWordsAreHandedOverLater() throws {
        let (learned, _, url) = try mixedStore()
        let pending = url.appendingPathComponent("pending")
        try FileManager.default.createDirectory(at: pending, withIntermediateDirectories: true)
        try Data("晚点\twan dian\t1\n".utf8).write(to: pending.appendingPathComponent("1-a-00000.held"))
        XCTAssertTrue(learned.applyPending(), "The keyboard does not read a held file")
        XCTAssertEqual(try learned.words(resetPending: true).map(\.text), ["晚点"])
        XCTAssertTrue(learned.applyPending())
        XCTAssertTrue(try learned.words().contains { $0.text == "晚点" })
    }

    /// Words left after the keyboard listed its files wait for its next start.
    func testMergingAListLeavesLaterFiles() throws {
        let (learned, requests, _) = try mixedStore()
        let listed = learned.pendingFiles()
        try learned.clearLearned(requests: requests)
        XCTAssertTrue(learned.applyPending(listed))
        XCTAssertFalse(learned.pendingFiles().isEmpty)
    }

    func testOneImportTellsTheKindsApart() throws {
        let (learned, _, _) = try mixedStore()
        let text = try learned.importDictionary(Data("晚点\twan dian\t2\n".utf8))
        XCTAssertEqual(text.name, ""); XCTAssertEqual(text.added, 1)
        XCTAssertThrowsError(try learned.importDictionary(Data([0x40, 0x15, 0, 0, 1]))) {
            guard case ChineseLearnedWords.Failure.invalidCellDictionary = $0 else { return XCTFail("\($0)") }
        }
    }
}
