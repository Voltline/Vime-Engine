import CRime
import XCTest

/// Words imported into the user dictionary (a cell dictionary) and never typed
/// rank by weight: they follow everyday words instead of preceding them.
/// Rime starts once per process, so run this class on its own:
/// `swift test --filter RimeImportedWordTests`.
final class RimeImportedWordTests: XCTestCase {
    static let user = FileManager.default.temporaryDirectory.appendingPathComponent("vime-rime-imported-\(UUID().uuidString)")

    override class func setUp() {
        try? FileManager.default.createDirectory(at: user, withIntermediateDirectories: true)
        let text = user.appendingPathComponent("import.txt")
        // As ChineseLearnedWords leaves a cell dictionary: each word chosen once.
        // 美国 and 玛瑙 came in with more commits, as a learned-words export would.
        try? Data("玛歌\tma ge\t1\n马革\tma ge\t1\n满格\tman ge\t1\n卯谷\tmao gu\t1\n美国\tmei guo\t5\n玛瑙\tma nao\t3\n".utf8)
            .write(to: text)
        let database = user.appendingPathComponent("vime_pinyin.userdb")
        precondition(vime_rime_userdb_import(database.path, "vime_pinyin", text.path) == 6)
        try! Data("茶点\tcha dian\t1\tvime-learned\n茶店\tcha dian\t1\n".utf8).write(to: text)
        precondition(vime_rime_userdb_restore(database.path, "vime_pinyin", text.path) == 2)
        precondition(vime_rime_start(RimeSmokeTests.data.path, user.path))
    }

    /// Rime keeps the user directory of the first class that started it.
    override func setUpWithError() throws {
        try XCTSkipUnless(candidates("mn").first?.text == "玛瑙",
                          "Rime started with another user directory; run this class on its own")
    }

    private func candidates(_ input: String) -> [(text: String, userPhrase: Bool)] {
        let session = vime_rime_create_session()
        defer { vime_rime_destroy_session(session) }
        XCTAssertTrue(vime_rime_select_schema(session, "vime_pinyin"))
        for scalar in input.unicodeScalars { _ = vime_rime_process_key(session, Int32(scalar.value), 0) }
        var raw = vime_rime_snapshot(session, 30)
        defer { vime_rime_snapshot_free(&raw) }
        return (0..<Int(raw.candidateCount)).map {
            (String(cString: raw.candidates[$0].text), raw.candidates[$0].userPhrase)
        }
    }

    func testRestoredSingleKeepsLearnedStatus() throws {
        let menu = candidates("chadian")
        XCTAssertTrue(try XCTUnwrap(menu.first { $0.text == "茶点" }).userPhrase)
        XCTAssertFalse(try XCTUnwrap(menu.first { $0.text == "茶店" }).userPhrase)
    }

    func testImportedWordsFollowEverydayWords() throws {
        let mg = candidates("mg")
        let imported = try XCTUnwrap(mg.firstIndex { $0.text == "玛歌" }, "an imported word still shows")
        for everyday in ["每个", "目光", "敏感", "某个", "玫瑰"] {
            XCTAssertLessThan(try XCTUnwrap(mg.firstIndex { $0.text == everyday }), imported, everyday)
        }
        XCTAssertFalse(mg[imported].userPhrase, "an imported word is no learned word to protect")
        // On full pinyin no common word reads mage, so the imported ones lead.
        XCTAssertEqual(candidates("mage").prefix(2).map(\.text).sorted(), ["玛歌", "马革"])
    }

    func testWordsImportedWithCommitsKeepTheirPlace() {
        let mn = candidates("mn")
        XCTAssertEqual(mn.first?.text, "玛瑙")
        XCTAssertEqual(mn.first?.userPhrase, true)
    }

    func testTypingAnImportedWordMakesItLearned() throws {
        let session = vime_rime_create_session()
        defer { vime_rime_destroy_session(session) }
        XCTAssertTrue(vime_rime_select_schema(session, "vime_pinyin"))
        for scalar in "maogu".unicodeScalars { _ = vime_rime_process_key(session, Int32(scalar.value), 0) }
        var raw = vime_rime_snapshot(session, 30)
        let index = try XCTUnwrap((0..<Int(raw.candidateCount)).first { String(cString: raw.candidates[$0].text) == "卯谷" })
        vime_rime_snapshot_free(&raw)
        XCTAssertTrue(vime_rime_select_candidate(session, index))
        let after = candidates("mg")
        let learned = try XCTUnwrap(after.firstIndex { $0.text == "卯谷" })
        XCTAssertLessThan(learned, try XCTUnwrap(after.firstIndex { $0.text == "每个" }), "chosen once, it is a learned word")
        XCTAssertTrue(after[learned].userPhrase)
    }
}
