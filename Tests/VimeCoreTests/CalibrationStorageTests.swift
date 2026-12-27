import XCTest
@testable import VimeCore

final class CalibrationStorageTests: XCTestCase {
    private var directory: URL!
    private var file: URL { directory.appendingPathComponent("state.json") }

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    }

    override func tearDown() { try? FileManager.default.removeItem(at: directory) }

    private func sample(_ store: KeyHitCalibration) {
        XCTAssertTrue(store.learnCommittedTap(letter: "a", point: CGPoint(x: 22, y: 24),
                                             body: CGRect(x: 0, y: 0, width: 40, height: 50), bucket: .portrait))
    }

    func testUnsupportedVersionIsNotOverwritten() throws {
        let data = Data(#"{"version":99,"updatedAt":"2026-01-01T00:00:00Z","buckets":{},"summary":{},"extra":true}"#.utf8)
        try data.write(to: file)
        let store = KeyHitCalibration(directory: directory)
        sample(store)
        store.flushSync()
        XCTAssertEqual(try Data(contentsOf: file), data)
    }

    func testUnreadableStateIsNotReplacedByNewObservations() throws {
        let data = Data("incomplete".utf8)
        try data.write(to: file)
        let store = KeyHitCalibration(directory: directory)
        sample(store)
        store.flushSync()
        XCTAssertEqual(try Data(contentsOf: file), data)
    }

    func testFlushAfterExternalDeletionDoesNotResurrectState() throws {
        let store = KeyHitCalibration(directory: directory)
        sample(store)
        store.flushSync()
        try FileManager.default.removeItem(at: file)
        sample(store)
        store.flushSync()
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
    }

    func testSecondInstanceCannotOverwriteNewerCalibration() throws {
        let earlier = KeyHitCalibration(directory: directory)
        let later = KeyHitCalibration(directory: directory)
        sample(later)
        sample(later)
        later.flushSync()
        sample(earlier)
        earlier.flushSync()
        XCTAssertEqual(KeyHitCalibration(directory: directory).currentSnapshot().summary.committedSamples, 2)
    }

    func testInstanceThatLostAConflictKeepsSavingFromTheNewerFile() throws {
        let earlier = KeyHitCalibration(directory: directory)
        let later = KeyHitCalibration(directory: directory)
        sample(later)
        later.flushSync()
        sample(earlier)
        earlier.flushSync()
        XCTAssertEqual(earlier.currentSnapshot().summary.committedSamples, 1)
        sample(earlier)
        earlier.flushSync()
        XCTAssertEqual(KeyHitCalibration(directory: directory).currentSnapshot().summary.committedSamples, 2)
    }

    func testMigrationAndNewObservationsSurviveReload() throws {
        let old = Data(#"{"version":2,"updatedAt":"2026-01-01T00:00:00Z","buckets":{"portrait":{"a":{"dx":0.1,"count":8}}},"summary":{}}"#.utf8)
        try old.write(to: file)
        let store = KeyHitCalibration(directory: directory)
        sample(store)
        store.flushSync()
        let current = KeyHitCalibration(directory: directory)
        XCTAssertEqual(current.effectiveModel(for: "a", in: .portrait).count, 9)
        XCTAssertEqual(current.effectiveModel(for: "a", in: .portrait, prolongedRow: true).count, 8)
    }
}

extension CalibrationStorageTests {
    func testFailedWriteRetriesWithoutAnotherTap() throws {
        let store = KeyHitCalibration(directory: directory)
        let sidecar = file.appendingPathExtension("lock")
        try FileManager.default.createDirectory(at: sidecar, withIntermediateDirectories: false)
        sample(store)
        store.flushSync()
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        try FileManager.default.removeItem(at: sidecar)
        store.flushSync()
        XCTAssertEqual(KeyHitCalibration(directory: directory).currentSnapshot().summary.committedSamples, 1)
    }

    func testResetOrdersPendingSnapshotsAndAllowsFreshLearning() throws {
        let store = KeyHitCalibration(directory: directory)
        for _ in 0..<50 { sample(store) }
        store.reset()
        store.flushSync()
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        sample(store)
        store.flushSync()
        XCTAssertEqual(KeyHitCalibration(directory: directory).currentSnapshot().summary.committedSamples, 1)
    }
}
