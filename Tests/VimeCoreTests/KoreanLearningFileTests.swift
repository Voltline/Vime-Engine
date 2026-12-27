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

extension KoreanLearningFileTests {
    func testUnknownArchiveVersionIsNotRewrittenOrImported() throws {
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        json["version"] = 2
        let future = try JSONSerialization.data(withJSONObject: json)
        try future.write(to: file)
        XCTAssertNil(KoreanPersonalLearningStore.backupWordCount(future))
        let store = KoreanPersonalLearningStore(directory: directory)
        XCTAssertThrowsError(try store.restoreChecked(future))
        _ = store.record(word: "친구", exclusionsActive: false)
        store.flushSync()
        XCTAssertEqual(try Data(contentsOf: file), future)
    }

    func testFlushCanRetryAfterTemporaryDirectoryFailure() throws {
        let folder = directory.appendingPathComponent("offline")
        try Data([1]).write(to: folder)
        let store = KoreanPersonalLearningStore(directory: folder)
        XCTAssertTrue(store.record(word: "학교", exclusionsActive: false))
        store.flushSync()
        try FileManager.default.removeItem(at: folder)
        store.flushSync()
        XCTAssertEqual(KoreanPersonalLearningStore(directory: folder).frequency(of: "학교"), 1)
    }

    func testFlushRespectsExternalClear() {
        let keyboard = KoreanPersonalLearningStore(directory: directory)
        _ = keyboard.record(word: "친구", exclusionsActive: false)
        KoreanPersonalLearningStore(directory: directory).clearAllAndPersist()
        keyboard.flushSync()
        XCTAssertTrue(KoreanPersonalLearningStore(directory: directory).allWords().isEmpty)
    }
}

extension KoreanLearningFileTests {
    func testReleaseThenImmediateNewLearningKeepsBothWords() {
        let store = KoreanPersonalLearningStore(directory: directory)
        _ = store.record(word: "친구", exclusionsActive: false)
        store.release()
        _ = store.record(word: "하늘", exclusionsActive: false)
        store.flushSync()
        let reopened = KoreanPersonalLearningStore(directory: directory)
        XCTAssertEqual(reopened.frequency(of: "친구"), 1)
        XCTAssertEqual(reopened.frequency(of: "하늘"), 1)
    }

    func testDamagedArchiveCannotBeExportedAsAnEmptyStore() throws {
        let original = try damage()
        let store = KoreanPersonalLearningStore(directory: directory)
        XCTAssertThrowsError(try store.checkedBackupData())
        XCTAssertEqual(try Data(contentsOf: copy), original)
        store.clearAllAndPersist()
        XCTAssertNil(try store.checkedBackupData())
    }
}
