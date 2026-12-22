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
}
