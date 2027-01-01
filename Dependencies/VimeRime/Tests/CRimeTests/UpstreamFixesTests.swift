import CRime
import Foundation
import XCTest

/// Regression tests for upstream librime fixes ported from 2bae6b59..4e056fe1 (1.19.2).
/// Run standalone for the userdb session isolation test:
/// `swift test --package-path Dependencies/VimeRime -c release --filter UpstreamFixesTests`.
final class UpstreamFixesTests: XCTestCase {
    static let user = FileManager.default.temporaryDirectory
        .appendingPathComponent("vime-rime-upstream-fixes-\(UUID().uuidString)")

    override class func setUp() {
        try? FileManager.default.createDirectory(at: user, withIntermediateDirectories: true)
        precondition(vime_rime_start(RimeSmokeTests.data.path, user.path))
    }

    override class func tearDown() {
        try? FileManager.default.removeItem(at: user)
    }

    func testLevelDbCorruptedCurrentRecovery() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("vime-rime-recover-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let importFile = dir.appendingPathComponent("import.txt")
        let import2File = dir.appendingPathComponent("import2.txt")
        let exportFile = dir.appendingPathComponent("export.txt")
        let dbPath = dir.appendingPathComponent("vime_recover.userdb")

        try Data("测试恢复\tce shi hui fu\t3\n".utf8).write(to: importFile)
        XCTAssertEqual(vime_rime_userdb_import(dbPath.path, "vime_recover", importFile.path), 1)

        // Simulate an interrupted write leaving CURRENT pointing to a missing manifest.
        let currentFile = dbPath.appendingPathComponent("CURRENT")
        try Data("MANIFEST-999999\n".utf8).write(to: currentFile)

        // Trigger read-write LevelDb::Open() so Recover() (RepairDB) runs and salvages existing data.
        try Data("第二词\tdi er ci\t1\n".utf8).write(to: import2File)
        XCTAssertEqual(vime_rime_userdb_import(dbPath.path, "vime_recover", import2File.path), 1)

        XCTAssertGreaterThanOrEqual(vime_rime_userdb_export(dbPath.path, "vime_recover", exportFile.path), 2)
        let exported = try String(contentsOf: exportFile, encoding: .utf8)
        XCTAssertTrue(exported.contains("测试恢复\tce shi hui fu"), "recovered db should preserve imported entry")
        XCTAssertTrue(exported.contains("第二词\tdi er ci"), "recovered db should accept new writes")
    }

    func testPrivateModeSkipsLearning() throws {
        let session = vime_rime_create_session()
        defer { vime_rime_destroy_session(session) }
        XCTAssertTrue(vime_rime_select_schema(session, "vime_pinyin"))

        // Enable private_mode: committing a phrase should not mark it as learned.
        vime_rime_set_option(session, "private_mode", true)
        for scalar in "ceshipingbi".unicodeScalars {
            _ = vime_rime_process_key(session, Int32(scalar.value), 0)
        }
        var snap = vime_rime_snapshot(session, 10)
        XCTAssertGreaterThan(snap.candidateCount, 0)
        let chosen = String(cString: snap.candidates[0].text)
        vime_rime_snapshot_free(&snap)
        XCTAssertTrue(vime_rime_select_candidate(session, 0))
        vime_rime_clear(session)

        // Verify the phrase was not saved as a learned user phrase.
        for scalar in "ceshipingbi".unicodeScalars {
            _ = vime_rime_process_key(session, Int32(scalar.value), 0)
        }
        var afterPrivate = vime_rime_snapshot(session, 10)
        defer { vime_rime_snapshot_free(&afterPrivate) }
        if let idx = (0..<Int(afterPrivate.candidateCount)).first(where: {
            String(cString: afterPrivate.candidates[$0].text) == chosen
        }) {
            XCTAssertFalse(afterPrivate.candidates[idx].userPhrase, "private_mode must skip learning")
        }
        vime_rime_clear(session)
        vime_rime_set_option(session, "private_mode", false)
    }

    func testCrossSessionTransactionIsolation() throws {
        let a = vime_rime_create_session()
        let b = vime_rime_create_session()
        defer {
            vime_rime_destroy_session(a)
            vime_rime_destroy_session(b)
        }
        XCTAssertTrue(vime_rime_select_schema(a, "vime_pinyin"))
        XCTAssertTrue(vime_rime_select_schema(b, "vime_pinyin"))

        // Commit a phrase in session A to open A's transaction.
        XCTAssertTrue(vime_rime_set_input(a, "pingguoshouji"))
        var snapA = vime_rime_snapshot(a, 5)
        XCTAssertGreaterThan(snapA.candidateCount, 0)
        let textA = String(cString: snapA.candidates[0].text)
        vime_rime_snapshot_free(&snapA)
        XCTAssertTrue(vime_rime_select_candidate(a, 0))

        // Session B presses Backspace right away; it must not revert session A's transaction.
        _ = vime_rime_process_key(b, 0xff08, 0)
        XCTAssertTrue(vime_rime_set_input(a, "pingguoshouji"))
        var checkA = vime_rime_snapshot(a, 5)
        defer { vime_rime_snapshot_free(&checkA) }
        let matched = (0..<Int(checkA.candidateCount)).first {
            String(cString: checkA.candidates[$0].text) == textA
        }
        XCTAssertNotNil(matched, "session A's committed entry should still exist")
        if let idx = matched {
            XCTAssertTrue(checkA.candidates[idx].userPhrase, "session B must not undo session A's transaction")
        }
    }

    func testOpenCCUpdatedPhrases() throws {
        func convert(_ config: String, _ text: String) -> String? {
            guard let ptr = vime_rime_opencc_convert(config, text) else { return nil }
            defer { vime_rime_string_free(ptr) }
            return String(cString: ptr)
        }
        XCTAssertEqual(convert("s2t.json", "不复制"), "不複製")
        XCTAssertEqual(convert("s2t.json", "默认同步"), "默認同步")
        XCTAssertEqual(convert("s2twp.json", "全局变量"), "全域變數")
        XCTAssertEqual(convert("s2twp.json", "数据报表"), "資料報表")
        XCTAssertEqual(convert("s2twp.json", "最优化"), "最佳化")
        XCTAssertEqual(convert("s2twp.json", "语言代码"), "語言代碼")
        XCTAssertEqual(convert("s2twp.json", "不复制"), "不複製")
    }
}
