import XCTest
@testable import VimeCore

/// A learning file that cannot be used is never written over without a copy.
final class KoreanLearningFileTests: XCTestCase {
    private var directory: URL!
    private var file: URL { directory.appendingPathComponent("KoreanPersonalLearning.json") }
    private var copy: URL { file.appendingPathExtension("damaged") }

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let store = KoreanPersonalLearningStore(directory: directory)
        for word in ["학교", "사람", "시간"] { XCTAssertTrue(store.record(word: word, exclusionsActive: false)) }
        store.flushSync()
    }

    override func tearDown() {
        try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file.path)
        try? FileManager.default.removeItem(at: directory)
    }

    private func damage() throws -> Data {
        let damaged = try Data(contentsOf: file).dropLast(10)
        try damaged.write(to: file)
        return Data(damaged)
    }

    func testDamagedFileIsCopiedBeforeLearningStartsOver() throws {
        let damaged = try damage()
        let store = KoreanPersonalLearningStore(directory: directory)
        // A clear request from long ago must not take the copy with it.
        store.applyResetIfNeeded(resetID: "earlier")
        XCTAssertTrue(store.record(word: "친구", exclusionsActive: false))
        store.flushSync()
        XCTAssertEqual(try Data(contentsOf: copy), damaged)
        XCTAssertEqual(KoreanPersonalLearningStore(directory: directory).allWords().map(\.surface), ["친구"])
    }

    func testClearingRemovesTheDamagedCopy() throws {
        _ = try damage()
        let store = KoreanPersonalLearningStore(directory: directory)
        XCTAssertTrue(store.allWords().isEmpty)
        XCTAssertTrue(FileManager.default.fileExists(atPath: copy.path))
        store.clearAllAndPersist()
        XCTAssertFalse(FileManager.default.fileExists(atPath: copy.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
    }

    func testUnreadableFileIsLeftAloneAndReadLater() throws {
        let saved = try Data(contentsOf: file)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: file.path)
        try XCTSkipIf((try? Data(contentsOf: file)) != nil, "This user reads any file")
        let store = KoreanPersonalLearningStore(directory: directory)
        XCTAssertTrue(store.record(word: "친구", exclusionsActive: false))
        store.flushSync()
        store.reloadIfModified()
        XCTAssertEqual(store.frequency(of: "친구"), 1, "kept in memory meanwhile")
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file.path)
        XCTAssertEqual(try Data(contentsOf: file), saved)
        store.reloadIfModified()
        XCTAssertEqual(Set(store.allWords().map(\.surface)), ["학교", "사람", "시간"])
    }
}
